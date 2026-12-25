import Foundation
import AVFoundation
import CoreGraphics
import CoreLocation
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
        case mediaUnavailable
        case mapUnavailable
        case soundFailed

        public var errorDescription: String? {
            switch self {
            case .emptySelection: return "Select a trip with at least one stop or photo first."
            case .writerFailed(let reason): return "Could not write the MP4 (\(reason)). Keep GeoTrace open while exporting."
            case .pixelBufferCreationFailed: return "Could not allocate video frame buffer."
            case .mapUnavailable: return "The map couldn't be loaded. Check your internet connection and try again."
            case .soundFailed: return "The music couldn't be added. Try another song, or export without music."
            case .mediaUnavailable: return "None of the selected photos could be loaded from iCloud. Check your connection."
            case .imageEncodingFailed: return "Could not encode the poster image."
            }
        }
    }

    private static let fps: Int32 = 30

    public init() {}

    // MARK: - MP4 Writing

    private func writeVideo(
        size: CGSize,
        duration: Double,
        bitRate: Int,
        outputURL: URL,
        onProgress: @MainActor @Sendable (Double) -> Void,
        prepare: (Double) async throws -> Void = { _ in },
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
                try await prepare(Double(frame) / Double(Self.fps))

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

    /// Look of a map video; what it shows and when comes from `JourneyPlan`.
    struct MapVideoLook: Sendable {
        var routeStyle: RouteAnimationStyle = .smartAuto
        var provider: MapProvider = .auto
        var theme: MapVisualTheme = .standard
        var color: RGBAColor = .accentBlue
        var aspectRatio: VideoAspectRatio = .portrait9x16
        var popup = PhotoPopupStyle()
    }

    /// - Parameter showcases: stop index -> photo or clip, for the plan's showcase stops that could be loaded.
    func exportMapVideo(
        plan: JourneyPlan,
        look: MapVideoLook,
        showcases: [Int: ShowcaseMedia],
        overlays: VideoOverlays? = nil,
        sound: SoundPlan? = nil,
        outputURL: URL,
        onProgress: @MainActor @Sendable (Double) -> Void
    ) async throws {
        guard !plan.trip.stops.isEmpty else { throw ExportError.emptySelection }

        var stills: [Int: CGImage] = [:]
        var clips: [Int: ClipFrameReader] = [:]
        let dwell = plan.showcases.mapValues(ShowcasePlan.seconds(for:))
        for (stop, media) in showcases {
            switch media {
            case .image(let image): stills[stop] = image
            case .video(let asset): clips[stop] = await ClipFrameReader(asset: asset, seconds: dwell[stop] ?? 1, fps: Self.fps)
            }
        }
        defer { clips.values.forEach { $0.finish() } }

        let script = overlays?.script ?? VideoScript(main: plan.timeline.duration, intro: 0, outro: 0)
        let size = look.aspectRatio.pixelSize
        let timeline = plan.timeline
        let places = plan.trip.stops.map { (lat: $0.latitude, lon: $0.longitude) }
        let stage = try await makeMapStage(trip: plan.trip, look: look, path: plan.camera, duration: timeline.duration)

        let silent = sound == nil ? outputURL : Self.temporaryVideo()
        defer { if sound != nil { try? FileManager.default.removeItem(at: silent) } }
        try await writeVideo(
            size: size, duration: script.duration, bitRate: 12_000_000, outputURL: silent, onProgress: onProgress,
            prepare: { try await stage.prepare(script.mainTime($0)) },
            render: { ctx, videoTime in
                let time = script.mainTime(videoTime)
                let state = timeline.state(at: time)
                let scene = stage.scene(at: time)
                FrameRenderer.drawMapScene(
                    scene, in: ctx, routePosition: state.routePosition,
                    stride: RouteGeometry.stride(state.stride, at: state.routePosition, along: places)
                )
                if let stop = state.showcaseStop, let seconds = dwell[stop], scene.points.indices.contains(stop),
                   let image = stills[stop] ?? clips[stop]?.frame(at: state.showcaseTime) {
                    let fade = min(1, state.showcaseTime / 0.2, (seconds - state.showcaseTime) / 0.2)
                    FrameRenderer.drawPopup(image, style: look.popup, at: scene.points[stop], alpha: CGFloat(max(0, fade)), in: ctx, size: size)
                }
                FrameRenderer.drawCredit(onDark: look.theme.isDark, in: ctx, size: size)
                if let overlays { FrameRenderer.drawOverlays(overlays, at: videoTime, in: ctx, size: size) }
            }
        )
        guard let sound else { return }
        let heard = showcases.compactMap { stop, media -> SoundMixer.Clip? in
            guard case .video(let asset) = media, let point = plan.showcases[stop], let start = timeline.start(ofShowcase: stop) else { return nil }
            let length = dwell[stop] ?? 1
            return .init(asset: asset, sourceStart: ClipWindow.start(clipLength: point.durationSeconds ?? length, slot: length),
                         time: script.intro + start, length: length)
        }
        try await SoundMixer.add(sound, clips: heard, to: silent, duration: script.duration, output: outputURL)
    }

    private static func temporaryVideo() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("silent-\(UUID().uuidString).mp4")
    }

    /// The finished route, with a popup at the last stop that has a photo.
    func exportMapPoster(
        trip: Trip, look: MapVideoLook, popup: (stop: Int, image: CGImage)?, outputURL: URL
    ) async throws {
        guard !trip.stops.isEmpty else { throw ExportError.emptySelection }
        let size = look.aspectRatio.pixelSize
        let scene = try await makeMapStage(trip: trip, look: look, path: nil, duration: 0).scene(at: 0)
        guard let ctx = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw ExportError.pixelBufferCreationFailed }

        FrameRenderer.drawMapScene(scene, in: ctx, routePosition: Double(trip.stops.count - 1))
        if let popup, scene.points.indices.contains(popup.stop) {
            FrameRenderer.drawPopup(popup.image, style: look.popup, at: scene.points[popup.stop], alpha: 1, in: ctx, size: size)
        }
        FrameRenderer.drawCredit(onDark: look.theme.isDark, in: ctx, size: size)

        #if canImport(UIKit)
        guard let image = ctx.makeImage(), let png = UIImage(cgImage: image).pngData() else {
            throw ExportError.imageEncodingFailed
        }
        try png.write(to: outputURL, options: .atomic)
        #else
        throw ExportError.imageEncodingFailed
        #endif
    }

    private func makeMapStage(trip: Trip, look: MapVideoLook, path: CameraPath?, duration: Double) async throws -> MapStage {
        let size = look.aspectRatio.pixelSize
        return try await MapStage(
            coordinates: ChinaCoordinateConverter.routeCoordinates(for: trip.stops, provider: look.provider),
            legStyles: RouteGeometry.legStyles(for: trip.stops.map { ($0.latitude, $0.longitude) }, style: look.routeStyle),
            path: path,
            duration: duration,
            rect: CGRect(origin: .zero, size: size),
            look: .init(theme: look.theme, color: look.color, scale: min(size.width, size.height) / 540)
        )
    }

    // MARK: - Mode 2: Slideshow + PiP Mini-Map (MP4)

    /// Timing and look of a slideshow, shared with the live preview.
    struct SlideshowSettings: Equatable, Sendable {
        var photoSeconds = 2.5
        var maxClipSeconds = 5.0
        var transition: SlideTransition = .fade
        var transitionSeconds = 0.5

        /// - Parameters:
        ///   - beats: when set, cuts land on them.
        ///   - offset: video time at which the first slide appears.
        func timeline(for slides: [PhotoPoint], beats: BeatGrid? = nil, offset: Double = 0) -> SlideshowTimeline {
            let durations = slides.map {
                SlideshowTimeline.seconds(for: $0, photoSeconds: photoSeconds, maxClipSeconds: maxClipSeconds)
            }
            return SlideshowTimeline(
                durations: beats?.snapped(durations, offset: offset) ?? durations,
                transitionSeconds: transition == .none ? 0 : transitionSeconds
            )
        }
    }

    /// Slides are loaded just before they appear and released afterwards, so the number of slides isn't limited by memory.
    /// - Returns: how many slides couldn't be loaded (the previous picture stays up in their place).
    func exportPiPSlideshow(
        slides: [PhotoPoint],
        settings: SlideshowSettings,
        timeline customTimeline: SlideshowTimeline? = nil,
        pipConfig: PiPMiniMapConfig,
        aspectRatio: VideoAspectRatio,
        overlays: VideoOverlays? = nil,
        sound: SoundPlan? = nil,
        outputURL: URL,
        load: @escaping @Sendable (PhotoPoint) async -> ShowcaseMedia?,
        onProgress: @MainActor @Sendable (Double) -> Void
    ) async throws -> Int {
        guard !slides.isEmpty else { throw ExportError.emptySelection }
        let size = aspectRatio.pixelSize
        let timeline = customTimeline ?? settings.timeline(for: slides)
        let script = overlays?.script ?? VideoScript(main: timeline.duration, intro: 0, outro: 0)
        let places = slides.map { (lat: $0.latitude, lon: $0.longitude) }
        let pipRect = Self.pipRect(for: pipConfig, in: size)
        let camera = Self.pipCamera(slides: slides, config: pipConfig, timeline: timeline)
        let stage = try await MapStage(
            coordinates: camera.coordinates, legStyles: camera.legStyles, path: camera.path,
            duration: timeline.duration, rect: pipRect,
            look: .init(theme: pipConfig.mapTheme, color: pipConfig.timelineColor, scale: Self.pipScale(for: pipConfig))
        )
        let clipLog = ClipLog()
        let loader = SlideLoader(slides: slides, timeline: timeline) { point in
            let media = await load(point)
            if sound?.keepsClipSound == true, case .video(let asset)? = media { clipLog.add(asset, for: point.id) }
            return media
        }
        defer { loader.finish() }

        let silent = sound == nil ? outputURL : Self.temporaryVideo()
        defer { if sound != nil { try? FileManager.default.removeItem(at: silent) } }
        try await writeVideo(
            size: size, duration: script.duration, bitRate: 12_000_000, outputURL: silent, onProgress: onProgress,
            prepare: { videoTime in
                let time = script.mainTime(videoTime)
                await loader.prepare(time)
                try await stage.prepare(time)
            },
            render: { ctx, videoTime in
                let time = script.mainTime(videoTime)
                let state = timeline.state(at: time)
                FrameRenderer.drawSlides(
                    state, style: settings.transition, size: size, in: ctx,
                    image: { loader.image($0, at: time) },
                    zooms: { loader.isStill($0) && slides[$0].kind == .photo }
                )
                // The mini-map makes way for the cards
                var pipConfig = pipConfig
                pipConfig.opacity *= 1 - (script.card(at: videoTime)?.alpha ?? 0)
                if pipConfig.opacity > 0.001 {
                    FrameRenderer.drawPiP(
                        stage.scene(at: time), config: pipConfig, rect: pipRect, canvas: size,
                        routePosition: state.routePosition,
                        stride: RouteGeometry.stride(state.stride, at: state.routePosition, along: places), in: ctx
                    )
                }
                FrameRenderer.drawCredit(onDark: true, in: ctx, size: size)
                if let overlays { FrameRenderer.drawOverlays(overlays, at: videoTime, in: ctx, size: size) }
            }
        )
        if loader.failures == slides.count {
            try? FileManager.default.removeItem(at: outputURL)
            throw ExportError.mediaUnavailable
        }
        if let sound {
            let heard = slides.indices.compactMap { index -> SoundMixer.Clip? in
                guard let asset = clipLog.asset(for: slides[index].id) else { return nil }
                let length = timeline.durations[index]
                return .init(
                    asset: asset, sourceStart: ClipWindow.start(clipLength: slides[index].durationSeconds ?? length, slot: length),
                    time: script.intro + timeline.start(of: index), length: length
                )
            }
            try await SoundMixer.add(sound, clips: heard, to: silent, duration: script.duration, output: outputURL)
        }
        return loader.failures
    }

    /// Clips met while rendering, kept for their sound.
    private final class ClipLog: @unchecked Sendable {
        private let lock = NSLock()
        private var assets: [String: AVAsset] = [:]
        func add(_ asset: AVAsset, for id: String) { lock.withLock { assets[id] = asset } }
        func asset(for id: String) -> AVAsset? { lock.withLock { assets[id] } }
    }

    /// Route and camera of the mini-map, shared with the live preview.
    static func pipCamera(
        slides: [PhotoPoint], config: PiPMiniMapConfig, timeline: SlideshowTimeline
    ) -> (coordinates: [CLLocationCoordinate2D], legStyles: [RouteAnimationStyle], path: CameraPath?) {
        let coordinates = ChinaCoordinateConverter.routeCoordinates(
            for: slides.map(TripStop.init(slide:)), provider: config.mapProvider
        )
        let styles = RouteGeometry.legStyles(for: slides.map { ($0.latitude, $0.longitude) }, style: config.routeStyle)
        let path = CameraPath(
            coordinates: coordinates.map { ($0.latitude, $0.longitude) }, legStyles: styles, zoom: config.zoom,
            position: { timeline.state(at: $0).routePosition }
        )
        return (coordinates, styles, path)
    }

    /// Size of the mini-map's lines and pins on a canvas 1080 pixels across.
    static func pipScale(for config: PiPMiniMapConfig) -> CGFloat {
        let pip = config.pixelSize(in: CGSize(width: 1080, height: 1080))
        return max(0.65, min(pip.width, pip.height) / 360)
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
}
