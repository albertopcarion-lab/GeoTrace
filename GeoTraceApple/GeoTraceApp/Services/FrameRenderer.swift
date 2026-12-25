import CoreGraphics
import CoreText
import Foundation

/// One moment of a map: background and route projected into canvas space (bottom-left origin).
struct MapScene {
    struct Layer {
        let image: CGImage
        let rect: CGRect
        let alpha: CGFloat
    }

    let layers: [Layer]
    let rect: CGRect
    let points: [CGPoint]
    /// Points that get a pin.
    let pins: [Int]
    let legs: [[CGPoint]]
    let legStyles: [RouteAnimationStyle]
    let theme: MapVisualTheme
    let color: RGBAColor
    let scale: CGFloat
}

/// Draws every frame, for both the live preview and the exported file. Origin is bottom-left.
enum FrameRenderer {
    // MARK: Slides

    /// Draws the slide (or the two slides of a transition) for one moment.
    /// - Parameters:
    ///   - image: current picture for a slide index; nil while it is still loading.
    ///   - zooms: whether a slide gets the slow Ken Burns zoom (photos do, clips already move).
    static func drawSlides(
        _ state: SlideshowTimeline.State, style: SlideTransition, size: CGSize, in ctx: CGContext,
        image: (Int) -> CGImage?, zooms: (Int) -> Bool
    ) {
        let frame = CGRect(origin: .zero, size: size)
        let black = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        ctx.setFillColor(black)
        ctx.fill(frame)

        /// `shift` is a fraction of the frame width; `turn` is in radians.
        func draw(_ slide: Int, alpha: CGFloat = 1, shift: CGFloat = 0, scale: CGFloat = 1, turn: CGFloat = 0) {
            guard let picture = image(slide), alpha > 0 else { return }
            let progress = slide == state.slide ? state.slideProgress : (slide < state.slide ? 1 : 0)
            let kenBurns = zooms(slide) ? 1 + 0.08 * CGFloat(progress) : 1
            ctx.saveGState()
            ctx.setAlpha(alpha)
            ctx.translateBy(x: frame.midX + shift * size.width, y: frame.midY)
            ctx.rotate(by: turn)
            let local = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
            ctx.scaleBy(x: scale, y: scale)
            ctx.clip(to: local)
            drawFilling(picture, in: local, zoom: kenBurns, ctx: ctx)
            ctx.restoreGState()
        }

        guard let t = state.transition else {
            draw(state.slide)
            return
        }
        let p = CGFloat(t.progress)
        let eased = p * p * (3 - 2 * p)

        /// Averages several moments around `p` for motion blur.
        func blurred(spread: CGFloat, _ body: (_ moment: CGFloat, _ alpha: CGFloat) -> Void) {
            let samples = 12
            for i in 0..<samples {
                let offset = (CGFloat(i) / CGFloat(samples - 1) - 0.5) * spread
                body(max(0, min(1, p + offset)), 1 / CGFloat(i + 1))
            }
        }
        func sharp(_ x: CGFloat) -> CGFloat { x < 0.5 ? 8 * x * x * x * x : 1 - 8 * pow(1 - x, 4) }

        switch style.resolved(forCut: t.from) {
        case .none, .mix:
            draw(state.slide)

        case .fade:
            draw(t.from)
            draw(t.to, alpha: eased)

        case .swipe:
            draw(t.from, shift: -eased)
            draw(t.to, shift: 1 - eased)

        case .whipPan:
            blurred(spread: 0.12) { moment, alpha in
                let x = sharp(moment)
                draw(t.from, alpha: alpha, shift: -x)
                draw(t.to, alpha: alpha, shift: 1 - x)
            }

        case .zoom:
            draw(t.to, scale: 1.35 - 0.35 * eased)
            draw(t.from, alpha: 1 - eased, scale: 1 + eased)

        case .flash, .dipToBlack:
            draw(p < 0.5 ? t.from : t.to)
            let isFlash = style.resolved(forCut: t.from) == .flash
            ctx.saveGState()
            ctx.setAlpha(1 - abs(2 * p - 1))
            ctx.setFillColor(isFlash ? CGColor(red: 1, green: 1, blue: 1, alpha: 1) : black)
            ctx.fill(frame)
            ctx.restoreGState()

        case .card:
            draw(t.from, scale: 1 - 0.1 * eased)
            ctx.saveGState()
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.45 * eased))
            ctx.fill(frame)
            ctx.restoreGState()
            guard let picture = image(t.to) else { return }
            let radius = min(size.width, size.height) * 0.07 * (1 - eased)
            let card = frame.offsetBy(dx: 0, dy: -(1 - eased) * size.height)
            ctx.saveGState()
            ctx.addPath(rounded(card, radius: radius))
            ctx.clip()
            drawFilling(picture, in: card, zoom: 1, ctx: ctx)
            ctx.restoreGState()

