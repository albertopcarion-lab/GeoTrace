import SwiftUI
import CoreGraphics

/// Shared vector shape generator used by BOTH SwiftUI live preview and AVFoundation video export
/// so Circle, Rounded Square, Star, and Sakura PiP masks & outlines match pixel-for-pixel.
public struct PiPMaskShape: Shape {
    public let shape: PiPShape
    public let cornerRadiusRatio: Double

    public init(shape: PiPShape, cornerRadiusRatio: Double = 0.18) {
        self.shape = shape
        self.cornerRadiusRatio = cornerRadiusRatio
    }

    public func path(in rect: CGRect) -> Path {
        Path(Self.cgPath(for: shape, in: rect, cornerRadiusRatio: cornerRadiusRatio))
    }

    public static func cgPath(for shape: PiPShape, in rect: CGRect, cornerRadiusRatio: Double) -> CGPath {
        switch shape {
        case .circle:
            let side = min(rect.width, rect.height)
            let square = CGRect(
                x: rect.midX - side / 2,
                y: rect.midY - side / 2,
                width: side,
                height: side
            )
            return CGPath(ellipseIn: square, transform: nil)

        case .roundedSquare:
            let radius = min(rect.width, rect.height) * CGFloat(max(0, min(0.5, cornerRadiusRatio)))
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        case .star:
            return starPath(in: rect, points: 5, innerRatio: 0.44)

        case .sakura:
            return sakuraPath(in: rect)
        }
    }

    private static func starPath(in rect: CGRect, points: Int, innerRatio: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outerR = min(rect.width, rect.height) / 2.0
        let innerR = outerR * innerRatio
        let totalVertices = points * 2

        for i in 0..<totalVertices {
            let angle = (CGFloat(i) * .pi / CGFloat(points)) - (.pi / 2.0)
            let r = (i % 2 == 0) ? outerR : innerR
            let pt = CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        return path
    }

    /// 5-petal Japanese Sakura (cherry blossom) outline with characteristic notched petal tips.
    private static func sakuraPath(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) / 2.0
        let petals = 5
        let sector = (2.0 * CGFloat.pi) / CGFloat(petals)

        for i in 0..<petals {
            let baseAngle = CGFloat(i) * sector - (.pi / 2.0)
            let valleyStart = baseAngle - sector * 0.5
            let valleyEnd = baseAngle + sector * 0.5
            let notchAngle = baseAngle

            let innerR = r * 0.28
            let lobeR = r * 0.98
            let notchR = r * 0.78

            let pStart = CGPoint(x: cx + cos(valleyStart) * innerR, y: cy + sin(valleyStart) * innerR)
            let pLeftTip = CGPoint(x: cx + cos(baseAngle - sector * 0.16) * lobeR, y: cy + sin(baseAngle - sector * 0.16) * lobeR)
            let pNotch = CGPoint(x: cx + cos(notchAngle) * notchR, y: cy + sin(notchAngle) * notchR)
            let pRightTip = CGPoint(x: cx + cos(baseAngle + sector * 0.16) * lobeR, y: cy + sin(baseAngle + sector * 0.16) * lobeR)
            let pEnd = CGPoint(x: cx + cos(valleyEnd) * innerR, y: cy + sin(valleyEnd) * innerR)

            let c1 = CGPoint(x: cx + cos(baseAngle - sector * 0.44) * (r * 0.82), y: cy + sin(baseAngle - sector * 0.44) * (r * 0.82))
            let c2 = CGPoint(x: cx + cos(baseAngle + sector * 0.44) * (r * 0.82), y: cy + sin(baseAngle + sector * 0.44) * (r * 0.82))

            if i == 0 { path.move(to: pStart) }
            path.addQuadCurve(to: pLeftTip, control: c1)
            path.addLine(to: pNotch)
            path.addLine(to: pRightTip)
            path.addQuadCurve(to: pEnd, control: c2)
        }
        path.closeSubpath()
        return path
    }
}

public extension RGBAColor {
    var swiftUIColor: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    var cgColor: CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    init(swiftUIColor: Color) {
        #if canImport(UIKit)
        let ui = UIColor(swiftUIColor)
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        self.init(red: Double(r), green: Double(g), blue: Double(b), alpha: Double(a))
        #elseif canImport(AppKit)
        let ns = NSColor(swiftUIColor).usingColorSpace(.sRGB) ?? .white
        self.init(
            red: Double(ns.redComponent),
            green: Double(ns.greenComponent),
            blue: Double(ns.blueComponent),
            alpha: Double(ns.alphaComponent)
        )
        #endif
    }
}
