import XCTest
@testable import GeoTraceCore

final class CoreTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func point(_ id: String, _ lat: Double, _ lon: Double, hours: Double = 0,
                       source: MediaSource = .iCloudPhotoKit, kind: MediaKind = .photo,
                       favorite: Bool = false, duration: Double? = nil) -> PhotoPoint {
        PhotoPoint(id: id, source: source, kind: kind, timestamp: t0.addingTimeInterval(hours * 3600),
                   latitude: lat, longitude: lon, isFavorite: favorite, durationSeconds: duration)
    }

    // MARK: Import

    func testAndroidBundleWithFractionalSecondsParses() throws {
        // Exactly what the Kotlin companion emits (ISO_INSTANT, encodeDefaults).
        let json = """
        {"schemaVersion":1,"deviceName":"SM-S918B","exportedAt":"2026-12-24T10:11:12.345678Z","points":[
        {"id":"android:img:1","source":"androidCompanion","kind":"photo","timestamp":"2024-05-01T10:20:30.123Z","latitude":35.0,"longitude":135.7,"isFavorite":true,"durationSeconds":null},
        {"id":"android:vid:2","source":"androidCompanion","kind":"video","timestamp":"2024-05-01T10:20:31Z","latitude":35.0,"longitude":135.7,"isFavorite":false,"durationSeconds":4.5}]}
        """
        let bundle = try ExternalImportParser.parseGeoTraceBundle(data: Data(json.utf8))
        XCTAssertEqual(bundle.points.count, 2)
        XCTAssertEqual(bundle.points[0].timestamp.timeIntervalSince1970, 1_714_558_830.123, accuracy: 0.002)
        XCTAssertEqual(bundle.points[1].durationSeconds, 4.5)
    }

    func testTakeoutFallsBackWhenExifLocationIsZero() throws {
        let json = """
        {"title":"a.MP4","photoTakenTime":{"timestamp":"1500000000"},
         "geoData":{"latitude":48.85,"longitude":2.35},"geoDataExif":{"latitude":0.0,"longitude":0.0}}
        """
        let p = try XCTUnwrap(ExternalImportParser.parseGoogleTakeoutSidecar(data: Data(json.utf8), fileName: "x"))
        XCTAssertEqual(p.latitude, 48.85)
        XCTAssertEqual(p.kind, .video)
    }

    func testImportsFolderRecursively() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sub = root.appendingPathComponent("Photos from 2017")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"title":"a.jpg","photoTakenTime":{"timestamp":"1500000000"},"geoData":{"latitude":1,"longitude":2}}"#.utf8)
            .write(to: sub.appendingPathComponent("a.jpg.json"))
        try Data(#"{"title":"Album"}"#.utf8).write(to: sub.appendingPathComponent("metadata.json"))
        try Data("x".utf8).write(to: sub.appendingPathComponent("a.jpg"))
        let result = ExternalImportParser.importFiles(at: [root])
        XCTAssertEqual(result.points.count, 1)
        XCTAssertEqual(result.filesSkipped, 1)
    }

    // MARK: Archive

    func testArchiveRoundTripAtLibraryScale() throws {
        var points = (0..<104_000).map { (i: Int) -> PhotoPoint in
            let isVideo = i % 9 == 0
            return point("ABCDEF01-2345-6789-ABCD-\(i)/L0/001", Double(i % 80), Double(i % 170), hours: Double(i) / 10,
                         kind: isVideo ? .video : .photo, favorite: i % 7 == 0, duration: isVideo ? 3.25 : nil)
        }
        points.append(PhotoPoint(id: "x", source: .googleTakeout, timestamp: t0, latitude: 1, longitude: 2, cityName: "Kyoto"))
        let start = Date()
        let data = try GeotagArchive.encode(points)
        let decoded = try GeotagArchive.decode(data)
        print("archive: \(data.count / 1024) KB, round trip \(Date().timeIntervalSince(start))s")
        XCTAssertEqual(decoded, points)
    }

    func testArchiveRejectsGarbage() {
        XCTAssertThrowsError(try GeotagArchive.decode(Data("nope".utf8)))
    }

    // MARK: Trips

    func testTripsExcludeHomeAndKeepStableIDs() {
        let home = HomeZone(name: "Macao", latitude: 22.1987, longitude: 113.5439)
        let points = [
            point("h", 22.2, 113.55),
            point("a", 35.68, 139.76, hours: 24), point("b", 35.69, 139.75, hours: 25), point("c", 35.01, 135.76, hours: 30),
            point("d", 48.85, 2.35, hours: 500), point("e", 48.86, 2.36, hours: 501)
        ]
        let first = TripClusterer().buildTrips(from: points, homeZones: [home])
        let second = TripClusterer().buildTrips(from: points, homeZones: [home])
        XCTAssertEqual(first.map(\.stops.count), [1, 2])
        XCTAssertEqual(first.map(\.id), second.map(\.id))
        XCTAssertEqual(first[1].mediaCount, 3)
        XCTAssertEqual(Set(first.flatMap(\.stops).map(\.id)).count, 3)
    }

    func testEvenSamplingReachesTheEnd() {
        XCTAssertEqual(Array(0..<59).evenlySampled(30).last, 58)
        XCTAssertEqual(Array(0..<3).evenlySampled(6), [0, 1, 2])
        XCTAssertEqual(Array(0..<5).evenlySampled(1), [0])
    }

    // MARK: Timelines

    func testJourneyTimelinePausesAtShowcases() {
        let t = JourneyTimeline(stopCount: 3, dwellSeconds: [0: 1, 2: 2])
        XCTAssertEqual(t.duration, 7, accuracy: 0.001)   // 1 dwell + 3 travel + 2 dwell + 1 hold
        XCTAssertEqual(t.state(at: 0.5), .init(routePosition: 0, showcaseStop: 0, showcaseTime: 0.5))
        XCTAssertEqual(t.state(at: 2.5).routePosition, 1, accuracy: 0.001)
        XCTAssertEqual(t.state(at: 5).showcaseStop, 2)
        XCTAssertEqual(t.state(at: 6.9), .init(routePosition: 2, showcaseStop: nil, showcaseTime: 0))
        XCTAssertEqual(JourneyTimeline(stopCount: 1, dwellSeconds: [:]).duration, 3)
        XCTAssertEqual(JourneyTimeline(stopCount: 0, dwellSeconds: [:]).state(at: 1).routePosition, 0)
    }

    func testSlideshowTimeline() {
        let t = SlideshowTimeline(durations: [2, 4])
        XCTAssertEqual(t.duration, 6)
        XCTAssertEqual(t.state(at: 0.5).routePosition, 0)
        XCTAssertEqual(t.state(at: 1.999).routePosition, 1, accuracy: 0.01)
        XCTAssertEqual(t.state(at: 4).slide, 1)
        XCTAssertEqual(t.state(at: 4).slideProgress, 0.5, accuracy: 0.001)
        XCTAssertEqual(t.state(at: 99).routePosition, 1)
        XCTAssertEqual(SlideshowTimeline(durations: []).state(at: 0).slide, 0)
    }

    func testShowcasePlanIgnoresExternalMediaAndPrefersClips() {
        let points = [
            point("p", 35.68, 139.76), point("v", 35.68, 139.76, hours: 1, kind: .video, duration: 20),
            point("x", 48.85, 2.35, hours: 2, source: .androidCompanion)
        ]
        let trip = TripClusterer().buildTrips(from: points, homeZones: [])[0]
        XCTAssertEqual(ShowcasePlan.items(for: trip, preferClips: true).mapValues(\.id), [0: "v"])
        XCTAssertEqual(ShowcasePlan.seconds(for: points[1]), 3)
        XCTAssertEqual(ShowcasePlan.seconds(for: points[0]), 1.6)
    }

    // MARK: Route

    func testSmartAutoFliesLongLegs() {
        let styles = RouteGeometry.legStyles(for: [(35.68, 139.76), (35.01, 135.76), (35.5, 135.8)], style: .smartAuto)
        XCTAssertEqual(styles, [.planeArc, .miniCar])
    }

    func testHeadFollowsLegs() throws {
        let legs = [
            RouteGeometry.leg(from: .zero, to: CGPoint(x: 10, y: 0), style: .miniCar, up: 1),
            RouteGeometry.leg(from: CGPoint(x: 10, y: 0), to: CGPoint(x: 20, y: 0), style: .planeArc, up: 1)
        ]
        XCTAssertEqual(try XCTUnwrap(RouteGeometry.head(along: legs, position: 0.5)).point, CGPoint(x: 5, y: 0))
        let arc = try XCTUnwrap(RouteGeometry.head(along: legs, position: 1.5))
        XCTAssertEqual(arc.point.x, 15, accuracy: 0.001)
        XCTAssertEqual(arc.point.y, 1.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(RouteGeometry.head(along: legs, position: 9)).point.x, 20, accuracy: 0.001)
        XCTAssertNil(RouteGeometry.head(along: [], position: 0))
    }

    func testLongitudesTakeTheShortWayRound() {
        XCTAssertEqual(RouteGeometry.unwrappedLongitudes([140, -122, 140]), [140, 238, 140])
        XCTAssertEqual(RouteGeometry.unwrappedLongitudes([-122, 140]), [-122, -220])
        XCTAssertEqual(RouteGeometry.unwrappedLongitudes([2, 12, 116]), [2, 12, 116])
    }

    func testPiPStaysInsideTheFrame() {
        var config = PiPMiniMapConfig()
        config.normalizedWidth = 0.5
        config.normalizedCenterX = 0.92
        config.normalizedCenterY = 0.08
        XCTAssertEqual(config.center(in: CGSize(width: 1000, height: 2000)), CGPoint(x: 750, y: 250))
    }

    func testRouteCoordinatesShiftOnlyForAMap() {
        let trip = TripClusterer().buildTrips(from: [point("a", 39.9, 116.4), point("b", 39.9, 116.4, hours: 1)], homeZones: [])[0]
        XCTAssertNotEqual(ChinaCoordinateConverter.routeCoordinates(for: trip.stops, provider: .auto)[0].latitude, 39.9, accuracy: 0.0005)
        XCTAssertEqual(ChinaCoordinateConverter.routeCoordinates(for: trip.stops, provider: .appleMaps)[0].latitude, 39.9, accuracy: 1e-9)
    }
}