        case .spin:
            // Scaled up mid-turn so the corners stay covered
            blurred(spread: 0.1) { moment, alpha in
                let x = sharp(moment)
                let cover = 1 + 1.6 * sin(.pi * x)
                if p < 0.5 {
                    draw(t.from, alpha: alpha, scale: cover, turn: -x * .pi)
                } else {
                    draw(t.to, alpha: alpha, scale: cover, turn: (1 - x) * .pi)
                }
            }

        case .circle:
            draw(t.from)
            let radius = eased * hypot(size.width, size.height) / 2
            ctx.saveGState()
            ctx.addEllipse(in: CGRect(x: frame.midX - radius, y: frame.midY - radius, width: radius * 2, height: radius * 2))
            ctx.clip()
            draw(t.to)
            ctx.restoreGState()
        }
    }

    // MARK: Maps

    static func drawMapScene(_ scene: MapScene, in ctx: CGContext, routePosition: Double, stride: Double = 0) {
        ctx.setFillColor(scene.theme == .dark
            ? CGColor(red: 0.09, green: 0.12, blue: 0.18, alpha: 1)
            : CGColor(red: 0.90, green: 0.95, blue: 0.99, alpha: 1))
        ctx.fill(scene.rect)
        for layer in scene.layers {
            ctx.saveGState()
            ctx.setAlpha(layer.alpha)
            ctx.draw(layer.image, in: layer.rect)
            ctx.restoreGState()
        }
        drawRoute(scene, position: routePosition, stride: stride, in: ctx)
    }

    static func drawPopup(
        _ image: CGImage, style: PhotoPopupStyle, at point: CGPoint, alpha: CGFloat, in ctx: CGContext, size: CGSize
    ) {
        let scale = min(size.width, size.height) / 540
        let layout = style.layout(imageAspect: CGFloat(image.width) / CGFloat(max(1, image.height)))
        let cardW = layout.card.width * scale, cardH = layout.card.height * scale
        let margin = 24 * scale
        // Above the stop when it fits, otherwise below, so the marker stays visible.
        let above = point.y + 20 * scale
        let y = above + cardH <= size.height - margin ? above : point.y - 20 * scale - cardH
        let card = CGRect(
            x: max(margin, min(size.width - cardW - margin, point.x - cardW / 2)),
            y: max(margin, min(size.height - cardH - margin, y)),
            width: cardW, height: cardH
        )
        let photo = CGRect(
            x: card.minX + layout.photo.minX * scale,
            y: card.maxY - layout.photo.maxY * scale,
            width: layout.photo.width * scale, height: layout.photo.height * scale
        )

        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.setShadow(offset: CGSize(width: 0, height: -4 * scale), blur: 16 * scale, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.addPath(rounded(card, radius: layout.cardRadius * scale))
        ctx.fillPath()
        ctx.addPath(rounded(photo, radius: layout.photoRadius * scale))
        ctx.clip()
        drawFilling(image, in: photo, zoom: 1, ctx: ctx)
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    /// CGPath traps when the radius is even slightly more than half a side.
    private static func rounded(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let r = max(0, min(radius, rect.width / 2, rect.height / 2))
        return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    /// Aspect-fill; the caller clips.
    static func drawFilling(_ image: CGImage, in rect: CGRect, zoom: CGFloat, ctx: CGContext) {
        let w = CGFloat(max(1, image.width)), h = CGFloat(max(1, image.height))
        let scale = max(rect.width / w, rect.height / h) * zoom
        ctx.draw(image, in: CGRect(
            x: rect.midX - w * scale / 2, y: rect.midY - h * scale / 2, width: w * scale, height: h * scale
        ))
    }

    static func drawPiP(
        _ scene: MapScene, config: PiPMiniMapConfig, rect: CGRect, canvas: CGSize,
        routePosition: Double, stride: Double, in ctx: CGContext
    ) {
        // Shapes are defined with y pointing down (SwiftUI); flip so stars and petals point up here too.
        var flip = CGAffineTransform(translationX: 0, y: rect.midY * 2).scaledBy(x: 1, y: -1)
        let shape = PiPMaskShape.cgPath(for: config.shape, in: rect, cornerRadiusRatio: config.cornerRadiusRatio)
        let mask = shape.copy(using: &flip) ?? shape

        ctx.saveGState()
        ctx.setAlpha(CGFloat(config.opacity))
        // One layer, so overlapping route strokes and the outline fade together as in the preview.
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.saveGState()
        ctx.addPath(mask)
        ctx.clip()
        drawMapScene(scene, in: ctx, routePosition: routePosition, stride: stride)
        ctx.restoreGState()
        if config.outlineEnabled && config.outlineThickness > 0 {
            ctx.addPath(mask)
            ctx.setStrokeColor(config.outlineColor.cgColor)
            ctx.setLineWidth(config.outlineWidth(in: canvas))
            ctx.strokePath()
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    /// Apple's map credit, in one fixed place.
    static func drawCredit(onDark: Bool, in ctx: CGContext, size: CGSize) {
        let unit = min(size.width, size.height) / 540
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 11 * unit, nil)
        let color = onDark ? CGColor(red: 1, green: 1, blue: 1, alpha: 0.75) : CGColor(red: 0, green: 0, blue: 0, alpha: 0.5)
        var attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]
        if let font { attributes[NSAttributedString.Key(kCTFontAttributeName as String)] = font }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{F8FF} Maps", attributes: attributes))
        ctx.saveGState()
        if onDark {
            ctx.setShadow(offset: .zero, blur: 3 * unit, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.6))
        }
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: 10 * unit, y: 9 * unit)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// Strokes the legs that can be seen; a zoomed-in map has most of its route off screen.
    static func stroke(_ legs: [[CGPoint]], visibleIn area: CGRect, in ctx: CGContext) {
        ctx.beginPath()
        var end: CGPoint?
        for leg in legs {
            guard let first = leg.first else { continue }
            var low = first, high = first
            for p in leg {
                low = CGPoint(x: min(low.x, p.x), y: min(low.y, p.y))
                high = CGPoint(x: max(high.x, p.x), y: max(high.y, p.y))
            }
            guard low.x <= area.maxX, high.x >= area.minX, low.y <= area.maxY, high.y >= area.minY else {
                end = nil
                continue
            }
            // Joined to the previous leg where possible, so corners are rounded
            if end != first { ctx.move(to: first) }
            for p in leg.dropFirst() { ctx.addLine(to: p) }
            end = leg.last
        }
        ctx.strokePath()
    }

    static func drawRoute(_ scene: MapScene, position: Double, stride: Double, in ctx: CGContext) {
        let scale = scene.scale
        let color = scene.color.cgColor
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let area = scene.rect.insetBy(dx: -20 * scale, dy: -20 * scale)
        let head = RouteGeometry.head(along: scene.legs, position: position)

        // Dimmed route ahead
        ctx.saveGState()
        ctx.setAlpha(0.35)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(4 * scale)
        ctx.setLineDash(phase: 0, lengths: [8 * scale, 6 * scale])
        stroke(scene.legs, visibleIn: area, in: ctx)
        ctx.restoreGState()

        // Travelled route, with a white casing so it reads on satellite maps
        if let head {
            let travelled = Array(scene.legs[..<head.legIndex]) + [head.currentLeg]
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            if scene.legStyles[head.legIndex] == .dashedLine {
                ctx.setLineDash(phase: 0, lengths: [12 * scale, 11 * scale])
            } else {
                ctx.setStrokeColor(white.copy(alpha: 0.85) ?? white)
                ctx.setLineWidth(8.5 * scale)
                stroke(travelled, visibleIn: area, in: ctx)
            }
            ctx.setStrokeColor(color)
            ctx.setLineWidth(5.5 * scale)
            stroke(travelled, visibleIn: area, in: ctx)
            ctx.restoreGState()
        }

        // Stop pins
        for i in scene.pins {
            let p = scene.points[i]
            guard area.contains(p) else { continue }
            let reached = Double(i) <= position + 0.02
            let r = (reached ? 7.0 : 5.0) * scale
            let pin = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(reached ? color : CGColor(red: 0.6, green: 0.65, blue: 0.72, alpha: 1))
            ctx.fillEllipse(in: pin)
            ctx.setStrokeColor(white)
            ctx.setLineWidth(2 * scale)
            ctx.strokeEllipse(in: pin)
        }

        guard let head else { return }

        // Moving head (arrow / person / car / plane / train)
        let resolved = scene.legStyles[head.legIndex]
        if resolved == .walk {
            drawWalker(stride: stride, facesLeft: head.facesLeft, at: head.point, scale: scale, color: color, in: ctx)
            return
        }
        ctx.saveGState()
        ctx.translateBy(x: head.point.x, y: head.point.y)
        ctx.rotate(by: head.angle)
        ctx.setFillColor(color)
        ctx.setStrokeColor(white)
        ctx.setLineWidth(2 * scale)

        switch resolved {
        case .miniCar, .train:
            let w: CGFloat = (resolved == .train ? 28 : 22) * scale
            let h: CGFloat = 13 * scale
            let carPath = CGPath(roundedRect: CGRect(x: -w / 2, y: -h / 2, width: w, height: h), cornerWidth: 4 * scale, cornerHeight: 4 * scale, transform: nil)
            ctx.addPath(carPath)
            ctx.drawPath(using: .fillStroke)
            // Windows
            ctx.setFillColor(white.copy(alpha: 0.9) ?? white)
            let windows: [CGFloat] = resolved == .train ? [-9, -2, 5] : [-6, 2]
            for x in windows {
                ctx.fill(CGRect(x: x * scale, y: -4 * scale, width: 4 * scale, height: 8 * scale))
            }
        case .planeArc:
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 15 * scale, y: 0))
            ctx.addLine(to: CGPoint(x: -3 * scale, y: -14 * scale))
            ctx.addLine(to: CGPoint(x: -5 * scale, y: -3 * scale))
            ctx.addLine(to: CGPoint(x: -14 * scale, y: -6 * scale))
            ctx.addLine(to: CGPoint(x: -11 * scale, y: 0))
            ctx.addLine(to: CGPoint(x: -14 * scale, y: 6 * scale))
            ctx.addLine(to: CGPoint(x: -5 * scale, y: 3 * scale))
            ctx.addLine(to: CGPoint(x: -3 * scale, y: 14 * scale))
            ctx.closePath()
            ctx.drawPath(using: .fillStroke)
        default:
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 14 * scale, y: 0))
            ctx.addLine(to: CGPoint(x: -9 * scale, y: -9 * scale))
            ctx.addLine(to: CGPoint(x: -4 * scale, y: 0))
            ctx.addLine(to: CGPoint(x: -9 * scale, y: 9 * scale))
            ctx.closePath()
            ctx.drawPath(using: .fillStroke)
        }
        ctx.restoreGState()
    }

    /// Radius of the walker's badge at scale 1, border included.
    static let walkerRadius: CGFloat = 17

    /// A person walking inside a round badge. Stays upright whichever way the route goes.
    static func drawWalker(
        stride: Double, facesLeft: Bool, at point: CGPoint, scale: CGFloat, color: CGColor, in ctx: CGContext
    ) {
        let figure = WalkingFigure(stride: stride)
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let border = 2 * scale
        let radius = walkerRadius * scale - border / 2
        ctx.saveGState()
        ctx.translateBy(x: point.x, y: point.y)
        let badge = CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
        ctx.setFillColor(color)
        ctx.fillEllipse(in: badge)
        ctx.setStrokeColor(white)
        ctx.setLineWidth(border)
        ctx.strokeEllipse(in: badge)

        let size = 11.5 * scale
        ctx.scaleBy(x: facesLeft ? -size : size, y: size)
        ctx.setFillColor(white)
        ctx.fillEllipse(in: figure.head)
        ctx.setLineWidth(figure.lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for limb in figure.limbs { ctx.addLines(between: limb) }
        ctx.strokePath()
        ctx.restoreGState()
    }
}
