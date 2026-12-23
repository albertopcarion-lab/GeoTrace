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
    public var dateRangeStart: Date = Calendar.current.date(byAdding: .year, value: -5, to: Date()) ?? Date()
    public var dateRangeEnd: Date = Date()

    public var isIndexing: Bool = false
    public var indexedCount: Int = 0
    public var totalLibraryCount: Int = 0
    public var statusMessage: String = "Tap Sync iCloud to index geotags (0 downloads)"

    private let indexer = PhotoKitIndexer()
    private let clusterer = TripClusterer()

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
        recomputeTrips()
        statusMessage = "Indexed \(iCloudPoints.count.formatted()) geotagged items (0 bytes downloaded)."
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
        let countries: Set<String>? = selectedCountryFilter.map { [$0] }
        let range: ClosedRange<Date>? = dateRangeStart <= dateRangeEnd ? (dateRangeStart...dateRangeEnd) : nil
        trips = clusterer.buildTrips(
            from: allPoints,
            homeZones: homeZones,
            dateRange: range,
            allowedCountries: countries
        )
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
