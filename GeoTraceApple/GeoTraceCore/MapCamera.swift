import Foundation
import CoreGraphics

/// How close the map camera stays while it follows the route.
public enum MapZoom: String, CaseIterable, Identifiable, Codable, Sendable {
    case wholeTrip = "Whole Trip"
    case auto = "Auto"
    case country = "Country"
    case region = "Region"
    case city = "City"
    case street = "Street"

    public var id: String { rawValue }

    /// Kilometers across the short side of the frame while at a stop.
    var spanKm: Double? {
        switch self {
        case .wholeTrip, .auto: return nil
        case .country: return 900
        case .region: return 150
        case .city: return 14
        case .street: return 1.4
        }
    }

    /// Stops closer than this are merged. Close zooms need the walking path, not one dot per city.
    var stopRadiusKm: Double? {
        switch self {
        case .wholeTrip, .country, .region: return nil
        case .auto: return 0.6
        case .city: return 1.0
        case .street: return 0.12
        }
    }
}

/// Flat (Mercator) world: x and y run 0...1 with y pointing down, like MapKit's map points.
/// x may leave 0...1 on routes that cross the 180th meridian.
public enum WorldMap {
    public static func point(lat: Double, unwrappedLon: Double) -> CGPoint {
        let phi = max(-85, min(85, lat)) * .pi / 180
        return CGPoint(x: (unwrappedLon + 180) / 360, y: 0.5 - log(tan(.pi / 4 + phi / 2)) / (2 * .pi))
    }

    /// World widths per kilometer at a height on the map.
    public static func unitsPerKm(atY y: Double) -> Double {
        let phi = atan(sinh((0.5 - y) * 2 * .pi))
        return 1 / (40_075 * max(0.05, cos(phi)))
    }
}

public struct CameraFrame: Sendable, Equatable {
    public var center: CGPoint
    /// World units across the short side of the canvas.
    public var span: Double

    public func visibleRect(canvas: CGSize) -> CGRect {
        let short = min(canvas.width, canvas.height)
        let w = CGFloat(span) * canvas.width / short, h = CGFloat(span) * canvas.height / short
        // Don't look past the poles
        let y = h >= 1 ? 0.5 : max(h / 2, min(1 - h / 2, center.y))
        return CGRect(x: center.x - w / 2, y: y - h / 2, width: w, height: h)
    }
}

/// Follows the route marker, pulling back on long legs and closing in at stops.
public struct CameraPath: Sendable {
    /// Route in world space; the exporter and preview draw the same legs.
    public let points: [CGPoint]
    public let legs: [[CGPoint]]
    private let stopSpans: [Double]     // ln(world units)
    private let legBumps: [Double]      // extra ln(span) at mid-leg
    private let position: @Sendable (Double) -> Double

    /// - Parameter position: route position (0 = first stop, 1 = second...) at a time in seconds.
    public init?(
        coordinates: [(lat: Double, lon: Double)], legStyles: [RouteAnimationStyle], roads: RoadPaths = RoadPaths(), zoom: MapZoom,
        position: @escaping @Sendable (Double) -> Double
    ) {
        guard zoom != .wholeTrip, !coordinates.isEmpty else { return nil }
        let points = Self.worldPoints(coordinates)
        self.points = points
        self.legs = Self.worldLegs(coordinates, styles: legStyles, roads: roads)
        self.position = position
        let kms = Self.legKilometers(coordinates)
        let spans = Self.spansKm(legKilometers: kms, zoom: zoom)
        let lnSpans = zip(spans, points).map { log($0 * WorldMap.unitsPerKm(atY: Double($1.y))) }
        stopSpans = lnSpans
        legBumps = legs.indices.map { i in
            Self.bump(km: kms[i], from: spans[i], to: spans[i + 1])
        }
    }

    public static func worldPoints(_ coordinates: [(lat: Double, lon: Double)]) -> [CGPoint] {
        zip(coordinates, RouteGeometry.unwrappedLongitudes(coordinates.map(\.lon))).map {
            WorldMap.point(lat: $0.lat, unwrappedLon: $1)
        }
    }

    /// The route in world space, along the roads that are known.
    public static func worldLegs(
        _ coordinates: [(lat: Double, lon: Double)], styles: [RouteAnimationStyle], roads: RoadPaths = RoadPaths()
    ) -> [[CGPoint]] {
        let points = worldPoints(coordinates)
        let between = roads.between(coordinates, styles: styles)
        return styles.indices.map { i in
            // Continues from the stop's own longitude, which may be past the 180th meridian
            let start = Double(points[i].x) * 360 - 180
            let lons = RouteGeometry.unwrappedLongitudes([start] + between[i].map(\.lon)).dropFirst()
            let via = zip(between[i], lons).map { WorldMap.point(lat: $0.lat, unwrappedLon: $1) }
            return RouteGeometry.leg(from: points[i], to: points[i + 1], style: styles[i], up: -1, via: via)
        }
    }

