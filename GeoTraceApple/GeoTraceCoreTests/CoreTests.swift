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

    func testUnnamedPlacesNeverShowCoordinates() {
        let trip = TripClusterer().buildTrips(from: [point("a", 25.26, 51.61), point("b", 48.87, 2.32, hours: 5)], homeZones: [])[0]
        XCTAssertEqual(trip.stops.map(\.displayTitle), ["Unnamed place", "Unnamed place"])
        XCTAssertTrue(trip.title.hasPrefix("Trip "))
        XCTAssertFalse(trip.title.contains("51.61"))
    }

    func testLocalLanguages() {
        XCTAssertEqual(["JP", "TW", "MO", "CN", "fr"].map(PlaceLanguage.localLanguage(countryCode:)), ["ja", "zh-Hant", "zh-Hant", "zh-Hans", "fr"])
        XCTAssertNil(PlaceLanguage.localLanguage(countryCode: "ZZ"))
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

    func testTransitionsAreCenteredOnCutsAndKeepLength() throws {
        let t = SlideshowTimeline(durations: [2, 2, 0.5], transitionSeconds: 0.6)
        XCTAssertEqual(t.duration, 4.5)
        XCTAssertNil(t.state(at: 1).transition)
        let before = try XCTUnwrap(t.state(at: 1.85).transition), after = try XCTUnwrap(t.state(at: 2.15).transition)
        XCTAssertEqual([before.from, before.to, after.from, after.to], [0, 1, 0, 1])
        XCTAssertEqual(before.progress, 0.25, accuracy: 0.001)
        XCTAssertEqual(after.progress, 0.75, accuracy: 0.001)
        XCTAssertNil(t.state(at: 3.75).transition, "shortened to 0.4 s next to a 0.5 s slide")
        XCTAssertNotNil(t.state(at: 3.85).transition)
        XCTAssertNil(t.state(at: 4.45).transition)
    }

    func testAutomaticPickHonorsCountAndFavorites() {
        let media = (0..<100).map { point("p\($0)", 1, 1, hours: Double($0), favorite: $0 == 3 || $0 == 50) }
        XCTAssertEqual(SlidePicker.pick(20, from: media).count, 20)
        XCTAssertTrue(SlidePicker.pick(5, from: media).isSuperset(of: ["p3", "p50"]))
        XCTAssertEqual(SlidePicker.pick(500, from: media).count, 100)
        XCTAssertEqual(SlidePicker.pick(1, from: media).count, 1)
    }

    func testMixUsesOnlyRealTransitions() {
        let used = (0..<20).map { SlideTransition.mix.resolved(forCut: $0) }
        XCTAssertFalse(used.contains(.mix) || used.contains(.none))
        XCTAssertEqual(SlideTransition.fade.resolved(forCut: 4), .fade)
    }

    func testShowcasePlanIgnoresExternalMediaAndPrefersClips() {
        let points = [
            point("p", 35.68, 139.76), point("v", 35.68, 139.76, hours: 1, kind: .video, duration: 20),
            point("x", 48.85, 2.35, hours: 2, source: .androidCompanion)
        ]
        let trip = TripClusterer().buildTrips(from: points, homeZones: [])[0]
        XCTAssertEqual(ShowcasePlan.items(for: trip, preferClips: true).mapValues { $0.map(\.id) }, [0: ["v"]])
        XCTAssertEqual(ShowcasePlan.seconds(for: points[1]), 3)
        XCTAssertEqual(ShowcasePlan.seconds(for: points[0]), 1.6)
    }

    func testSeveralPhotosPerStopAndOwnChoice() throws {
        var points: [PhotoPoint] = []
        for i in 0..<10 { points.append(point("t\(i)", 35.68, 139.76, hours: Double(i) / 10)) }
        for i in 0..<4 { points.append(point("o\(i)", 34.69, 135.50, hours: 30 + Double(i) / 10)) }
        let trip = TripClusterer().buildTrips(from: points, homeZones: [])[0]
        XCTAssertEqual(trip.stops.count, 2)

        var options = JourneyPlan.Options()
        options.zoom = .wholeTrip
        options.photosPerStop = 3
        let auto = JourneyPlan(trip: trip, options: options)
        XCTAssertEqual(auto.popups.map(\.stop), [0, 0, 0, 1, 1, 1])

        options.picks = ["o2", "o0", "t9"]
        options.photoSeconds = 2
        let own = JourneyPlan(trip: trip, options: options)
        XCTAssertEqual(own.popups.map(\.point.id), ["t9", "o0", "o2"])
        XCTAssertEqual(own.popups.map(\.hasNext), [false, true, false])
        XCTAssertEqual(own.popups[2].start, own.popups[1].start + 2, accuracy: 0.001)
        XCTAssertEqual(own.popupIndex(at: own.popups[2].start + 0.1), 2)
        XCTAssertNil(own.popupIndex(at: own.popups[0].start + 2.05), "travelling")
        for popup in own.popups {
            XCTAssertEqual(own.timeline.state(at: popup.start + 1).showcaseStop, popup.stop)
        }

        options.picks = []
        XCTAssertTrue(JourneyPlan(trip: trip, options: options).popups.isEmpty)
    }

    func testPopupShapes() {
        func card(_ shape: PhotoPopupStyle.Shape, _ aspect: CGFloat = 1.5) -> PhotoPopupStyle.Layout {
            PhotoPopupStyle(shape: shape).layout(imageAspect: aspect)
        }
        XCTAssertEqual(card(.original, 0.75).photo.width / card(.original, 0.75).photo.height, 0.75, accuracy: 0.001)
        XCTAssertEqual(card(.circle).card.width, card(.circle).card.height)
        XCTAssertEqual(card(.circle).cardRadius, card(.circle).card.width / 2)
        XCTAssertGreaterThan(card(.portrait).photo.height, card(.portrait).photo.width)
        XCTAssertGreaterThan(card(.polaroid).card.height, card(.polaroid).card.width)
    }

    // MARK: Camera

    /// Hong Kong -> a walk in Kyoto (one 15 km stop) -> Osaka -> San Francisco.
    private var mixedTrip: Trip {
        var points = [point("hk", 22.31, 113.91), point("hk2", 22.31, 113.92, hours: 0.1)]
        for i in 0..<30 { points.append(point("k\(i)", 35.0 + Double(i) * 0.002, 135.76, hours: 8 + Double(i) * 0.1, favorite: i == 9)) }
        points.append(point("o", 34.69, 135.50, hours: 14))
        points.append(point("sf", 37.77, -122.42, hours: 30))
        return TripClusterer().buildTrips(from: points, homeZones: [])[0]
    }

    func testCloseZoomTracesTheWalk() {
        XCTAssertEqual(mixedTrip.stops.count, 4)
        let fine = mixedTrip.detailed(radiusKm: 0.12, maxStops: 80)
        XCTAssertGreaterThan(fine.stops.count, 20)
        XCTAssertEqual(fine.mediaCount, mixedTrip.mediaCount)
        XCTAssertLessThanOrEqual(mixedTrip.detailed(radiusKm: 0.12, maxStops: 10).stops.count, 10)
    }

    func testMarkerStaysInFrameAndCameraMovesSmoothlyAtEveryZoom() throws {
        let canvas = CGSize(width: 1080, height: 1920)
        for zoom in MapZoom.allCases where zoom != .wholeTrip {
            var options = JourneyPlan.Options()
            options.zoom = zoom
            let plan = JourneyPlan(trip: mixedTrip, options: options)
            let camera = try XCTUnwrap(plan.camera)
            let frames = Int(plan.timeline.duration * 30)
            var previous: CameraFrame?
            var widest = 0.0, closest = 1.0, fastestZoom = 0.0
            for f in 0..<frames {
                let time = Double(f) / 30
                let frame = camera.frame(at: time)
                let view = frame.visibleRect(canvas: canvas)
                XCTAssertTrue(view.contains(camera.marker(at: time)), "\(zoom) at \(time)")
                widest = max(widest, frame.span); closest = min(closest, frame.span)
                if let previous { fastestZoom = max(fastestZoom, abs(log(frame.span / previous.span))) }
                previous = frame
            }
            let shots = MapShot.plan(path: camera, canvas: canvas, frames: frames, fps: 30)
            print("\(zoom.rawValue): \(plan.trip.stops.count) stops, \(Int(plan.timeline.duration)) s, \(shots.count) maps, zoom step \(fastestZoom)")
            XCTAssertLessThan(fastestZoom, 0.35)
            XCTAssertLessThan(shots.count, 150)
            for (i, shot) in shots.enumerated() {
                XCTAssertLessThanOrEqual(shot.scale, 2.5)
                let end = i + 1 < shots.count ? shots[i + 1].firstFrame : frames
                for f in shot.firstFrame..<end {
                    let view = camera.frame(at: Double(f) / 30).visibleRect(canvas: canvas)
                    XCTAssertGreaterThanOrEqual(view.minX, shot.rect.minX - 1e-9)
                    XCTAssertGreaterThanOrEqual(view.minY, shot.rect.minY - 1e-9)
                    XCTAssertLessThanOrEqual(view.maxX, shot.rect.maxX + 1e-9)
                    XCTAssertLessThanOrEqual(view.maxY, shot.rect.maxY + 1e-9)
                }
            }
            XCTAssertGreaterThan(widest, closest)
        }
    }

    func testSingleDayPlan() {
        var options = JourneyPlan.Options()
        options.day = mixedTrip.days[0]
        let plan = JourneyPlan(trip: mixedTrip, options: options)
        XCTAssertLessThan(plan.trip.mediaCount, mixedTrip.mediaCount)
        XCTAssertGreaterThan(plan.trip.mediaCount, 0)
    }

    func testSingleStopStillHasACamera() throws {
        let trip = TripClusterer().buildTrips(from: [point("a", 35, 135), point("b", 35, 135, hours: 1)], homeZones: [])[0]
        let camera = try XCTUnwrap(JourneyPlan(trip: trip, options: .init()).camera)
        XCTAssertTrue(camera.frame(at: 1).visibleRect(canvas: CGSize(width: 9, height: 16)).contains(camera.points[0]))
    }

    // MARK: Route

    // MARK: Trip list

    private func photo(_ day: Double, _ city: String, _ country: String, _ lat: Double, _ lon: Double, favorite: Bool = false) -> PhotoPoint {
        PhotoPoint(id: "\(city)\(day)", source: .iCloudPhotoKit, timestamp: Date(timeIntervalSince1970: 1_743_465_600 + day * 86_400),
                   latitude: lat, longitude: lon, isFavorite: favorite, countryName: country, cityName: city)
    }

    private var japan: [PhotoPoint] {
        var points = [photo(0, "Narita", "Japan", 35.77, 140.39)]
        for day in [0.9, 1.3, 1.7, 2.1] { points.append(photo(day, "Tokyo", "Japan", 35.68, 139.76)) }
        for day in [3.1, 3.2, 3.3] { points.append(photo(day, "Kyoto", "Japan", 35.01, 135.76, favorite: day == 3.2)) }
        for day in [4.1, 4.2] { points.append(photo(day, "Osaka", "Japan", 34.69, 135.50)) }
        return points
    }

    func testTripNamesSayWhereNotJustFirstAndLast() throws {
        let trip = try XCTUnwrap(TripClusterer().buildTrips(from: japan, homeZones: []).first)
        XCTAssertEqual(trip.title, "Japan · Tokyo, Kyoto, Osaka +1")
        XCTAssertEqual(trip.dayCount, 5)
        XCTAssertEqual(trip.cover?.id, "Kyoto3.2")
        XCTAssertTrue(trip.matches("kyoto 2025"))
        XCTAssertFalse(trip.matches("kyoto 2024"))
        XCTAssertTrue(trip.matches(" "))
    }

    func testQuietWeekAwayStaysOneTrip() {
        let home = HomeZone(name: "Home", latitude: 22.2, longitude: 113.54, radiusKm: 25)
        let away = [photo(0, "Bali", "Indonesia", -8.4, 115.2), photo(0.1, "Bali", "Indonesia", -8.4, 115.2),
                    photo(5, "Bali", "Indonesia", -8.4, 115.2), photo(5.1, "Bali", "Indonesia", -8.4, 115.2)]
        XCTAssertEqual(TripClusterer().buildTrips(from: away, homeZones: [home]).count, 1)
        // A photo taken at home in between means there were two trips
        let homeAgain = away + [photo(3, "Macao", "Macao", 22.2, 113.54)]
        XCTAssertEqual(TripClusterer().buildTrips(from: homeAgain, homeZones: [home]).count, 2)
        // Too long, or not far from home
        let long = away + [photo(20, "Bali", "Indonesia", -8.4, 115.2), photo(20.1, "Bali", "Indonesia", -8.4, 115.2)]
        XCTAssertEqual(TripClusterer().buildTrips(from: long, homeZones: [home]).count, 2)
        let near = [0, 0.1, 5, 5.1].map { photo($0, "Hong Kong", "Hong Kong", 22.3, 114.17) }
        XCTAssertEqual(TripClusterer().buildTrips(from: near, homeZones: [home]).count, 2)
    }

    func testTripEditsSurviveARebuild() throws {
        let points = japan + (0...3).map { photo(30 + Double($0) * 0.1, "Paris", "France", 48.86, 2.35) }
        func build(_ edits: TripEdits, _ points: [PhotoPoint]) -> [Trip] {
            TripClusterer().buildTrips(from: points, homeZones: [], edits: edits)
        }
        var edits = TripEdits()
        var trips = build(edits, points)
        XCTAssertEqual(trips.count, 2)
        edits.rename(trips[1], to: "  Honeymoon ")
        edits.setCover("Osaka4.1", of: trips[1])
        edits.setHidden(true, trips[0])

        // An older photo turns up later and changes the trip's first photo
        edits = try JSONDecoder().decode(TripEdits.self, from: JSONEncoder().encode(edits))
        trips = build(edits, points + [photo(-0.5, "Narita", "Japan", 35.77, 140.39)])
        XCTAssertEqual(trips[1].headline, "Honeymoon")
        XCTAssertEqual(trips[1].cover?.id, "Osaka4.1")
        XCTAssertEqual(trips.map(\.isHidden), [true, false])

        edits.merge(trips[0], trips[1])
        trips = build(edits, points)
        XCTAssertEqual(trips.count, 1)
        XCTAssertFalse(trips[0].isHidden)
        XCTAssertEqual(trips[0].headline, "Honeymoon")

        edits.split(at: photo(30, "Paris", "France", 0, 0).timestamp)
        trips = build(edits, points)
        XCTAssertEqual(trips.map(\.headline), ["France", "Honeymoon"])
        edits.merge(trips[0], trips[1])
        edits.rename(trips[1], to: "")
        XCTAssertEqual(build(edits, points).map(\.headline), ["Japan & France"])
    }

    func testYearsAreNewestFirst() {
        let points = japan + [400, 400.1, 500, 500.1].map { photo($0, "Paris", "France", 48.86, 2.35) }
        let years = TripYear.groups(TripClusterer().buildTrips(from: points, homeZones: []))
        XCTAssertEqual(years.map(\.id), [2026, 2025])
        XCTAssertEqual(years.map(\.trips.count), [2, 1])
    }

    // MARK: Cards, captions, music

    func testCardsSurroundTheVideo() {
        let script = VideoScript(main: 10, intro: 3, outro: 4)
        XCTAssertEqual(script.duration, 17)
        XCTAssertEqual(script.card(at: 0)?.alpha, 1, "the first frame is the cover")
        XCTAssertEqual(script.card(at: 2.75)!.alpha, 0.5, accuracy: 0.001)
        XCTAssertNil(script.card(at: 8))
        XCTAssertEqual(script.card(at: 14)?.card, .ending)
        XCTAssertEqual([0, 3, 5, 13, 17].map(script.mainTime), [0, 0, 2, 10, 10])
        XCTAssertNil(VideoScript(main: 10, intro: 0, outro: 0).card(at: 10))
    }

    func testCaptionsMergeAndFade() throws {
        func caption(_ text: String) -> CaptionTrack.Caption { .init(title: text, subtitle: "") }
        let track = CaptionTrack([(0, caption("Tokyo")), (2, caption("Tokyo")), (4, caption("Kyoto"))], duration: 6)
        XCTAssertEqual(track.segments.count, 2)
        XCTAssertEqual(track.state(at: 0)?.alpha, 1)
        XCTAssertEqual(track.state(at: 2)?.alpha, 1, "no blink between slides of one place")
        XCTAssertEqual(try XCTUnwrap(track.state(at: 4.125)).alpha, 0.5, accuracy: 0.001)
        XCTAssertEqual(track.state(at: 5)?.caption.title, "Kyoto")
    }

    func testBeatTrackerFindsAClick() throws {
        // 100 beats a minute over quiet noise, starting at 0.3 s
        let rate = 11_025.0
        var seed: UInt64 = 1
        var samples = (0..<Int(rate * 30)).map { _ -> Float in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Float(seed >> 40) / Float(1 << 24) - 0.5) * 0.01
        }
        for beat in 0..<49 {
            let start = Int((0.3 + Double(beat) * 0.6) * rate)
            for i in 0..<600 where start + i < samples.count {
                samples[start + i] += Float(sin(Double(i) * 2 * .pi * 90 / rate) * exp(-Double(i) / 150)) * 0.8
            }
        }
        let beats = BeatTracker.beats(in: samples, rate: rate)
        XCTAssertGreaterThan(beats.count, 40)
        for beat in beats.dropFirst(2).dropLast(2) {
            let phase = ((beat - 0.3) / 0.6)
            XCTAssertEqual(phase, phase.rounded(), accuracy: 0.06)
        }
        XCTAssertEqual(BeatTracker.beats(in: [Float](repeating: 0, count: 60_000), rate: rate), [])
    }

    func testCutsLandOnBeats() throws {
        let track = Soundtrack(title: "", duration: 10, beats: (0..<20).map { 0.1 + Double($0) * 0.5 })
        let grid = try XCTUnwrap(BeatGrid(track: track, start: 0))
        let durations = grid.snapped([Double](repeating: 2.3, count: 12), offset: 3)   // Runs into the second repeat
        var time = 3.0
        for duration in durations {
            time += duration
            let phase = (time.truncatingRemainder(dividingBy: 10) - 0.1) / 0.5
            XCTAssertEqual(phase, phase.rounded(), accuracy: 0.001)
        }
        XCTAssertEqual(time, 3 + 2.3 * 12, accuracy: 0.3, "keeps the chosen length")
        let quick = grid.snapped([Double](repeating: 0.25, count: 20), offset: 0)
        XCTAssertEqual(quick.reduce(0, +), 5, accuracy: 0.3)
        XCTAssertGreaterThan(quick.min()!, 0.09)
        XCTAssertNil(BeatGrid(track: Soundtrack(title: "", duration: 10, beats: []), start: 0))
    }

    func testSmartPickerSpreadsAndSkipsBursts() {
        var media = japan
        for i in 1...30 { media.append(photo(1.3 + Double(i) / 86_400, "Tokyo", "Japan", 35.68, 139.76)) }
        let groups = SmartPicker.groups(5, from: media)
        XCTAssertEqual(groups.count, 5)
        XCTAssertLessThan(groups.flatMap { $0 }.count, 16)
        XCTAssertTrue(groups.contains { $0.map(\.id) == ["Kyoto3.2"] }, "a favorite wins its group")
        XCTAssertEqual(SmartPicker.groups(50, from: japan).count, japan.count)
        let pace = SmartPicker.pace(seconds: 30)
        XCTAssertEqual(Double(pace.slides) * pace.photoSeconds + 7, 30, accuracy: 0.01)
    }

    func testYearInReview() throws {
        let points = japan + [40, 40.1].map { photo($0, "Paris", "France", 48.86, 2.35) }
        let trips = TripClusterer().buildTrips(from: points, homeZones: [])
        let year = try XCTUnwrap(Trip(year: TripYear.groups(trips)[0]))
        XCTAssertEqual(year.headline, "2025 in Review")
        XCTAssertEqual(year.stops.first?.title, "Narita")
        let stats = TripStats(year)
        XCTAssertEqual(stats.items.map(\.label), ["trips", "days", "countries & regions", "cities", "km", "memories"])
        XCTAssertEqual(stats.items.map(\.value).prefix(4), ["2", "6", "2", "5"])
        XCTAssertNotNil(stats.countryCodes)
        XCTAssertNil(TripStats(trips[0]).countryCodes)
        XCTAssertEqual(year.condensed(maxStops: 2).stops.map(\.title), ["Tokyo", "Kyoto"])

        let plan = JourneyPlan(trip: trips[1], options: .init())
        let captions = try XCTUnwrap(CaptionTrack.journey(plan, style: .place))
        XCTAssertEqual(captions.segments.map(\.caption.title), ["Narita", "Tokyo", "Kyoto", "Osaka"])
    }

    func testSmartAutoFliesLongLegs() {
        let styles = RouteGeometry.legStyles(for: [(35.68, 139.76), (35.01, 135.76), (35.5, 135.8)], style: .smartAuto)
        XCTAssertEqual(styles, [.planeArc, .miniCar])
    }

    func testSmartAutoWalksShortLegs() {
        // About 550 m, then 2.2 km
        let places = [(lat: 35.680, lon: 139.76), (lat: 35.685, lon: 139.76), (lat: 35.705, lon: 139.76)]
        XCTAssertEqual(RouteGeometry.legStyles(for: places, style: .smartAuto), [.walk, .miniCar])
        XCTAssertEqual(RouteAnimationStyle(rawValue: "Auto (Car / Plane)"), .smartAuto, "saved settings must still load")
    }

    func testWalkerKeepsAFootOnTheGroundAndStaysInItsBadge() {
        for i in 0...40 {
            let figure = WalkingFigure(stride: Double(i) / 40)
            let points = figure.limbs.flatMap { $0 }
            XCTAssertEqual(Double(points.map(\.y).min()!), -0.86, accuracy: 0.001)
            XCTAssertLessThan(Double(figure.head.maxY), 1.05)
            XCTAssertTrue(points.allSatisfy { hypot($0.x, $0.y) < 1.1 })
        }
    }

    func testStrideIsWholeAtStops() {
        let timeline = JourneyTimeline(stopCount: 3, dwellSeconds: [1: 1], legSeconds: [2, 0.6])
        XCTAssertEqual(timeline.state(at: 1.99999).stride, 3, accuracy: 0.001)
        XCTAssertEqual(timeline.state(at: 2.5).stride, 0)
        XCTAssertEqual(timeline.state(at: 3.3).stride, 0.5, accuracy: 0.001)

        let slides = SlideshowTimeline(durations: [4, 4])
        XCTAssertEqual(slides.state(at: 1).stride, 0)
        XCTAssertEqual(slides.state(at: 3.99999).stride, 4, accuracy: 0.001)
        XCTAssertEqual(slides.state(at: 6).stride, 0)

        let places = [(lat: 35.68, lon: 139.76), (lat: 35.6801, lon: 139.76), (lat: 35.685, lon: 139.76)]
        XCTAssertEqual(RouteGeometry.stride(0.4, at: 0.5, along: places), 0, "same spot")
        XCTAssertEqual(RouteGeometry.stride(0.4, at: 1.5, along: places), 0.4)
        XCTAssertEqual(RouteGeometry.stride(0.4, at: 2, along: places), 0)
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
