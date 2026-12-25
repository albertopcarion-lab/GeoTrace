import Foundation
import CoreGraphics

/// Country outlines (Natural Earth, public domain) for the year-in-review card.
final class WorldMapArt: @unchecked Sendable {
    static let shared = WorldMapArt()

    /// Width divided by height.
    static var aspect: CGFloat { 360 / (top - bottom) }
    private static let top = y(82), bottom = y(-57)

    private let countries: [String: [[Double]]]
    private let lock = NSLock()
    private var paths: [String: CGPath] = [:]
    private var wholeLand: CGPath?

    private init() {
        countries = Bundle.main.url(forResource: "countries", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: [[Double]]].self, from: $0) } ?? [:]
    }

    /// Miller projection: familiar shapes without Mercator's giant north.
    private static func y(_ latitude: Double) -> CGFloat {
        let angle: Double = Double.pi / 4 + 0.4 * latitude * Double.pi / 180
        let miller: Double = 1.25 * log(tan(angle)) * 180 / Double.pi
        return CGFloat(miller)
    }

    /// Outline in a box one unit wide with y pointing up.
    private func outline(_ code: String) -> CGPath {
        let path = CGMutablePath()
        for ring in countries[code] ?? [] where ring.count >= 6 {
            var points: [CGPoint] = []
            var turns: Double = 0   // Whole turns, so shapes crossing the date line stay in one piece
            for index in stride(from: 0, to: ring.count - 1, by: 2) {
                if index > 0 {
                    let step: Double = ring[index] - ring[index - 2]
                    if step > 18_000 { turns -= 360 } else if step < -18_000 { turns += 360 }
                }
                let longitude: Double = ring[index] / 100 + turns
                let latitude: Double = max(-60, ring[index + 1] / 100)
                let x: Double = (longitude + 180) / 360
                let height: CGFloat = Self.y(latitude) - Self.bottom
                points.append(CGPoint(x: CGFloat(x), y: height / 360))
            }
            path.addLines(between: points)
            path.closeSubpath()
            // The part past one edge belongs at the other
            let xs = points.map(\.x)
            for shift in [CGFloat(-1), 1] where (shift < 0 ? (xs.max() ?? 0) > 1.0001 : (xs.min() ?? 0) < -0.0001) {
                path.addLines(between: points.map { CGPoint(x: $0.x + shift, y: $0.y) })
                path.closeSubpath()
            }
        }
        return path
    }

    private func path(_ code: String) -> CGPath {
        lock.lock()
        defer { lock.unlock() }
        if let path = paths[code] { return path }
        let path = outline(code)
        paths[code] = path
        return path
    }

    private var land: CGPath {
        lock.lock()
        defer { lock.unlock() }
        if let wholeLand { return wholeLand }
        let all = CGMutablePath()
        for code in countries.keys { all.addPath(outline(code)) }
        wholeLand = all
        return all
    }

    /// - Parameter visited: country code and how far its color has faded in, 0 to 1.
    func draw(visited: [(code: String, amount: CGFloat)], color: CGColor, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: rect.width, y: rect.width)
        ctx.clip(to: CGRect(x: 0, y: 0, width: 1, height: 1 / Self.aspect))
        // A thin line in the same color closes the hairline gaps between neighbors
        ctx.setLineWidth(0.0008)
        let gray = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.setAlpha(0.28)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(gray)
        ctx.setStrokeColor(gray)
        ctx.addPath(land)
        ctx.drawPath(using: .eoFillStroke)
        ctx.endTransparencyLayer()

        ctx.setFillColor(color)
        for (code, amount) in visited where amount > 0 {
            ctx.setAlpha(amount)
            let shape = path(code)
            ctx.addPath(shape)
            ctx.drawPath(using: .eoFill)
            // Macao or Singapore would be invisible at this size
            let box = shape.boundingBoxOfPath
            if !box.isNull, max(box.width, box.height) < 0.012 {
                let r = 0.006 * (1.6 - 0.6 * amount)
                ctx.fillEllipse(in: CGRect(x: box.midX - r, y: box.midY - r, width: r * 2, height: r * 2))
            }
        }
        ctx.restoreGState()
    }
}
