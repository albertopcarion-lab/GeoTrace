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
            case .writerFailed(let reason): return "iOS kept stopping the video encoder (\(reason)). Close other apps that play or record video, then try again."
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

    /// Frames per file. iOS can shut down its video system at any moment (another app, a call, low memory, the lock screen),
    /// which kills the file being written, so a long video is made of short ones and only the broken one is redone.
    private static let partFrames = 10 * Int(fps)
    private static let attempts = 5

    #if DEBUG
    /// Tests: return true to break the encoder at this frame.
    private var breaksAt: (@Sendable (Int) -> Bool)?
    func simulateFailures(_ breaksAt: (@Sendable (Int) -> Bool)?) { self.breaksAt = breaksAt }
    #endif

    /// - Parameters:
    ///   - prepare: called before each frame. Times go back to the start of a part when it is redone.
    ///   - onTrouble: called before a part is redone, with the number of times it has failed.
    private func writeVideo(
        size: CGSize,
        duration: Double,
        bitRate: Int,
        outputURL: URL,
        onProgress: @MainActor @Sendable (Double) -> Void,
        onTrouble: (Int) -> Void = { _ in },
        prepare: (Double) async throws -> Void = { _ in },
        render: (CGContext, Double) -> Void
    ) async throws {
        let total = max(1, Int((duration * Double(Self.fps)).rounded()))
        var parts: [URL] = []
        defer { parts.forEach { try? FileManager.default.removeItem(at: $0) } }

        var first = 0
        while first < total {
            // No tiny leftover at the end
            let end = total - first < Self.partFrames * 3 / 2 ? total : first + Self.partFrames
            let url = Self.temporaryVideo()
            var failures = 0
            while true {
                do {
                    try await writePart(first..<end, of: total, size: size, bitRate: bitRate, to: url, onProgress: onProgress, prepare: prepare, render: render)
                    break
                } catch ExportError.writerFailed(let reason) {
                    failures += 1
                    guard failures < Self.attempts else {
                        throw ExportError.writerFailed("\(reason), at \(first * 100 / total)%")
                    }
                    try await Self.waitForVideoSystem()
                    onTrouble(failures)
                }
            }
            parts.append(url)
            onTrouble(0)
            first = end
        }

        try? FileManager.default.removeItem(at: outputURL)
        if parts.count == 1 {
            try FileManager.default.moveItem(at: parts[0], to: outputURL)
        } else {
            try await SoundMixer.join(parts, output: outputURL)
        }
    }

    /// Nothing can be encoded in the background, and a restarted video system needs a moment.
    @MainActor
    static func waitForVideoSystem() async throws {
        #if canImport(UIKit)
        while UIApplication.shared.applicationState == .background { try await Task.sleep(nanoseconds: 500_000_000) }
        #endif
        try await Task.sleep(nanoseconds: 1_500_000_000)
    }

    private func writePart(
        _ frames: Range<Int>, of total: Int, size: CGSize, bitRate: Int, to outputURL: URL,
        onProgress: @MainActor @Sendable (Double) -> Void,
        prepare: (Double) async throws -> Void,
        render: (CGContext, Double) -> Void
    ) async throws {
        try? FileManager.default.removeItem(at: outputURL)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            // Without reordering, parts join exactly
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitRate, AVVideoAllowFrameReorderingKey: false]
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
        func failure() -> ExportError {
            guard let error = writer.error as NSError? else { return .writerFailed("no response") }
            return .writerFailed("\(error.localizedDescription) \(error.code)")
        }

        do {
            guard writer.canAdd(input) else { throw failure() }
            writer.add(input)
            guard writer.startWriting() else { throw failure() }
            writer.startSession(atSourceTime: .zero)
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

            for frame in frames {
                var waits = 0
                while !input.isReadyForMoreMediaData {
                    // A dead encoder either says so or never becomes ready again
                    waits += 1
                    guard writer.status == .writing, waits < 6_000 else { throw failure() }
                    try await Task.sleep(nanoseconds: 5_000_000)
                }
                try Task.checkCancellation()
                try await prepare(Double(frame) / Double(Self.fps))
                #if DEBUG
                if breaksAt?(frame) == true { throw ExportError.writerFailed("simulated") }
                #endif

                try autoreleasepool {
                    var buffer: CVPixelBuffer?
                    if let pool = adaptor.pixelBufferPool {
                        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                    }
                    guard let buffer else {
                        // The pool disappears along with a dead encoder
                        throw writer.status == .writing ? ExportError.pixelBufferCreationFailed : failure()
                    }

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

                    let time = CMTime(value: CMTimeValue(frame - frames.lowerBound), timescale: Self.fps)
                    guard adaptor.append(buffer, withPresentationTime: time) else { throw failure() }
                }

                if frame % 8 == 0 || frame == total - 1 {
                    await onProgress(Double(frame + 1) / Double(total))
                }
            }

            input.markAsFinished()
            writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames.count), timescale: Self.fps))
            await writer.finishWriting()
            guard writer.status == .completed else { throw failure() }
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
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

    /// - Parameters:
    ///   - load: fetches the photo or clip for a popup, shortly before it appears.
    ///   - poster: still picture of a clip, shown if the clip keeps breaking the export.
    /// - Returns: how many popups couldn't be loaded, and how many clips had to be shown as still pictures.
    @discardableResult
    func exportMapVideo(
        plan: JourneyPlan,
        look: MapVideoLook,
        overlays: VideoOverlays? = nil,
        sound: SoundPlan? = nil,
        outputURL: URL,
        load: @escaping @Sendable (PhotoPoint) async -> ShowcaseMedia? = { _ in nil },
        poster: @escaping @Sendable (PhotoPoint) async -> CGImage? = { _ in nil },
        onProgress: @MainActor @Sendable (Double) -> Void
    ) async throws -> (missing: Int, stills: Int) {
        guard !plan.trip.stops.isEmpty else { throw ExportError.emptySelection }

        let clipLog = ClipLog()
        let pictures = PopupLoader(popups: plan.popups, poster: poster) { point in
            let media = await load(point)
            if sound?.keepsClipSound == true, case .video(let asset)? = media { clipLog.add(asset, for: point.id) }
            return media
        }
        defer { pictures.finish() }

        let script = overlays?.script ?? VideoScript(main: plan.timeline.duration, intro: 0, outro: 0)
        let size = look.aspectRatio.pixelSize
        let timeline = plan.timeline
        let places = plan.trip.stops.map { (lat: $0.latitude, lon: $0.longitude) }
        let stage = try await makeMapStage(trip: plan.trip, look: look, path: plan.camera, roads: plan.roads, duration: timeline.duration)

        let silent = sound == nil ? outputURL : Self.temporaryVideo()
        defer { if sound != nil { try? FileManager.default.removeItem(at: silent) } }
        try await writeVideo(
            size: size, duration: script.duration, bitRate: 12_000_000, outputURL: silent, onProgress: onProgress,
            onTrouble: { failures in
                if failures > 0 { pictures.reset() }
                pictures.avoidsClips = failures >= 2
            },
            prepare: { videoTime in
                let time = script.mainTime(videoTime)
                await pictures.prepare(current: plan.popupIndex(at: time), last: plan.lastPopup(startingBy: time))
                try await stage.prepare(time)
            },
            render: { ctx, videoTime in
                let time = script.mainTime(videoTime)
                let state = timeline.state(at: time)
                let scene = stage.scene(at: time)
                FrameRenderer.drawMapScene(
                    scene, in: ctx, routePosition: state.routePosition,
                    stride: RouteGeometry.stride(state.stride, at: state.routePosition, along: places)
                )
                if let index = plan.popupIndex(at: time), scene.points.indices.contains(plan.popups[index].stop) {
                    let popup = plan.popups[index], age = time - popup.start
                    let place = scene.points[popup.stop]
                    // Photos at the same stop swap without the map showing through: the new one covers the old before that leaves
                    let swap = popup.hasPrevious ? min(1, age / 0.3) : 1
                    if swap < 1, let old = pictures.image(index - 1, at: plan.popups[index - 1].length) {
                        FrameRenderer.drawPopup(old, style: look.popup, at: place, alpha: CGFloat(min(1, 2 - 2 * swap)), in: ctx, size: size)
                    }
                    if let image = pictures.image(index, at: age) {
                        let fadeIn = popup.hasPrevious ? swap * 2 : age / 0.2
                        let fadeOut = popup.hasNext ? 1 : (popup.length - age) / 0.2
                        FrameRenderer.drawPopup(
                            image, style: look.popup, at: place, alpha: CGFloat(max(0, min(1, fadeIn, fadeOut))), in: ctx, size: size
                        )
                    }
                }
                FrameRenderer.drawCredit(onDark: look.theme.isDark, in: ctx, size: size)
                if let overlays { FrameRenderer.drawOverlays(overlays, at: videoTime, in: ctx, size: size) }
            }
        )
        if let sound {
            let heard = plan.popups.compactMap { popup -> SoundMixer.Clip? in
                guard let asset = clipLog.asset(for: popup.point.id) else { return nil }
                return .init(
                    asset: asset, sourceStart: ClipWindow.start(clipLength: popup.point.durationSeconds ?? popup.length, slot: popup.length, trim: popup.point.trim),
                    time: script.intro + popup.start, length: popup.length
                )
            }
            try await SoundMixer.add(sound, clips: heard, to: silent, duration: script.duration, output: outputURL)
        }
        return (pictures.missing.count, pictures.replaced.count)
    }

    private static func temporaryVideo() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("part-\(UUID().uuidString).mp4")
    }

    /// The finished route, with a popup at the last stop that has a photo.
    func exportMapPoster(
        trip: Trip, look: MapVideoLook, roads: RoadPaths = RoadPaths(), popup: (stop: Int, image: CGImage)?, outputURL: URL
    ) async throws {
        guard !trip.stops.isEmpty else { throw ExportError.emptySelection }
        let size = look.aspectRatio.pixelSize
        let scene = try await makeMapStage(trip: trip, look: look, path: nil, roads: roads, duration: 0).scene(at: 0)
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

    private func makeMapStage(
        trip: Trip, look: MapVideoLook, path: CameraPath?, roads: RoadPaths, duration: Double
    ) async throws -> MapStage {
        let size = look.aspectRatio.pixelSize
        return try await MapStage(
            coordinates: ChinaCoordinateConverter.routeCoordinates(for: trip.stops, provider: look.provider),
            legStyles: RouteGeometry.legStyles(for: trip.stops.map { ($0.latitude, $0.longitude) }, style: look.routeStyle),
            roads: roads,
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
        roads: RoadPaths = RoadPaths(),
        aspectRatio: VideoAspectRatio,
        overlays: VideoOverlays? = nil,
        sound: SoundPlan? = nil,
        outputURL: URL,
        load: @escaping @Sendable (PhotoPoint) async -> ShowcaseMedia?,
        poster: @escaping @Sendable (PhotoPoint) async -> CGImage? = { _ in nil },
        onProgress: @MainActor @Sendable (Double) -> Void
    ) async throws -> Int {
        guard !slides.isEmpty else { throw ExportError.emptySelection }
        let size = aspectRatio.pixelSize
        let timeline = customTimeline ?? settings.timeline(for: slides)
        let script = overlays?.script ?? VideoScript(main: timeline.duration, intro: 0, outro: 0)
        let places = slides.map { (lat: $0.latitude, lon: $0.longitude) }
        let pipRect = Self.pipRect(for: pipConfig, in: size)
        let camera = Self.pipCamera(slides: slides, config: pipConfig, timeline: timeline, roads: roads)
        let stage = try await MapStage(
            coordinates: camera.coordinates, legStyles: camera.legStyles, roads: roads, path: camera.path,
            duration: timeline.duration, rect: pipRect,
            look: .init(theme: pipConfig.mapTheme, color: pipConfig.timelineColor, scale: Self.pipScale(for: pipConfig))
        )
        let clipLog = ClipLog()
        let loader = SlideLoader(slides: slides, timeline: timeline, poster: poster) { point in
            let media = await load(point)
            if sound?.keepsClipSound == true, case .video(let asset)? = media { clipLog.add(asset, for: point.id) }
            return media
        }
        defer { loader.finish() }

        let silent = sound == nil ? outputURL : Self.temporaryVideo()
        defer { if sound != nil { try? FileManager.default.removeItem(at: silent) } }
        try await writeVideo(
            size: size, duration: script.duration, bitRate: 12_000_000, outputURL: silent, onProgress: onProgress,
            onTrouble: { failures in
                if failures > 0 { loader.reset() }
                loader.avoidsClips = failures >= 2
            },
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
                    asset: asset, sourceStart: ClipWindow.start(clipLength: slides[index].durationSeconds ?? length, slot: length, trim: slides[index].trim),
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
        slides: [PhotoPoint], config: PiPMiniMapConfig, timeline: SlideshowTimeline, roads: RoadPaths = RoadPaths()
    ) -> (coordinates: [CLLocationCoordinate2D], legStyles: [RouteAnimationStyle], path: CameraPath?) {
        let coordinates = ChinaCoordinateConverter.routeCoordinates(
            for: slides.map(TripStop.init(slide:)), provider: config.mapProvider
        )
        let styles = RouteGeometry.legStyles(for: slides.map { ($0.latitude, $0.longitude) }, style: config.routeStyle)
        let path = CameraPath(
            coordinates: coordinates.map { ($0.latitude, $0.longitude) }, legStyles: styles, roads: roads, zoom: config.zoom,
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
