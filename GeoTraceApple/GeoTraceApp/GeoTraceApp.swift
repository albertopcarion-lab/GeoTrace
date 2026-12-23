import SwiftUI
import Observation

@Observable
@MainActor
public final class GeoTraceStore {
    public var allPoints: [PhotoPoint] = []
    public var trips: [Trip] = []
    public var homeZones: [HomeZone] = [
        HomeZone(name: "Home (Macao)", latitude: 22.1987, longitude: 113.5439, radiusKm: 25.0)
    ]

    public var preferredMapProvider: MapProvider = .auto
    public var preferredMapTheme: MapVisualTheme = .standard
    public var selectedCountryFilter: String? = nil
    public var useCustomDateRange: Bool = false
    public var dateRangeStart: Date = Calendar.current.date(from: DateComponents(year: 2010, month: 1, day: 1)) ?? Date.distantPast
    public var dateRangeEnd: Date = Date()

    public var isIndexing: Bool = false
    public var isGeocoding: Bool = false
    public var geocodedStopsCount: Int = 0
    public var totalStopsToGeocode: Int = 0
    public var indexedCount: Int = 0
    public var totalLibraryCount: Int = 0
    public var statusMessage: String = "Tap Sync iCloud to index geotags (no full photos downloaded)"

    public let indexer = PhotoKitIndexer()
    public let videoExporter = TripVideoExporter()
    private let clusterer = TripClusterer()
    private let geocoder = ReverseGeocoderService()
    private var geocodeTask: Task<Void, Never>?

    public init() {}

    public func syncICloudLibrary() async {
        isIndexing = true
        statusMessage = "Requesting Photo Library permission..."
        let status = await indexer.requestAuthorization()
        guard status == .authorized || status == .limited else {
            statusMessage = "Photo Library access denied. Enable it in Settings."
            isIndexing = false
            return
        }

        statusMessage = "Reading iCloud metadata index..."
        let iCloudPoints = await indexer.indexAllGeotags { [weak self] done, total in
            self?.indexedCount = done
            self?.totalLibraryCount = total
        }

        let existingExternal = allPoints.filter { $0.source != .iCloudPhotoKit }
        allPoints = iCloudPoints + existingExternal
        if let earliest = allPoints.map(\.timestamp).min() {
            dateRangeStart = earliest
        }
        dateRangeEnd = Date()
        recomputeTrips()
        statusMessage = "✓ Indexed \(iCloudPoints.count.formatted()) geotags (no full photos downloaded)"
        isIndexing = false
    }

    public func importExternalBundle(from url: URL) {
        guard let data = try? Data(contentsOf: url),
              let bundle = try? ExternalImportParser.parseGeoTraceBundle(data: data) else {
            statusMessage = "Could not parse \(url.lastPathComponent)"
            return
        }
        allPoints.append(contentsOf: bundle.points)
        recomputeTrips()
        statusMessage = "Imported \(bundle.points.count) geotags from \(bundle.deviceName)."
    }

    public func recomputeTrips() {
        let range: ClosedRange<Date>? = (useCustomDateRange && dateRangeStart <= dateRangeEnd)
            ? (dateRangeStart...dateRangeEnd)
            : nil
        trips = clusterer.buildTrips(
            from: allPoints,
            homeZones: homeZones,
            dateRange: range,
            allowedCountries: nil
        )
        startStopGeocoding()
    }

    /// Resolves human-readable city & country names for every unique TripStop centroid in the background.
    private func startStopGeocoding() {
        geocodeTask?.cancel()
        let currentTrips = trips
        guard !currentTrips.isEmpty else {
            isGeocoding = false
            return
        }

        geocodeTask = Task { [weak self] in
            guard let self else { return }
            self.isGeocoding = true

            // Collect unique stop coordinates needing names
            var uniqueCells: [(key: String, lat: Double, lon: Double)] = []
            var seen = Set<String>()
            for trip in currentTrips {
                for stop in trip.stops {
                    let key = ReverseGeocoderService.cellKey(lat: stop.latitude, lon: stop.longitude)
                    if !seen.contains(key) {
                        seen.insert(key)
                        uniqueCells.append((key, stop.latitude, stop.longitude))
                    }
                }
            }

            self.totalStopsToGeocode = uniqueCells.count
            self.geocodedStopsCount = 0

            // Fast pass: apply anything already cached immediately
            var resolvedMap: [String: ReverseGeocoderService.PlaceInfo] = [:]
            var uncached: [(key: String, lat: Double, lon: Double)] = []
            for cell in uniqueCells {
                if let cached = await self.geocoder.cachedPlace(lat: cell.lat, lon: cell.lon) {
                    resolvedMap[cell.key] = cached
                    self.geocodedStopsCount += 1
                } else {
                    uncached.append(cell)
                }
            }
            if !resolvedMap.isEmpty {
                self.applyResolvedPlaces(resolvedMap)
            }

            // Network pass: politely reverse-geocode uncached stop centroids (~1 per 0.65s)
            for cell in uncached {
                if Task.isCancelled { return }
                if let info = await self.geocoder.lookup(lat: cell.lat, lon: cell.lon) {
                    resolvedMap[cell.key] = info
                    self.applyResolvedPlaces(resolvedMap)
                }
                self.geocodedStopsCount += 1
                // Keep within Apple's CLGeocoder rate limit (~50 requests / minute)
                try? await Task.sleep(nanoseconds: 650_000_000)
            }

            self.isGeocoding = false
        }
    }

    private func applyResolvedPlaces(_ map: [String: ReverseGeocoderService.PlaceInfo]) {
        for tIdx in trips.indices {
            var updatedStops = trips[tIdx].stops
            for sIdx in updatedStops.indices {
                let stop = updatedStops[sIdx]
                let key = ReverseGeocoderService.cellKey(lat: stop.latitude, lon: stop.longitude)
                if let info = map[key] {
                    if let title = info.displayTitle {
                        updatedStops[sIdx].title = title
                    }
                    updatedStops[sIdx].countryName = info.country ?? updatedStops[sIdx].countryName
                    updatedStops[sIdx].countryCode = info.countryCode ?? updatedStops[sIdx].countryCode
                }
            }
            trips[tIdx].stops = updatedStops

            let countries = Array(Set(updatedStops.compactMap { $0.countryName ?? $0.countryCode })).sorted()
            trips[tIdx].countries = countries

            let uniqueStopNames = updatedStops.map(\.title).reduce(into: [String]()) { acc, name in
                if acc.last != name { acc.append(name) }
            }
            if uniqueStopNames.count >= 2 {
                trips[tIdx].title = "\(uniqueStopNames.first!) → \(uniqueStopNames.last!)"
            } else if let only = uniqueStopNames.first, let country = countries.first, only != country {
                trips[tIdx].title = "\(only), \(country)"
            } else if let only = uniqueStopNames.first {
                trips[tIdx].title = only
            }
        }
    }

    public var availableCountries: [String] {
        Array(Set(trips.flatMap(\.countries))).sorted()
    }
}

@main
struct GeoTraceApp: App {
    @State private var store = GeoTraceStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
        }
    }
}