    static func legKilometers(_ c: [(lat: Double, lon: Double)]) -> [Double] {
        zip(c, c.dropFirst()).map { TripClusterer.distanceKm(lat1: $0.lat, lon1: $0.lon, lat2: $1.lat, lon2: $1.lon) }
    }

    static func spansKm(legKilometers kms: [Double], zoom: MapZoom) -> [Double] {
        if let fixed = zoom.spanKm { return Array(repeating: fixed, count: kms.count + 1) }
        // Auto: close enough to see the nearest hop, evened out over neighboring stops
        let raw = (0...kms.count).map { i -> Double in
            let near = [i > 0 ? kms[i - 1] : nil, i < kms.count ? kms[i] : nil].compactMap { $0 }.min() ?? 5
            return log(max(1.5, min(400, near * 2.5)))
        }
        return raw.indices.map { i in
            let window = raw[max(0, i - 1)...min(raw.count - 1, i + 1)]
            return exp(window.reduce(0, +) / Double(window.count))
        }
    }

    /// How far to pull back (natural log) so both ends of a long leg come into view.
    static func bump(km: Double, from a: Double, to b: Double) -> Double {
        max(0, log(max(0.001, km * 1.5)) - (log(a) + log(b)) / 2)
    }

    private func lnSpan(at position: Double) -> Double {
        let p = max(0, min(Double(stopSpans.count - 1), position))
        guard !legs.isEmpty else { return stopSpans[0] }
        let i = min(legs.count - 1, Int(p))
        let f = p - Double(i)
        let wave = sin(.pi * f)
        // The square root widens quickly near the ends, keeping pace with the marker
        return stopSpans[i] * (1 - f) + stopSpans[i + 1] * f + legBumps[i] * pow(wave, 0.35)
    }

    public func marker(at time: Double) -> CGPoint {
        RouteGeometry.point(along: legs, position: position(time)) ?? points[0]
    }

    public func frame(at time: Double) -> CameraFrame {
        // A short average over time rounds off corners and stops
        var x = 0.0, y = 0.0, ln = 0.0
        let offsets = [-0.3, -0.2, -0.1, 0, 0.1, 0.2, 0.3]
        for offset in offsets {
            let p = position(max(0, time + offset))
            let m = RouteGeometry.point(along: legs, position: p) ?? points[0]
            x += Double(m.x); y += Double(m.y); ln += lnSpan(at: p)
        }
        let n = Double(offsets.count)
        // Never wider than the world
        let span = min(0.5, exp(ln / n))
        // Smoothing may lag behind a fast marker: keep it well inside the frame
        let marker = marker(at: time)
        let reach = span * 0.25
        return CameraFrame(
            center: CGPoint(
                x: max(Double(marker.x) - reach, min(Double(marker.x) + reach, x / n)),
                y: max(Double(marker.y) - reach, min(Double(marker.y) + reach, y / n))
            ),
            span: span
        )
    }
}

/// Splits a moving shot into still map images that are each reused for as many frames as possible.
public struct MapShot: Sendable, Equatable {
    public var firstFrame: Int
    public var rect: CGRect
    /// Image size relative to the canvas, so the closest frame using it is still sharp.
    public var scale: CGFloat

    static let maxScale: CGFloat = 1.7

    public static func plan(path: CameraPath, canvas: CGSize, frames: Int, fps: Double) -> [MapShot] {
        var shots: [MapShot] = []
        var start = 0
        var union = CGRect.null
        var smallest = CGFloat.infinity

        func close() {
            // Grow the union to the canvas shape
            let aspect = canvas.width / canvas.height
            let w = max(union.width, union.height * aspect), h = w / aspect
            let y = h >= 1 ? 0.5 - h / 2 : max(0, min(1 - h, union.midY - h / 2))
            let rect = CGRect(x: union.midX - w / 2, y: y, width: w, height: h)
            shots.append(MapShot(firstFrame: start, rect: rect, scale: max(1, w / smallest)))
        }
        for frame in 0..<max(1, frames) {
            let view = path.frame(at: Double(frame) / fps).visibleRect(canvas: canvas)
            let grown = union.union(view)
            let limit = min(smallest, view.width) * maxScale
            let fitted = max(grown.width, grown.height * canvas.width / canvas.height)
            // Also keep each image from reaching past the poles
            if !union.isNull && (fitted > limit || fitted * canvas.height / canvas.width > 1) {
                close()
                start = frame
                union = view
                smallest = view.width
            } else {
                union = grown
                smallest = min(smallest, view.width)
            }
        }
        close()
        return shots
    }
}
