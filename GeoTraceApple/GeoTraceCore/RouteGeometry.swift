import Foundation
import CoreGraphics

/// Route shape shared by the live preview and the exporter.
public enum RouteGeometry {
    /// Legs longer than this are drawn as flights in `smartAuto`.
    public static let flightThresholdKm = 300.0
    /// Legs up to this length are walked in `smartAuto`.
    public static let walkThresholdKm = 1.5

    /// Longitudes adjusted by whole turns so each step takes the short way round.
    /// Tokyo to San Francisco becomes 139.8 -> 237.6 instead of jumping back across the Atlantic.
    public static func unwrappedLongitudes(_ longitudes: [Double]) -> [Double] {
        var result: [Double] = []
        for lon in longitudes {
            guard let previous = result.last else {
                result.append(lon)
                continue
            }
            let turns = ((previous - lon) / 360).rounded()
            result.append(lon + turns * 360)
        }
        return result
    }

    /// Vehicle for the leg leaving each stop.
    public static func legStyles(
        for coordinates: [(lat: Double, lon: Double)],
        style: RouteAnimationStyle
    ) -> [RouteAnimationStyle] {
        guard coordinates.count >= 2 else { return [] }
        return zip(coordinates, coordinates.dropFirst()).map { a, b in
            guard style == .smartAuto else { return style }
            let km = TripClusterer.distanceKm(lat1: a.lat, lon1: a.lon, lat2: b.lat, lon2: b.lon)
            return km > flightThresholdKm ? .planeArc : (km > walkThresholdKm ? .miniCar : .walk)
        }
    }

    /// `stride`, or 0 between photos taken at one spot, where the walker should stand still.
    public static func stride(_ stride: Double, at position: Double, along coordinates: [(lat: Double, lon: Double)]) -> Double {
        let from = Int(max(0, position))
        guard coordinates.indices.contains(from + 1) else { return 0 }
        let a = coordinates[from], b = coordinates[from + 1]
        return TripClusterer.distanceKm(lat1: a.lat, lon1: a.lon, lat2: b.lat, lon2: b.lon) < 0.03 ? 0 : stride
    }

    /// Points along one leg. Flights bow toward the top of the map; everything else is straight or follows `via`.
    /// - Parameter via: points of the road in between.
    /// - Parameter up: +1 when y grows upward (CGContext), -1 when it grows downward (MapKit, SwiftUI).
    public static func leg(from a: CGPoint, to b: CGPoint, style: RouteAnimationStyle, up: CGFloat, via: [CGPoint] = []) -> [CGPoint] {
        guard style == .planeArc else { return [a] + via + [b] }
        let control = CGPoint(
            x: (a.x + b.x) / 2,
            y: (a.y + b.y) / 2 + up * hypot(b.x - a.x, b.y - a.y) * 0.3
        )
        let steps = 24
        return (0...steps).map { i in
            let t = CGFloat(i) / CGFloat(steps)
            // Quadratic Bezier weights
            let start: CGFloat = (1 - t) * (1 - t)
            let middle: CGFloat = 2 * (1 - t) * t
            let end: CGFloat = t * t
            let x: CGFloat = start * a.x + middle * control.x + end * b.x
            let y: CGFloat = start * a.y + middle * control.y + end * b.y
            return CGPoint(x: x, y: y)
        }
    }

    /// Gentle start and stop.
    static func ease(_ t: Double) -> Double {
        t < 0.5 ? 8 * t * t * t * t : 1 - pow(-2 * t + 2, 4) / 2
    }

    /// Marker location only; cheap enough to sample many times per frame.
    static func point(along legs: [[CGPoint]], position: Double) -> CGPoint? {
        guard !legs.isEmpty else { return nil }
        let clamped = max(0, min(Double(legs.count), position))
        let leg = legs[min(legs.count - 1, Int(clamped))]
        guard leg.count >= 2 else { return leg.first }
        return spot(on: leg, at: clamped - Double(min(legs.count - 1, Int(clamped)))).point
    }

    /// Point a fraction (0...1) of the way along a leg by distance, and the segment it is on.
    /// Roads have many short pieces and a few long ones; going by distance keeps the speed even.
    static func spot(on leg: [CGPoint], at fraction: Double) -> (point: CGPoint, segment: Int) {
        func place(_ i: Int, _ f: CGFloat) -> CGPoint {
            CGPoint(x: leg[i].x + (leg[i + 1].x - leg[i].x) * f, y: leg[i].y + (leg[i + 1].y - leg[i].y) * f)
        }
        if leg.count == 2 { return (place(0, CGFloat(fraction)), 0) }
        var total: CGFloat = 0
        for i in 1..<leg.count { total += hypot(leg[i].x - leg[i - 1].x, leg[i].y - leg[i - 1].y) }
        var left = total * CGFloat(max(0, min(1, fraction)))
        for i in 0..<(leg.count - 1) {
            let length = hypot(leg[i + 1].x - leg[i].x, leg[i + 1].y - leg[i].y)
            if left <= length, length > 0 { return (place(i, left / length), i) }
            left -= length
        }
        return (leg[leg.count - 1], leg.count - 2)
    }

    /// Stops worth a pin: skips ones practically on top of the previous pin.
    public static func pinIndices(for coordinates: [(lat: Double, lon: Double)], minKm: Double = 0.05) -> [Int] {
        var kept: [Int] = []
        for (i, c) in coordinates.enumerated() {
            if let last = kept.last,
               TripClusterer.distanceKm(lat1: coordinates[last].lat, lon1: coordinates[last].lon, lat2: c.lat, lon2: c.lon) < minKm {
                continue
            }
            kept.append(i)
        }
        return kept
    }

    public struct Head: Sendable {
        public var point: CGPoint
        public var angle: CGFloat
        public var legIndex: Int
        /// Everything travelled so far, ending at `point`.
        public var travelled: [CGPoint]
        /// The part of the current leg already travelled.
        public var currentLeg: [CGPoint]
        /// Which way the leg goes as a whole, so a walker doesn't turn around at every bend.
        public var facesLeft: Bool
    }

    public static func head(along legs: [[CGPoint]], position: Double) -> Head? {
        guard !legs.isEmpty else { return nil }
        let clamped = max(0, min(Double(legs.count), position))
        let index = min(legs.count - 1, Int(clamped))
        let leg = legs[index]
        guard leg.count >= 2 else { return nil }

        let fraction = clamped - Double(index)
        let (point, segment) = spot(on: leg, at: fraction)
        let currentLeg = leg[...segment] + [point]
        // Looks a little behind and ahead, so vehicles steer through bends instead of twitching
        var a = leg[segment], b = leg[segment + 1]
        if leg.count > 2 {
            a = spot(on: leg, at: fraction - 0.015).point
            b = spot(on: leg, at: fraction + 0.015).point
        }
        let first = leg[0], last = leg[leg.count - 1]
        return Head(
            point: point,
            angle: atan2(b.y - a.y, b.x - a.x),
            legIndex: index,
            travelled: legs[..<index].flatMap { $0 } + currentLeg,
            currentLeg: Array(currentLeg),
            facesLeft: last.x - first.x < -0.001 * hypot(last.x - first.x, last.y - first.y)
        )
    }
}
