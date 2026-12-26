import Foundation

/// Roads and footpaths found between stops. Legs without one are drawn as straight lines.
/// All coordinates are the ones shown on the map (shifted in Mainland China), not raw GPS.
public struct RoadPaths: Sendable, Equatable {
    public typealias Place = (lat: Double, lon: Double)

    /// One stretch between two stops that a road can be looked up for.
    public struct Leg: Hashable, Sendable {
        public let fromLat: Double, fromLon: Double, toLat: Double, toLon: Double
        public let isWalk: Bool

        /// Nil for flights, stops at one spot, and distances nobody would drive.
        public init?(from a: Place, to b: Place, style: RouteAnimationStyle) {
            let km = TripClusterer.distanceKm(lat1: a.lat, lon1: a.lon, lat2: b.lat, lon2: b.lon)
            // A far hop in a style that isn't a vehicle was most likely a flight
            let limit = style == .miniCar || style == .train ? RoadPaths.maxKm : RouteGeometry.flightThresholdKm
            guard style != .planeArc, km >= RoadPaths.minKm, km <= limit else { return nil }
            // About 10 m, so the same stop is found again after small changes
            func round(_ x: Double) -> Double { (x * 10_000).rounded() / 10_000 }
            fromLat = round(a.lat); fromLon = round(a.lon); toLat = round(b.lat); toLon = round(b.lon)
            isWalk = style == .walk || (style != .miniCar && km <= RouteGeometry.walkThresholdKm)
        }

        public var km: Double { TripClusterer.distanceKm(lat1: fromLat, lon1: fromLon, lat2: toLat, lon2: toLon) }
        public var key: String {
            "\(isWalk ? "w" : "c")|" + [fromLat, fromLon, toLat, toLon].map { String(Int(($0 * 10_000).rounded())) }.joined(separator: ",")
        }

        /// Whether a road of this length is a believable way between the stops, not a tour around a bay.
        public func accepts(roadKm: Double) -> Bool { roadKm <= km * 5 + 2 }
    }

    public static let minKm = 0.05
    public static let maxKm = 1500.0
    static let maxPoints = 300

    /// `Leg.key` -> points of the road, packed. Empty when it is known that there is none.
    public private(set) var packed: [String: Data]
    /// Changes with every new road; cheaper to compare than the roads.
    public private(set) var revision = 0

    public init(packed: [String: Data] = [:]) { self.packed = packed }

    public static func == (a: RoadPaths, b: RoadPaths) -> Bool { a.revision == b.revision && a.packed.count == b.packed.count }

    public func knows(_ leg: Leg) -> Bool { packed[leg.key] != nil }

    /// - Parameter points: empty when there is no road.
    public mutating func add(_ points: [Place], for leg: Leg) {
        packed[leg.key] = Self.pack(Self.simplified(points))
        revision += 1
    }

    /// Legs of a route that can follow a road.
    public static func legs(along places: [Place], styles: [RouteAnimationStyle]) -> [Leg] {
        styles.indices.compactMap { Leg(from: places[$0], to: places[$0 + 1], style: styles[$0]) }
    }

    /// Points between each pair of stops, for every leg of a route.
    public func between(_ places: [Place], styles: [RouteAnimationStyle]) -> [[Place]] {
        styles.indices.map { i in
            guard !packed.isEmpty, let leg = Leg(from: places[i], to: places[i + 1], style: styles[i]) else { return [] }
            return packed[leg.key].map(Self.unpack) ?? []
        }
    }

    // MARK: Storage

    static func pack(_ points: [Place]) -> Data {
        var values: [Int32] = []
        for p in points {
            values.append(Int32((p.lat * 100_000).rounded()).littleEndian)
            values.append(Int32((p.lon * 100_000).rounded()).littleEndian)
        }
        return values.withUnsafeBytes { Data($0) }
    }

    static func unpack(_ data: Data) -> [Place] {
        var values = [Int32](repeating: 0, count: data.count / 4)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return stride(from: 0, to: values.count - 1, by: 2).map {
            (Double(Int32(littleEndian: values[$0])) / 100_000, Double(Int32(littleEndian: values[$0 + 1])) / 100_000)
        }
    }

    /// Drops points that make no visible difference, more of them on long roads.
    static func simplified(_ points: [Place]) -> [Place] {
        guard points.count > 2 else { return points }
        let shrink = cos(points[0].lat * .pi / 180)
        let lons = RouteGeometry.unwrappedLongitudes(points.map(\.lon))
        let flat = zip(points, lons).map { (x: $1 * 111_320 * shrink, y: $0.lat * 111_320) }   // Meters
        var tolerance = 6.0
        while true {
            let kept = Self.kept(flat, tolerance: tolerance)
            if kept.count <= maxPoints { return kept.map { points[$0] } }
            tolerance *= 1.5
        }
    }

    /// Douglas-Peucker without recursion.
    private static func kept(_ p: [(x: Double, y: Double)], tolerance: Double) -> [Int] {
        var keep = [Bool](repeating: false, count: p.count)
        keep[0] = true
        keep[p.count - 1] = true
        var open = [(0, p.count - 1)]
        while let (a, b) = open.popLast() {
            guard b - a > 1 else { continue }
            let dx = p[b].x - p[a].x, dy = p[b].y - p[a].y, square = dx * dx + dy * dy
            var worst = 0.0, at = a
            for i in (a + 1)..<b {
                let t = square == 0 ? 0 : max(0, min(1, ((p[i].x - p[a].x) * dx + (p[i].y - p[a].y) * dy) / square))
                let distance = hypot(p[i].x - p[a].x - t * dx, p[i].y - p[a].y - t * dy)
                if distance > worst { (worst, at) = (distance, i) }
            }
            if worst > tolerance {
                keep[at] = true
                open.append((a, at))
                open.append((at, b))
            }
        }
        return keep.indices.filter { keep[$0] }
    }
}
