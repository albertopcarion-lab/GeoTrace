import SwiftUI
import Observation

enum AppTab: Hashable { case timeline, mapVideo, slideshow, settings }

@Observable
@MainActor
final class GeoTraceStore {
    private(set) var allPoints: [PhotoPoint] = []
    private(set) var trips: [Trip] = []

    // Settings, saved automatically
    var homeZones: [HomeZone] { didSet { save(homeZones, .homeZones) } }
    var preferredMapProvider: MapProvider { didSet { save(preferredMapProvider, .provider) } }
    var preferredMapTheme: MapVisualTheme { didSet { save(preferredMapTheme, .theme) } }
    var placeLanguage: PlaceLanguage {
        didSet {
            save(placeLanguage, .placeLanguage)
            guard placeLanguage != oldValue else { return }
            selectedCountryFilter = nil   // Filters are names, which are about to change
            startStopGeocoding()
        }
    }
    /// Photos chosen for each trip's slideshow.
    var slidePicks: [String: Set<String>] { didSet { save(slidePicks, .slidePicks) } }
    var useCustomDateRange: Bool { didSet { save(useCustomDateRange, .useDateRange) } }
    var dateRangeStart: Date { didSet { save(dateRangeStart, .dateStart) } }
    var dateRangeEnd: Date { didSet { save(dateRangeEnd, .dateEnd) } }
    private(set) var lastSync: Date? { didSet { save(lastSync, .lastSync) } }

    // Navigation shared between tabs
    var selectedTab: AppTab = .timeline
    var studioTripID: UUID?
    var selectedCountryFilter: String?

    private(set) var isRestoring = true
    private(set) var isIndexing = false
    private(set) var isImporting = false
    private(set) var isGeocoding = false
    private(set) var geocodedStopsCount = 0
    private(set) var totalStopsToGeocode = 0
    private(set) var indexedCount = 0
    private(set) var totalLibraryCount = 0
    private(set) var statusMessage = "Tap Sync iCloud to index geotags (no full photos downloaded)"

    let indexer = PhotoKitIndexer()
    let videoExporter = TripVideoExporter()
    private let geocoder = ReverseGeocoderService()
    private var geocodeTask: Task<Void, Never>?
    private var recomputeTask: Task<Void, Never>?
    private var hasStarted = false
    private var usesDemoData = false

    init() {
        homeZones = Self.load(.homeZones)
            ?? [HomeZone(name: "Home (Macao)", latitude: 22.1987, longitude: 113.5439, radiusKm: 25.0)]
        preferredMapProvider = Self.load(.provider) ?? .auto
        preferredMapTheme = Self.load(.theme) ?? .standard
        placeLanguage = Self.load(.placeLanguage) ?? .system
        slidePicks = Self.load(.slidePicks) ?? [:]
        useCustomDateRange = Self.load(.useDateRange) ?? false
        dateRangeStart = Self.load(.dateStart)
            ?? Calendar.current.date(from: DateComponents(year: 2012, month: 1, day: 1)) ?? .distantPast
        dateRangeEnd = Self.load(.dateEnd) ?? Date()
        lastSync = Self.load(.lastSync)
    }

    // MARK: Settings storage

    private enum Key: String {
        case homeZones, provider, theme, placeLanguage, slidePicks, useDateRange, dateStart, dateEnd, lastSync
        var name: String { "GeoTrace.settings.\(rawValue)" }
    }

    private func save<T: Encodable>(_ value: T, _ key: Key) {
        UserDefaults.standard.set(try? JSONEncoder().encode([value]), forKey: key.name)
    }

    private static func load<T: Decodable>(_ key: Key) -> T? {
        UserDefaults.standard.data(forKey: key.name)
            .flatMap { try? JSONDecoder().decode([T].self, from: $0) }?.first
    }

    // MARK: Index storage

