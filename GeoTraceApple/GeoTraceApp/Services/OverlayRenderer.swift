import CoreGraphics
import CoreText
import UIKit

/// Title card, ending card and captions, for both the live preview and the exported file. Origin is bottom-left.
extension FrameRenderer {
    static func drawOverlays(_ overlays: VideoOverlays, at time: Double, in ctx: CGContext, size: CGSize) {
        let script = overlays.script
        let card = script.card(at: time)
        if let (caption, alpha) = overlays.captions?.state(at: script.mainTime(time)) {
            drawCaption(caption, alpha: CGFloat(alpha * (1 - (card?.alpha ?? 0))), position: overlays.captionPosition, in: ctx, size: size)
        }
        guard let card else { return }
        ctx.saveGState()
        ctx.setAlpha(CGFloat(card.alpha))
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(CGColor(red: 0.03, green: 0.05, blue: 0.1, alpha: card.card == .ending && overlays.stats.countryCodes != nil ? 0.94 : 0.55))
        ctx.fill(CGRect(origin: .zero, size: size))
        switch card.card {
        case .title: drawTitle(overlays, seconds: card.seconds, in: ctx, size: size)
        case .ending: drawEnding(overlays, seconds: card.seconds, in: ctx, size: size)
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    // MARK: Cards

    private static let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)

    private static func ease(_ t: Double) -> CGFloat {
        let x = min(1, max(0, t))
        return CGFloat(1 - pow(1 - x, 3))
    }

    private static func drawTitle(_ overlays: VideoOverlays, seconds: Double, in ctx: CGContext, size: CGSize) {
        let unit = min(size.width, size.height) / 540
        let width = size.width - 80 * unit
        let title = TextBlock(overlays.title, size: 64 * unit, weight: .heavy, width: width, maxLines: 3)
        let subtitle = TextBlock(overlays.subtitle, size: 24 * unit, weight: .medium, width: width, maxLines: 2)
        let gap = 22 * unit
        let total = title.height + gap * 2 + 5 * unit + subtitle.height
        var top = size.height / 2 + total / 2
        // Readable from the first frame; only the line grows and the block settles
        ctx.saveGState()
        ctx.translateBy(x: size.width / 2, y: size.height / 2)
        let zoom = 1 + 0.05 * (1 - ease(seconds / 1.2))
        ctx.scaleBy(x: zoom, y: zoom)
        ctx.translateBy(x: -size.width / 2, y: -size.height / 2)
        title.draw(centerX: size.width / 2, top: top, color: white, in: ctx)
        top -= title.height + gap
        let line = 120 * unit * (0.35 + 0.65 * ease(seconds / 1.2))
        ctx.setFillColor(overlays.color.cgColor)
        ctx.fill(CGRect(x: size.width / 2 - line / 2, y: top - 5 * unit, width: line, height: 5 * unit))
        top -= gap + 5 * unit
        subtitle.draw(centerX: size.width / 2, top: top, color: white, in: ctx)
        ctx.restoreGState()
    }

    private static func drawEnding(_ overlays: VideoOverlays, seconds: Double, in ctx: CGContext, size: CGSize) {
        let unit = min(size.width, size.height) / 540
        let isWide = size.width > size.height * 1.2
        let items = overlays.stats.items
        let columns = min(items.count, isWide ? 6 : 3)
        guard columns > 0 else { return }
        let rows = (items.count + columns - 1) / columns
        let margin = 32 * unit

        let title = TextBlock(overlays.title, size: 40 * unit, weight: .heavy, width: size.width - margin * 2, maxLines: 2)
        let rowHeight = 108 * unit, gap = 30 * unit
        var map: CGRect?
        var total = title.height + gap + CGFloat(rows) * rowHeight
        if overlays.stats.countryCodes != nil {
            // As wide as the frame allows while everything still fits
            let room = size.height - total - gap - margin * 2
            let width = min(size.width - margin, room * WorldMapArt.aspect)
            map = CGRect(x: (size.width - width) / 2, y: 0, width: width, height: width / WorldMapArt.aspect)
            total += width / WorldMapArt.aspect + gap
        }

        var top = size.height / 2 + total / 2
        title.draw(centerX: size.width / 2, top: top, color: white, in: ctx)
        top -= title.height + gap
        if var map, let codes = overlays.stats.countryCodes {
            map.origin.y = top - map.height
            // Countries light up in the order visited
            let step = min(0.25, 1.6 / Double(max(1, codes.count)))
            WorldMapArt.shared.draw(
                visited: codes.enumerated().map { ($0.element, ease((seconds - 0.4 - Double($0.offset) * step) / 0.4)) },
                color: overlays.color.cgColor, in: map, ctx: ctx
            )
            top -= map.height + gap
        }
        for (index, item) in items.enumerated() {
            let row = index / columns
            let inRow = min(columns, items.count - row * columns)   // The last row may be shorter; keep it centered
            let cell = (size.width - margin * 2) / CGFloat(columns)
            let x = size.width / 2 + (CGFloat(index - row * columns) - CGFloat(inRow - 1) / 2) * cell
            let shown = ease((seconds - 0.25 - Double(index) * 0.12) / 0.4)
            guard shown > 0 else { continue }
            let y = top - CGFloat(row) * rowHeight - 14 * unit * (1 - shown)
            let value = TextBlock(item.value, size: 44 * unit, weight: .bold, width: cell - 8 * unit, maxLines: 1)
            let label = TextBlock(item.label, size: 19 * unit, weight: .medium, width: cell - 8 * unit, maxLines: 2)
            ctx.saveGState()
            ctx.setAlpha(shown)
            value.draw(centerX: x, top: y, color: white, in: ctx)
            label.draw(centerX: x, top: y - value.height - 2 * unit, color: white.copy(alpha: 0.75) ?? white, in: ctx)
            ctx.restoreGState()
        }
    }

    // MARK: Captions

    private static func drawCaption(
        _ caption: CaptionTrack.Caption, alpha: CGFloat, position: VideoExtras.CaptionPosition, in ctx: CGContext, size: CGSize
    ) {
        guard alpha > 0.01 else { return }
        let unit = min(size.width, size.height) / 540
        let width = size.width - 100 * unit
        let title = caption.title.isEmpty ? nil : TextBlock(caption.title, size: 26 * unit, weight: .bold, width: width, maxLines: 1)
        let date = caption.subtitle.isEmpty ? nil : TextBlock(caption.subtitle, size: 18 * unit, weight: .medium, width: width, maxLines: 1)
        let blocks = [title, date].compactMap { $0 }
        let gap = 1 * unit, padX = 18 * unit, padY = 9 * unit
        let height = blocks.map(\.height).reduce(0, +) + CGFloat(max(0, blocks.count - 1)) * gap + padY * 2
        let boxWidth = (blocks.map(\.width).max() ?? 0) + padX * 2
        // Tall videos keep clear of the buttons that Reels and Stories lay over them
        let inset = size.height > size.width * 1.5 ? size.height * 0.085 : size.height * 0.045
        let bottom = position == .top ? size.height - inset - height : inset
        let box = CGRect(x: (size.width - boxWidth) / 2, y: bottom, width: boxWidth, height: height)

        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        let radius = min(16 * unit, height / 2, boxWidth / 2)
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.5))
        ctx.fillPath()
        var top = box.maxY - padY
        for block in blocks {
            block.draw(centerX: box.midX, top: top, color: white, in: ctx)
            top -= block.height + gap
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}

/// Centered text that shrinks until it fits. Falls back to the right font for Chinese, Japanese and so on.
struct TextBlock {
    private let lines: [CTLine]
    private let lineHeight: CGFloat
    private let ascent: CGFloat
    let width: CGFloat
    var height: CGFloat { CGFloat(lines.count) * lineHeight }

