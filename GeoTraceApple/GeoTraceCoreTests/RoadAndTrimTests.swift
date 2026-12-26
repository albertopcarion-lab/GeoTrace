import XCTest
@testable import GeoTraceCore

final class RoadAndTrimTests: XCTestCase {
    private let places = [(lat: 35.0, lon: 135.0), (lat: 35.0, lon: 135.5), (lat: 35.0, lon: 135.505), (lat: 35.0, lon: 140.0)]

    func testLegsThatCanFollowRoads() throws {
        let styles = RouteGeometry.legStyles(for: places, style: .smartAuto)
        XCTAssertEqual(styles, [.miniCar, .walk, .planeArc])
        let legs = RoadPaths.legs(along: places, styles: styles)
        XCTAssertEqual(legs.map(\.isWalk), [false, true], "flights have no road")
        XCTAssertNil(RoadPaths.Leg(from: places[0], to: (35.0, 135.0001), style: .walk), "same spot")
        XCTAssertNil(RoadPaths.Leg(from: places[2], to: places[3], style: .dashedLine), "too far to guess a drive")
        XCTAssertNotNil(RoadPaths.Leg(from: places[2], to: places[3], style: .miniCar))
        XCTAssertTrue(legs[0].accepts(roadKm: 90))
        XCTAssertFalse(legs[0].accepts(roadKm: 900))
    }

    func testRouteFollowsKnownRoads() throws {
        let styles = RouteGeometry.legStyles(for: places, style: .smartAuto)
        var roads = RoadPaths()
        roads.add([(35.0, 135.0), (35.2, 135.0), (35.2, 135.5), (35.0, 135.5)], for: RoadPaths.legs(along: places, styles: styles)[0])
        let bent = CameraPath.worldLegs(places, styles: styles, roads: roads)
        let straight = CameraPath.worldLegs(places, styles: styles)
        XCTAssertEqual(straight[0].count, 2)
        XCTAssertEqual(bent[0].count, 6)
        XCTAssertEqual(bent[0].first, straight[0].first)
        XCTAssertEqual(bent[0].last, straight[0].last)
        XCTAssertEqual(bent[1], straight[1], "unknown leg stays straight")
        // Halfway along by distance is the middle of the northern stretch
        let middle = try XCTUnwrap(RouteGeometry.point(along: bent, position: 0.5))
        let expected = WorldMap.point(lat: 35.2, unwrappedLon: 135.25)
        XCTAssertEqual(middle.x, expected.x, accuracy: 1e-6)
        XCTAssertEqual(middle.y, expected.y, accuracy: 1e-6)
    }

    func testRoadAcrossTheDateLine() {
        let places = [(lat: 0.0, lon: 179.9), (lat: 0.0, lon: -179.9)]
        var roads = RoadPaths()
        let leg = RoadPaths.legs(along: places, styles: [.miniCar])[0]
        roads.add([(0.01, 179.95), (0.02, -179.95)], for: leg)
        let points = CameraPath.worldLegs(places, styles: [.miniCar], roads: roads)[0]
        XCTAssertEqual(points.map(\.x), points.map(\.x).sorted(), "never jumps back around the world")
        XCTAssertLessThan(points[3].x - points[0].x, 0.01)
    }

    func testPackingAndSimplifying() {
        let road: [RoadPaths.Place] = (0..<5000).map { i -> RoadPaths.Place in
            let step = Double(i)
            return (lat: 35 + step * 0.0004, lon: 135 + sin(step / 40) * 0.02)
        }
        let kept = RoadPaths.simplified(road)
        XCTAssertLessThanOrEqual(kept.count, RoadPaths.maxPoints)
        XCTAssertGreaterThan(kept.count, 50, "bends survive")
        XCTAssertEqual(kept.last?.lat, road.last?.lat)
        let back = RoadPaths.unpack(RoadPaths.pack(kept))
        XCTAssertEqual(back.count, kept.count)
        for (a, b) in zip(back, kept) { XCTAssertEqual(a.lon, b.lon, accuracy: 0.00001) }
        XCTAssertTrue(RoadPaths.unpack(Data()).isEmpty)
        let line: [RoadPaths.Place] = (0..<100).map { (lat: 35.0, lon: 135 + Double($0) * 0.001) }
        XCTAssertEqual(RoadPaths.simplified(line).count, 2)
    }

    func testPlanSwitchesRoadsOff() {
        let stops = places.enumerated().map { i, p in
            TripStop(slide: PhotoPoint(id: "\(i)", source: .iCloudPhotoKit, timestamp: Date(timeIntervalSince1970: Double(i) * 3600), latitude: p.lat, longitude: p.lon))
        }
        let trip = Trip(title: "T", startDate: stops[0].arrivalDate, endDate: stops[3].arrivalDate, countries: ["Japan"], stops: stops, totalDistanceKm: 1)
        var options = JourneyPlan.Options()
        XCTAssertEqual(JourneyPlan(trip: trip, options: options).roadLegs.count, 2)
        options.followsRoads = false
        XCTAssertTrue(JourneyPlan(trip: trip, options: options).roadLegs.isEmpty)
    }

    func testTrimStaysInsideTheClip() {
        let trim = ClipTrim(start: 8, length: 5, clipLength: 10)
        XCTAssertEqual(trim.start, 5)
        XCTAssertEqual(trim.end, 10)
        XCTAssertEqual(trim.moving(to: -3, clipLength: 10).start, 0)
        let early = trim.movingStart(to: 2, clipLength: 10)
        XCTAssertEqual(early.start, 2)
        XCTAssertEqual(early.end, 10)
        XCTAssertEqual(trim.movingStart(to: 99, clipLength: 10).length, ClipTrim.shortest)
        XCTAssertEqual(ClipTrim(start: 0, length: 3, clipLength: 10).movingEnd(to: 20, clipLength: 10).end, 10)
        XCTAssertEqual(ClipTrim(start: 0, length: 5, clipLength: 0.3).length, 0.3, "very short clip")
        XCTAssertEqual(ClipTrim(start: 0, length: 60, clipLength: 200).movingEnd(to: 150, clipLength: 200).length, ClipTrim.longest)
    }

    func testTrimDecidesTheSectionAndLength() {
        XCTAssertEqual(ClipWindow.start(clipLength: 20, slot: 4), 8, "middle by itself")
        XCTAssertEqual(ClipWindow.start(clipLength: 20, slot: 4, trim: ClipTrim(start: 2, length: 4, clipLength: 20)), 2)
        XCTAssertEqual(ClipWindow.start(clipLength: 20, slot: 5, trim: ClipTrim(start: 16, length: 4, clipLength: 20)), 15, "slot stretched to a beat")

        let clip = PhotoPoint(id: "v", source: .iCloudPhotoKit, kind: .video, timestamp: .distantPast, latitude: 1, longitude: 1, durationSeconds: 20)
        let stop = TripStop(slide: clip)
        let trip = Trip(title: "T", startDate: .distantPast, endDate: .distantPast, countries: [], stops: [stop], totalDistanceKm: 0)
        let trimmed = trip.trimmed(by: ["v": ClipTrim(start: 1, length: 9, clipLength: 20)]).stops[0].photoPoints[0]
        XCTAssertEqual(ShowcasePlan.seconds(for: trimmed), 9)
        XCTAssertEqual(SlideshowTimeline.seconds(for: trimmed, photoSeconds: 2, maxClipSeconds: 5), 9)
        XCTAssertEqual(SlideshowTimeline.seconds(for: clip, photoSeconds: 2, maxClipSeconds: 5), 5)
    }
}