    private nonisolated static var archiveURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("geotags.plist")
    }

    /// Loads the saved index at launch, then quietly picks up new photos if the last sync is over an hour old.
    func start() async {
        guard !hasStarted else { return }
        hasStarted = true

        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demoData") {
            usesDemoData = true   // Already named; looking places up would change titles mid-test
            allPoints = DemoData.points
            isRestoring = false
            recomputeTrips()
            return
        }
        #endif

        let saved = await Task.detached(priority: .userInitiated) { () -> [PhotoPoint]? in
            guard let data = try? Data(contentsOf: Self.archiveURL) else { return nil }
            return try? GeotagArchive.decode(data)
        }.value

        if let saved, !saved.isEmpty {
            allPoints = saved
            statusMessage = "\(saved.count.formatted()) geotags loaded from this device"
            recomputeTrips()
        }
        isRestoring = false

        let access = indexer.authorizationStatus
        if let lastSync, Date().timeIntervalSince(lastSync) > 3600, access == .authorized || access == .limited {
            await syncICloudLibrary()
        }
    }

    private func persistIndex() async {
        let points = allPoints
        let saved = await Task.detached(priority: .utility) { () -> Bool in
            do {
                try FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
                try GeotagArchive.encode(points).write(to: Self.archiveURL, options: .atomic)
                return true
            } catch {
                return false
            }
        }.value
        if !saved { statusMessage += " Couldn't save them on this device, so you'll need to sync again next launch." }
    }

    // MARK: Sources

    func syncICloudLibrary() async {
        guard !isIndexing else { return }
        isIndexing = true
        defer { isIndexing = false }

        statusMessage = "Requesting Photo Library permission..."
        let status = await indexer.requestAuthorization()
        guard status == .authorized || status == .limited else {
            statusMessage = "Photo Library access denied. Enable it in Settings."
            return
        }

        statusMessage = "Reading iCloud metadata index..."
        let iCloudPoints = await indexer.indexAllGeotags { [weak self] done, total in
            self?.indexedCount = done
            self?.totalLibraryCount = total
        }

        allPoints = iCloudPoints + allPoints.filter { $0.source != .iCloudPhotoKit }
        lastSync = Date()
        statusMessage = "✓ Indexed \(iCloudPoints.count.formatted()) geotags (no full photos downloaded)"
        recomputeTrips()
        await persistIndex()
    }

    /// Imports Android companion bundles, Takeout sidecars, or whole folders of them.
    func importExternal(from urls: [URL]) async {
        guard !urls.isEmpty, !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        statusMessage = "Importing..."

        let result = await Task.detached(priority: .userInitiated) {
            let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
            return ExternalImportParser.importFiles(at: urls)
        }.value

        guard !result.points.isEmpty else {
            statusMessage = "No geotags found in the selected files."
            return
        }
        var known = Set(allPoints.map(\.id))
        let added = result.points.filter { known.insert($0.id).inserted }
        allPoints += added
        let repeats = result.points.count - added.count
        statusMessage = "✓ Imported \(added.count.formatted()) new geotags"
            + (repeats > 0 ? " (\(repeats.formatted()) already here)" : "")
        recomputeTrips()
        await persistIndex()
    }

    // MARK: Trips

    /// Rebuilds trips off the main thread. Rapid calls (dragging a radius slider) collapse into one.
    func recomputeTrips() {
        recomputeTask?.cancel()
        geocodeTask?.cancel()
        isGeocoding = false

        let points = allPoints
        let zones = homeZones
        // The end date covers that whole day.
        let calendar = Calendar.current
        let from = calendar.startOfDay(for: dateRangeStart)
        let to = calendar.startOfDay(for: dateRangeEnd).addingTimeInterval(86_399)
        let range = useCustomDateRange && from <= to ? from...to : nil

        recomputeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            let built = await Task.detached(priority: .userInitiated) {
                TripClusterer().buildTrips(from: points, homeZones: zones, dateRange: range)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.trips = built
            self.startStopGeocoding()
        }
    }

    func trip(withID id: UUID?) -> Trip? {
        trips.first { $0.id == id }
    }

    /// Resolves human-readable city & country names for every unique TripStop centroid in the background.
    private func startStopGeocoding() {
        geocodeTask?.cancel()
        let currentTrips = trips
        let language = placeLanguage
        guard !currentTrips.isEmpty, !usesDemoData else {
            isGeocoding = false
            return
        }

        geocodeTask = Task { [weak self] in
            guard let self else { return }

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
                if let cached = await self.geocoder.cachedPlace(lat: cell.lat, lon: cell.lon, language: language) {
                    resolvedMap[cell.key] = cached
                    self.geocodedStopsCount += 1
                } else {
                    uncached.append(cell)
                }
            }
            if !resolvedMap.isEmpty {
                self.applyResolvedPlaces(resolvedMap)
            }

            guard !uncached.isEmpty, !Task.isCancelled else {
                if !Task.isCancelled { self.isGeocoding = false }
                return
            }
            self.isGeocoding = true

            // Network pass: Apple allows roughly 50 reverse-geocodes a minute
            var failuresInARow = 0
            for cell in uncached {
                var info = await self.geocoder.lookup(lat: cell.lat, lon: cell.lon, language: language)
                if info == nil && failuresInARow < 3 {
                    // Offline or rate-limited: wait it out once before moving on
                    try? await Task.sleep(nanoseconds: 20_000_000_000)
                    if Task.isCancelled { return }
                    info = await self.geocoder.lookup(lat: cell.lat, lon: cell.lon, language: language)
                }
                if Task.isCancelled { return }
                if let info {
                    failuresInARow = 0
                    self.applyResolvedPlaces([cell.key: info])
                } else {
                    failuresInARow += 1
                    if failuresInARow >= 3 { break }   // Picked up again next launch or sync
                }
                self.geocodedStopsCount += 1
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            }

            guard !Task.isCancelled else { return }
            self.isGeocoding = false
        }
    }

    private func applyResolvedPlaces(_ map: [String: ReverseGeocoderService.PlaceInfo]) {
        for tIdx in trips.indices {
            var updatedStops = trips[tIdx].stops
            guard updatedStops.contains(where: {
                map[ReverseGeocoderService.cellKey(lat: $0.latitude, lon: $0.longitude)] != nil
            }) else { continue }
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

            // Unnamed stops and open water (no country) don't make good trip titles
            let uniqueStopNames = updatedStops.filter { $0.isNamed && $0.countryName != nil }.map(\.title).reduce(into: [String]()) { acc, name in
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

    var availableCountries: [String] {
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
                .task { await store.start() }
        }
    }
}
