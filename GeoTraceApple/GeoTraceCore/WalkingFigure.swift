import Foundation
import CoreGraphics

/// Pose of the little person who walks short legs, shared by the preview and the exporter.
/// The figure faces right in a box from -1 to 1 with y pointing up.
public struct WalkingFigure: Sendable {
    public let head: CGRect
    public let lineWidth: CGFloat = 0.21
    /// Arms, legs and body, each a line through its joints.
    public let limbs: [[CGPoint]]

    /// - Parameter stride: full cycles walked (two steps each). Whole numbers have both feet on the ground.
    public init(stride: Double) {
        let phase = stride * 2 * .pi
        let thigh = 0.42, shin = 0.42
        let ground = -0.86

        func joint(_ from: (Double, Double), _ length: Double, _ angle: Double) -> (Double, Double) {
            (from.0 + length * sin(angle), from.1 - length * cos(angle))   // 0 hangs straight down
        }
        /// Knee and foot relative to the hip. The knee bends while the foot is off the ground, swinging forward.
        func leg(_ phase: Double) -> [(Double, Double)] {
            let swing = 0.55 * cos(phase) + 0.08
            let knee = joint((0, 0), thigh, swing)
            return [knee, joint(knee, shin, swing - 0.12 - 0.95 * max(0, -sin(phase)))]
        }
        let near = leg(phase), far = leg(phase + .pi)

        // The lower foot stays on the ground, which makes the body bob
        let hip = (-0.04, ground - min(near[1].1, far[1].1))
        let shoulder = (hip.0 + 0.09, hip.1 + 0.46)
        func arm(_ phase: Double) -> [(Double, Double)] {
            let swing = -0.75 * cos(phase)
            let elbow = joint(shoulder, 0.26, swing)
            return [shoulder, elbow, joint(elbow, 0.24, swing + 0.4)]
        }
        func onHip(_ leg: [(Double, Double)]) -> [(Double, Double)] {
            [hip] + leg.map { (hip.0 + $0.0, hip.1 + $0.1) }
        }

        limbs = [arm(phase + .pi), onHip(far), [hip, shoulder], onHip(near), arm(phase)]
            .map { $0.map { CGPoint(x: $0.0, y: $0.1) } }
        let radius = 0.17
        head = CGRect(x: shoulder.0 + 0.05 - radius, y: shoulder.1 + 0.29 - radius, width: radius * 2, height: radius * 2)
    }

    /// Cycles for a leg lasting `seconds`; whole, so the pose carries over into the next leg.
    static func cycles(in seconds: Double) -> Double {
        max(1, (seconds * 1.5).rounded())
    }
}