    init(_ text: String, size: CGFloat, weight: UIFont.Weight, width limit: CGFloat, maxLines: Int) {
        var fontSize = size
        var font = Self.font(fontSize, weight), lines = Self.wrap(text, font, limit)
        while fontSize > size * 0.4, lines.count > maxLines || lines.contains(where: { Self.width($0) > limit }) {
            fontSize *= 0.92
            font = Self.font(fontSize, weight)
            lines = Self.wrap(text, font, limit)
        }
        if lines.count > maxLines {   // Still too long: cut it with an ellipsis
            let whole = Self.line(text, font), dots = Self.line("…", font)
            let short = CTLineCreateTruncatedLine(whole, Double(limit), .end, dots) ?? whole
            lines = maxLines == 1 ? [short] : Array(lines.prefix(maxLines))
        }
        self.lines = lines
        ascent = font.ascender
        lineHeight = (font.ascender - font.descender) * 1.02
        width = lines.map(Self.width).max() ?? 0
    }

    func draw(centerX: CGFloat, top: CGFloat, color: CGColor, in ctx: CGContext) {
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.setFillColor(color)
        for (index, line) in lines.enumerated() {
            ctx.textPosition = CGPoint(x: centerX - Self.width(line) / 2, y: top - ascent - CGFloat(index) * lineHeight)
            CTLineDraw(line, ctx)
        }
        ctx.restoreGState()
    }

    private static func font(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
    }

    private static func attributed(_ text: String, _ font: UIFont) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ])
    }

    private static func line(_ text: String, _ font: UIFont) -> CTLine {
        CTLineCreateWithAttributedString(attributed(text, font))
    }

    private static func width(_ line: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) }

    private static func wrap(_ text: String, _ font: UIFont, _ limit: CGFloat) -> [CTLine] {
        let typesetter = CTTypesetterCreateWithAttributedString(attributed(text, font))
        let length = (text as NSString).length
        var lines: [CTLine] = [], start = 0
        while start < length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(limit)))
            lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count)))
            start += count
        }
        return lines
    }
}
