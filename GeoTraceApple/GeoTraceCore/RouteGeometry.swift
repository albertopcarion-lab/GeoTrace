import Foundation
import CoreGraphics

/// Route shape shared by the live preview and the exporter.
public enum RouteGeometry {
    /// Legs longer than this are drawn as flights in `smartAuto`.
    public static let flightThresholdKm = 300.0

    /// Vehicle for the leg leaving each stop.
    public static func legStyles(
        for coordinates: [(lat: Double, lon: Double)],
        style: RouteAnimationStyle
    ) -> [RouteAnimationStyle] {
        guard coordinates.count >= 2 else { return [] }
        return zip(coordinates, coordinates.dropFirst()).map { a, b in
            guard style == .smartAuto else { return style }
            let km = TripClusterer.distanceKm(lat1: a.lat, lon1: a.lon, lat2: b.lat, lon2: b.lon)
            return km > flightThresholdKm ? .planeArc : .miniCar
        }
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
            let t = CGFloat(i) / CGFloat(steps), u = 1 - t
            return CGPoint(
                x: u * u * a.x + 2 * u * t * control.x + t * t * b.x,
                y: u * u * a.y + 2 * u * t * control.y + t * t * b.y
            )
        }
    }

    public struct Head: Sendable {
        public var point: CGPoint
        public var angle: CGFloat
        public var legIndex: Int
        /// Everything travelled so far, ending at `point`.
        public var travelled: [CGPoint]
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
        return Head(
            point: point,
            angle: atan2(b.y - a.y, b.x - a.x),
            legIndex: index,
            travelled: legs[..<index].flatMap { $0 } + leg[...i] + [point]
        )
    }
}
