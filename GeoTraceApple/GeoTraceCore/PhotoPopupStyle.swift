import Foundation
import CoreGraphics

/// Shape and size of the photo shown at a stop. Sizes are for a canvas 540 points across its short side.
public struct PhotoPopupStyle: Hashable, Codable, Sendable {
    public enum Shape: String, CaseIterable, Identifiable, Codable, Sendable {
        case original = "Original"
        case square = "Square"
        case circle = "Circle"
        case portrait = "Portrait"
        case landscape = "Landscape"
        case tall = "Tall"
        case polaroid = "Polaroid"

        public var id: String { rawValue }

        public var symbol: String {
            switch self {
            case .original: return "photo"
            case .square: return "square"
            case .circle: return "circle"
            case .portrait: return "rectangle.portrait"
            case .landscape: return "rectangle"
            case .tall: return "iphone"
            case .polaroid: return "photo.artframe"
            }
        }
    }

    public var shape: Shape = .original
    public var size: Double = 1

    public init(shape: Shape = .original, size: Double = 1) {
        self.shape = shape
        self.size = size
    }

    public struct Layout: Equatable, Sendable {
        public var card: CGSize
        public var cardRadius: CGFloat
        /// Inside the card, top-left origin.
        public var photo: CGRect
        public var photoRadius: CGFloat
    }

    /// - Parameter imageAspect: width / height of the photo.
    public func layout(imageAspect: CGFloat) -> Layout {
        let aspect: CGFloat
        switch shape {
        case .original: aspect = min(1.78, max(0.56, imageAspect))
        case .square, .circle, .polaroid: aspect = 1
        case .portrait: aspect = 0.75
        case .landscape: aspect = 4.0 / 3
        case .tall: aspect = 9.0 / 16
        }
        let side = 200 * CGFloat(size)
        let photoW = side * aspect.squareRoot(), photoH = photoW / aspect
        let border: CGFloat = shape == .polaroid ? 11 : 7
        let foot: CGFloat = shape == .polaroid ? 40 * CGFloat(size) : border
        let card = CGSize(width: photoW + border * 2, height: photoH + border + foot)
        let isCircle = shape == .circle
        return Layout(
            card: card,
            cardRadius: isCircle ? card.width / 2 : (shape == .polaroid ? 4 : 14),
            photo: CGRect(x: border, y: border, width: photoW, height: photoH),
            photoRadius: isCircle ? photoW / 2 : (shape == .polaroid ? 2 : 9)
        )
    }
}
