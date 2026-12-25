import Foundation
import AVFoundation
import CoreGraphics
import MapKit
import Photos
#if canImport(UIKit)
import UIKit
#endif

/// What a popup or slide shows.
public enum ShowcaseMedia {
    case image(CGImage)
    case video(AVAsset)
}

/// MP4 & PNG exporter for both:
/// - Mode 1: map journey with animated route, vehicle, and photo/clip popups at stops
/// - Mode 2: photo/clip slideshow with an animated, shape-masked PiP mini-map
public actor TripVideoExporter {
    public enum ExportError: LocalizedError {
        case emptySelection
        case writerFailed(String)
        case pixelBufferCreationFailed
        case imageEncodingFailed

        public var errorDescription: String? {
            switch self {
            case .emptySelection: return "Select a trip with at least one stop or photo first."
            case .writerFailed(let reason): return "Could not write the MP4 (\(reason)). Keep GeoTrace open while exporting."
            case .pixelBufferCreationFailed: return "Could not allocate video frame buffer."
            case .imageEncodingFailed: return "Could not encode the poster image."
            }
        }
    }

    public struct Slide {
        public let point: PhotoPoint
        public let media: ShowcaseMedia
        public init(point: PhotoPoint, media: ShowcaseMedia) {
            self.point = point
            self.media = media
        }
    }

    private static let fps: Int32 = 30

    public init() {}

    // MARK: - Map Snapshot Helper

    private struct MapSnapshot {
        let image: CGImage
        let points: [CGPoint]   // Top-left origin, in snapshot points
    }

    @MainActor
    private func captureMapSnapshot(
        coordinates: [CLLocationCoordinate2D],
        size: CGSize,
        theme: MapVisualTheme
    ) async -> MapSnapshot? {
        guard let region = MapRegionFitter.region(for: coordinates) else { return nil }

        let options = MKMapSnapshotter.Options()
        options.region = region
        options.size = size
        options.scale = 1.0
        switch theme {
        case .satellite:
            options.preferredConfiguration = MKHybridMapConfiguration()
        case .standard, .dark:
            options.preferredConfiguration = MKStandardMapConfiguration()
        case .minimal:
            let config = MKStandardMapConfiguration(emphasisStyle: .muted)
            config.pointOfInterestFilter = .excludingAll
            options.preferredConfiguration = config
        }
        #if canImport(UIKit)
        options.traitCollection = UITraitCollection { traits in
            traits.userInterfaceStyle = theme == .dark ? .dark : .light
            traits.displayScale = 1
        }
        #endif

        guard let snapshot = try? await MKMapSnapshotter(options: options).start() else { return nil }
        #if canImport(UIKit)
        guard let image = snapshot.image.cgImage else { return nil }
        return MapSnapshot(image: image, points: project(coordinates, on: snapshot, center: region.center))
        #else
        return nil
        #endif
    }

    /// Longitude is linear on the map, so measure from the center: `point(for:)` alone
    /// puts stops beyond the 180th meridian on the wrong side.
    @MainActor
    private func project(
        _ coordinates: [CLLocationCoordinate2D], on snapshot: MKMapSnapshotter.Snapshot, center: CLLocationCoordinate2D
    ) -> [CGPoint] {
        let origin = snapshot.point(for: center)
        let step = center.longitude > 0 ? -1.0 : 1.0
        let neighbor = snapshot.point(for: CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude + step))
        let perDegree = Double(neighbor.x - origin.x) / step
        return offsets(of: coordinates, from: center.longitude).enumerated().map { index, offset in
            let level = CLLocationCoordinate2D(latitude: coordinates[index].latitude, longitude: center.longitude)
            return CGPoint(x: origin.x + CGFloat(offset * perDegree), y: snapshot.point(for: level).y)
        }
    }

    /// Degrees east of `center` for each stop, along the route's short way round.
    private nonisolated func offsets(of coordinates: [CLLocationCoordinate2D], from center: Double) -> [Double] {
        let lons = RouteGeometry.unwrappedLongitudes(coordinates.map(\.longitude))
        let middle = ((lons.min() ?? 0) + (lons.max() ?? 0)) / 2
        let turns = ((middle - center) / 360).rounded() * 360
        return lons.map { $0 - turns - center }
    }

    // MARK: - MP4 Writing

    private func writeVideo(
        size: CGSize,
        duration: Double,
        bitRate: Int,
        outputURL: URL,
        onProgress: @MainActor @Sendable (Double) -> Void,
        render: (CGContext, Double) -> Void
    ) async throws {
        try? FileManager.default.removeItem(at: outputURL)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitRate]
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height)
            ]
        )
        func failure() -> ExportError { .writerFailed(writer.error?.localizedDescription ?? "unknown error") }

        guard writer.canAdd(input) else { throw failure() }
        writer.add(input)
        guard writer.startWriting() else { throw failure() }
        writer.startSession(atSourceTime: .zero)

        do {
            let totalFrames = max(1, Int((duration * Double(Self.fps)).rounded()))
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

            for frame in 0..<totalFrames {
                while !input.isReadyForMoreMediaData {
                    // Backgrounding the app kills the encoder; without this check the loop would never end.
                    guard writer.status == .writing else { throw failure() }
                    try await Task.sleep(nanoseconds: 5_000_000)
                }
                try Task.checkCancellation()

                try autoreleasepool {
                    var buffer: CVPixelBuffer?
                    if let pool = adaptor.pixelBufferPool {
                        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                    }
                    guard let buffer else { throw ExportError.pixelBufferCreationFailed }

                    CVPixelBufferLockBaseAddress(buffer, [])
                    let context = CGContext(
                        data: CVPixelBufferGetBaseAddress(buffer),
                        width: Int(size.width),
                        height: Int(size.height),
                        bitsPerComponent: 8,
                        bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                        space: colorSpace,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                    )
                    if let context { render(context, Double(frame) / Double(Self.fps)) }
                    CVPixelBufferUnlockBaseAddress(buffer, [])
                    guard context != nil else { throw ExportError.pixelBufferCreationFailed }

                    let time = CMTime(value: CMTimeValue(frame), timescale: Self.fps)
                    guard adaptor.append(buffer, withPresentationTime: time) else { throw failure() }
                }

                if frame % 8 == 0 || frame == totalFrames - 1 {
                    await onProgress(Double(frame + 1) / Double(totalFrames))
                }
            }
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }

        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw failure() }
    }

    // MARK: - Mode 1: Map Journey Video (MP4) & Poster (PNG)

    /// - Parameter showcases: stop index -> photo or clip, plus how many seconds it stays up.
    public func exportMapVideo(
        trip: Trip,
        routeStyle: RouteAnimationStyle,
        mapProvider: MapProvider,
        mapTheme: MapVisualTheme,
        routeColor: RGBAColor,
        aspectRatio: VideoAspectRatio,
        showcases: [Int: (media: ShowcaseMedia, seconds: Double)],
        outputURL: URL,
        onProgress: @MainActor @Sendable (Double) -> Void
    ) async throws {
        guard !trip.stops.isEmpty else { throw ExportError.emptySelection }

        var stills: [Int: CGImage] = [:]
        var clips: [Int: ClipFrameReader] = [:]
        var dwell: [Int: Double] = [:]
        for (stop, item) in showcases {
            switch item.media {
            case .image(let image):
                stills[stop] = image
            case .video(let asset):
                guard let clip = await ClipFrameReader(asset: asset, seconds: item.seconds, fps: Self.fps) else { continue }
                clips[stop] = clip
            }
            dwell[stop] = item.seconds
        }
        defer { clips.values.forEach { $0.finish() } }

        let size = aspectRatio.pixelSize
        let timeline = JourneyTimeline(stopCount: trip.stops.count, dwellSeconds: dwell)
        let scene = await makeMapScene(
            trip: trip, provider: mapProvider, theme: mapTheme, routeStyle: routeStyle, color: routeColor, size: size
        )

        try await writeVideo(
            size: size, duration: timeline.duration, bitRate: 10_000_000, outputURL: outputURL, onProgress: onProgress
        ) { ctx, time in
            let state = timeline.state(at: time)
            drawMapScene(scene, in: ctx, routePosition: state.routePosition)
            if let stop = state.showcaseStop, let seconds = dwell[stop],
               let image = stills[stop] ?? clips[stop]?.frame(at: state.showcaseTime) {
                let fade = min(1, state.showcaseTime / 0.2, (seconds - state.showcaseTime) / 0.2)
                drawPopup(image, at: scene.points[stop], alpha: CGFloat(max(0, fade)), in: ctx, size: size)
            }
        }
    }

    /// The finished route, with a popup at the last stop that has a photo.
    public func exportMapPoster(
        trip: Trip,
        routeStyle: RouteAnimationStyle,
        mapProvider: MapProvider,
        mapTheme: MapVisualTheme,
        routeColor: RGBAColor,
        aspectRatio: VideoAspectRatio,
        popup: (stop: Int, image: CGImage)?,
        outputURL: URL
    ) async throws {
        guard !trip.stops.isEmpty else { throw ExportError.emptySelection }
        let size = aspectRatio.pixelSize
        let scene = await makeMapScene(
            trip: trip, provider: mapProvider, theme: mapTheme, routeStyle: routeStyle, color: routeColor, size: size
        )
        guard let ctx = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw ExportError.pixelBufferCreationFailed }

        drawMapScene(scene, in: ctx, routePosition: Double(trip.stops.count - 1))
        if let popup, scene.points.indices.contains(popup.stop) {
            drawPopup(popup.image, at: scene.points[popup.stop], alpha: 1, in: ctx, size: size)
        }

        #if canImport(UIKit)
        guard let image = ctx.makeImage(), let png = UIImage(cgImage: image).pngData() else {
            throw ExportError.imageEncodingFailed
        }
        try png.write(to: outputURL, options: .atomic)
        #else
        throw ExportError.imageEncodingFailed
        #endif
    }

    // MARK: - Mode 2: Slideshow + PiP Mini-Map (MP4)

    public func exportPiPSlideshow(
        slides: [Slide],
        photoSeconds: Double,
        maxClipSeconds: Double,
        pipConfig: PiPMiniMapConfig,
        aspectRatio: VideoAspectRatio,
        outputURL: URL,
        onProgress: @MainActor @Sendable (Double) -> Void
    ) async throws {
        var points: [PhotoPoint] = []
        var durations: [Double] = []
        var stills: [Int: CGImage] = [:]
        var clips: [Int: ClipFrameReader] = [:]
        for slide in slides {
            let seconds = SlideshowTimeline.seconds(for: slide.point, photoSeconds: photoSeconds, maxClipSeconds: maxClipSeconds)
            switch slide.media {
            case .image(let image):
                stills[points.count] = image
            case .video(let asset):
                guard let clip = await ClipFrameReader(asset: asset, seconds: seconds, fps: Self.fps) else { continue }
                clips[points.count] = clip
            }
            points.append(slide.point)
            durations.append(seconds)
        }
        guard !points.isEmpty else { throw ExportError.emptySelection }
        defer { clips.values.forEach { $0.finish() } }

        let size = aspectRatio.pixelSize
        let pipRect = Self.pipRect(for: pipConfig, in: size)
        let coordinates = ChinaCoordinateConverter.routeCoordinates(
            for: points.map(TripStop.init(slide:)), provider: pipConfig.mapProvider
        )
        let scene = await makeScene(
            coordinates: coordinates,
            legStyles: RouteGeometry.legStyles(for: points.map { ($0.latitude, $0.longitude) }, style: pipConfig.routeStyle),
            theme: pipConfig.mapTheme,
            color: pipConfig.timelineColor,
            rect: pipRect,
            scale: max(0.65, min(pipRect.width, pipRect.height) / 360)
        )
        let timeline = SlideshowTimeline(durations: durations)

        try await writeVideo(
            size: size, duration: timeline.duration, bitRate: 12_000_000, outputURL: outputURL, onProgress: onProgress
        ) { ctx, time in
            let state = timeline.state(at: time)
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: size))
            if let still = stills[state.slide] {
                // Subtle Ken Burns zoom on photos; clips already move.
                drawFilling(still, in: CGRect(origin: .zero, size: size), zoom: 1 + 0.08 * CGFloat(state.slideProgress), ctx: ctx)
            } else if let frame = clips[state.slide]?.frame(at: state.slideTime) {
                drawFilling(frame, in: CGRect(origin: .zero, size: size), zoom: 1, ctx: ctx)
            }
            drawPiP(scene, config: pipConfig, rect: pipRect, canvas: size, routePosition: state.routePosition, in: ctx)
        }
    }

    // MARK: - Save Helpers (Photos Library)

    public func saveVideoToPhotos(url: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }

    public func saveImageToPhotos(url: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
        }
    }

    // MARK: - Scenes

    /// A map background with its route already projected into canvas space (bottom-left origin).
    private struct MapScene {
        let background: CGImage?
        let rect: CGRect
        let points: [CGPoint]
        let legs: [[CGPoint]]
        let legStyles: [RouteAnimationStyle]
        let theme: MapVisualTheme
        let color: RGBAColor
        let scale: CGFloat
    }

    private func makeMapScene(
        trip: Trip, provider: MapProvider, theme: MapVisualTheme,
        routeStyle: RouteAnimationStyle, color: RGBAColor, size: CGSize
    ) async -> MapScene {
        await makeScene(
            coordinates: ChinaCoordinateConverter.routeCoordinates(for: trip.stops, provider: provider),
            legStyles: RouteGeometry.legStyles(for: trip.stops.map { ($0.latitude, $0.longitude) }, style: routeStyle),
            theme: theme,
            color: color,
            rect: CGRect(origin: .zero, size: size),
            scale: min(size.width, size.height) / 540
        )
    }

    private func makeScene(
        coordinates: [CLLocationCoordinate2D], legStyles: [RouteAnimationStyle],
        theme: MapVisualTheme, color: RGBAColor, rect: CGRect, scale: CGFloat
    ) async -> MapScene {
        let snapshot = await captureMapSnapshot(coordinates: coordinates, size: rect.size, theme: theme)
        let points = snapshot.map { snap in
            snap.points.map { CGPoint(x: rect.minX + $0.x, y: rect.maxY - $0.y) }
        } ?? projectWithoutMap(coordinates, in: rect)
        let legs = legStyles.indices.map {
            RouteGeometry.leg(from: points[$0], to: points[$0 + 1], style: legStyles[$0], up: 1)
        }
        return MapScene(
            background: snapshot?.image, rect: rect, points: points, legs: legs,
            legStyles: legStyles, theme: theme, color: color, scale: scale
        )
    }

    /// Offline fallback: the route still renders, on a plain background.
    private func projectWithoutMap(_ coords: [CLLocationCoordinate2D], in rect: CGRect) -> [CGPoint] {
        guard let region = MapRegionFitter.region(for: coords) else { return [] }
        return zip(coords, offsets(of: coords, from: region.center.longitude)).map { c, offset in
            CGPoint(
                x: rect.midX + CGFloat(offset / region.span.longitudeDelta) * rect.width,
                y: rect.midY + CGFloat((c.latitude - region.center.latitude) / region.span.latitudeDelta) * rect.height
            )
        }
    }

    public static func pipRect(for config: PiPMiniMapConfig, in size: CGSize) -> CGRect {
        let pip = config.pixelSize(in: size)
        let center = config.center(in: size)
        return CGRect(
            x: center.x - pip.width / 2,
            y: size.height - center.y - pip.height / 2,
            width: pip.width,
            height: pip.height
        )
    }

    // MARK: - Frame Drawing

    private func drawMapScene(_ scene: MapScene, in ctx: CGContext, routePosition: Double) {
        if let background = scene.background {
            ctx.draw(background, in: scene.rect)
        } else {
            ctx.setFillColor(scene.theme == .dark
                ? CGColor(red: 0.09, green: 0.12, blue: 0.18, alpha: 1)
                : CGColor(red: 0.90, green: 0.95, blue: 0.99, alpha: 1))
            ctx.fill(scene.rect)
        }
        drawRoute(scene, position: routePosition, in: ctx)
    }

    private func drawPopup(_ image: CGImage, at point: CGPoint, alpha: CGFloat, in ctx: CGContext, size: CGSize) {
        let scale = min(size.width, size.height) / 540
        let aspect = min(1.6, max(0.7, CGFloat(image.width) / CGFloat(max(1, image.height))))
        let area = 210 * 210 * scale * scale
        let cardW = (area * aspect).squareRoot(), cardH = cardW / aspect
        let margin = 24 * scale
        // Above the stop when it fits, otherwise below, so the marker stays visible.
        let above = point.y + 20 * scale
        let y = above + cardH <= size.height - margin ? above : point.y - 20 * scale - cardH
        let card = CGRect(
            x: max(margin, min(size.width - cardW - margin, point.x - cardW / 2)),
            y: max(margin, min(size.height - cardH - margin, y)),
            width: cardW, height: cardH
        )

        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.setShadow(offset: CGSize(width: 0, height: -4 * scale), blur: 16 * scale, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.addPath(CGPath(roundedRect: card, cornerWidth: 14 * scale, cornerHeight: 14 * scale, transform: nil))
        ctx.fillPath()
        let inner = card.insetBy(dx: 7 * scale, dy: 7 * scale)
        ctx.addPath(CGPath(roundedRect: inner, cornerWidth: 9 * scale, cornerHeight: 9 * scale, transform: nil))
        ctx.clip()
        drawFilling(image, in: inner, zoom: 1, ctx: ctx)
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    /// Aspect-fill; the caller clips.
    private func drawFilling(_ image: CGImage, in rect: CGRect, zoom: CGFloat, ctx: CGContext) {
        let w = CGFloat(max(1, image.width)), h = CGFloat(max(1, image.height))
        let scale = max(rect.width / w, rect.height / h) * zoom
        ctx.draw(image, in: CGRect(
            x: rect.midX - w * scale / 2, y: rect.midY - h * scale / 2, width: w * scale, height: h * scale
        ))
    }

    private func drawPiP(
        _ scene: MapScene, config: PiPMiniMapConfig, rect: CGRect, canvas: CGSize, routePosition: Double, in ctx: CGContext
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
        drawMapScene(scene, in: ctx, routePosition: routePosition)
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

    private func strokePath(_ points: [CGPoint], in ctx: CGContext) {
        guard let first = points.first else { return }
        ctx.beginPath()
        ctx.move(to: first)
        for p in points.dropFirst() { ctx.addLine(to: p) }
        ctx.strokePath()
    }

    private func drawRoute(_ scene: MapScene, position: Double, in ctx: CGContext) {
        let scale = scene.scale
        let color = scene.color.cgColor
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let head = RouteGeometry.head(along: scene.legs, position: position)

        // Dimmed route ahead
        ctx.saveGState()
        ctx.setAlpha(0.35)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(4 * scale)
        ctx.setLineDash(phase: 0, lengths: [8 * scale, 6 * scale])
        strokePath(scene.legs.flatMap { $0 }, in: ctx)
        ctx.restoreGState()

        // Travelled route, with a white casing so it reads on satellite maps
        if let head {
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            if scene.legStyles[head.legIndex] == .dashedLine {
                ctx.setLineDash(phase: 0, lengths: [12 * scale, 11 * scale])
            } else {
                ctx.setStrokeColor(white.copy(alpha: 0.85) ?? white)
                ctx.setLineWidth(8.5 * scale)
                strokePath(head.travelled, in: ctx)
            }
            ctx.setStrokeColor(color)
            ctx.setLineWidth(5.5 * scale)
            strokePath(head.travelled, in: ctx)
            ctx.restoreGState()
        }

        // Stop pins
        for (i, p) in scene.points.enumerated() {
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

        // Moving head (arrow / car / plane / train)
        let resolved = scene.legStyles[head.legIndex]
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
}
