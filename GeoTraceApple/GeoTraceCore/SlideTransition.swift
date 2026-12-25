import Foundation

public enum SlideTransition: String, CaseIterable, Identifiable, Codable, Sendable {
    case none = "None"
    case fade = "Fade"
    case swipe = "Swipe"
    case whipPan = "Whip Pan"
    case zoom = "Zoom"
    case flash = "Flash"
    case card = "Card"
    case spin = "Spin"
    case circle = "Circle"
    case dipToBlack = "Dip to Black"
    case mix = "Mix"

    public var id: String { rawValue }

    /// SF Symbol for the style chooser.
    public var symbol: String {
        switch self {
        case .none: return "rectangle"
        case .fade: return "circle.lefthalf.filled"
        case .swipe: return "arrow.left.square"
        case .whipPan: return "wind"
        case .zoom: return "plus.magnifyingglass"
        case .flash: return "bolt.fill"
        case .card: return "rectangle.stack"
        case .spin: return "arrow.triangle.2.circlepath"
        case .circle: return "circle.dashed"
        case .dipToBlack: return "moon.fill"
        case .mix: return "shuffle"
        }
    }

    /// `mix` varies by cut, in a fixed order so the export matches the preview.
    public func resolved(forCut index: Int) -> SlideTransition {
        guard self == .mix else { return self }
        let cycle: [SlideTransition] = [.whipPan, .zoom, .card, .swipe, .flash, .circle, .spin]
        return cycle[index % cycle.count]
    }
}
