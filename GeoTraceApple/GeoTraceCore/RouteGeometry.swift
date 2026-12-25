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

    /// Points along one leg. Flights bow toward the top of the map; everything else is straight.
    /// - Parameter up: +1 when y grows upward (CGContext), -1 when it grows downward (MapKit, SwiftUI).
    public static func leg(from a: CGPoint, to b: CGPoint, style: RouteAnimationStyle, up: CGFloat) -> [CGPoint] {
        guard style == .planeArc else { return [a, b] }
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
        let exact = (clamped - Double(min(legs.count - 1, Int(clamped)))) * Double(leg.count - 1)
        let i = min(leg.count - 2, Int(exact))
        let f = CGFloat(exact - Double(i))
        return CGPoint(x: leg[i].x + (leg[i + 1].x - leg[i].x) * f, y: leg[i].y + (leg[i + 1].y - leg[i].y) * f)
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
        public var facesLeft: Bool { cos(angle) < -0.001 }
    }

    public static func head(along legs: [[CGPoint]], position: Double) -> Head? {
        guard !legs.isEmpty else { return nil }
        let clamped = max(0, min(Double(legs.count), position))
        let index = min(legs.count - 1, Int(clamped))
        let leg = legs[index]
        guard leg.count >= 2 else { return nil }

        let exact = (clamped - Double(index)) * Double(leg.count - 1)
        let i = min(leg.count - 2, Int(exact))
        let f = CGFloat(exact - Double(i))
        let a = leg[i], b = leg[i + 1]
        let point = CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
        let currentLeg = leg[...i] + [point]
        return Head(
            point: point,
            angle: atan2(b.y - a.y, b.x - a.x),
            legIndex: index,
            travelled: legs[..<index].flatMap { $0 } + currentLeg,
            currentLeg: Array(currentLeg)
        )
    }
}
