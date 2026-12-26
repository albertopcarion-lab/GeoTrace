import SwiftUI
import AVFoundation
import VideoToolbox

/// Live slideshow, drawn by the exporter's own code so transitions look the same.
struct SlidesPreview: View {
    let loader: SlidePreviewLoader
    let slides: [PhotoPoint]
    let state: SlideshowTimeline.State
    let transition: SlideTransition

    var body: some View {
        // Read here so new pictures trigger a redraw even while paused
        let _ = loader.revision
        Canvas(opaque: true) { context, size in
            context.withCGContext { ctx in
                ctx.translateBy(x: 0, y: size.height)
                ctx.scaleBy(x: 1, y: -1)
                FrameRenderer.drawSlides(
                    state, style: transition, size: size, in: ctx,
                    image: { slides.indices.contains($0) ? loader.image(for: slides[$0]) : nil },
                    zooms: { slides.indices.contains($0) && slides[$0].kind == .photo }
                )
            }
        }
    }
}

/// Keeps pictures for the slides around the current one.
@Observable
@MainActor
final class SlidePreviewLoader {
    private(set) var revision = 0
    /// Lets clips be heard in the preview.
    @ObservationIgnored var playsSound = false { didSet { for clip in clips.values { clip.player.isMuted = !playsSound } } }
    @ObservationIgnored private var images: [String: CGImage] = [:]
    @ObservationIgnored private var clips: [String: PreviewClip] = [:]
    @ObservationIgnored private var lastShown: CGImage?

    func image(for point: PhotoPoint) -> CGImage? {
        let image = picture(for: point)
        if let image { lastShown = image }
        // Keeps the previous photo up while the next one streams in
        return image ?? lastShown
    }

    /// Nil until this very photo or clip has loaded.
    func picture(for point: PhotoPoint) -> CGImage? {
        _ = revision
        return clips[point.id]?.currentFrame() ?? images[point.id]
    }

    func isLoaded(_ point: PhotoPoint) -> Bool {
        _ = revision   // The storage isn't observed, so this is what refreshes the caller
        return images[point.id] != nil || clips[point.id] != nil
    }

    /// - Parameters:
    ///   - needed: the current slide first, then its neighbors.
    ///   - clipLimit: how many of them may play as clips; each keeps a video decoder.
    func load(_ needed: [PhotoPoint], clipLimit: Int = 3, slot: (PhotoPoint) -> Double, indexer: PhotoKitIndexer) async {
        let ids = Set(needed.map(\.id))
        images = images.filter { ids.contains($0.key) }
        let playable = Set(needed.prefix(clipLimit).map(\.id))
        for (id, clip) in clips where !playable.contains(id) {
            clip.player.pause()
            clips[id] = nil
        }
        if needed.isEmpty { lastShown = nil }
        for point in needed where images[point.id] == nil {
            let image = await indexer.loadCGImage(for: point.id, targetSize: CGSize(width: 900, height: 900))
            if Task.isCancelled { return }
            images[point.id] = image
            revision += 1
        }
        for point in needed.prefix(clipLimit) where point.kind == .video {
            let start = ClipWindow.start(clipLength: point.durationSeconds ?? 0, slot: slot(point), trim: point.trim)
            if let clip = clips[point.id] {
                clip.start = start   // Trimmed since it was loaded
                continue
            }
            guard let asset = await indexer.loadVideoAsset(for: point.id), !Task.isCancelled else { continue }
            let clip = await PreviewClip(asset: asset, start: start)
            if Task.isCancelled { return }
            clip.player.isMuted = !playsSound
            clips[point.id] = clip
            revision += 1
        }
    }

    /// Frees the video decoders, which exports need more.
    func releaseClips() {
        clips.values.forEach { $0.player.replaceCurrentItem(with: nil) }
        clips = [:]
    }

    /// Plays the clips on screen and holds the rest.
    /// - Parameter times: clips on screen, with the seconds since each appeared.
    func setPlaying(_ times: [String: Double]) {
        for (id, clip) in clips { clip.setPlaying(from: times[id]) }
    }

    /// Shows one moment of a clip while the preview is paused.
    func hold(_ id: String, at time: Double) {
        clips[id]?.show(time) { [weak self] in self?.revision += 1 }
    }
}

/// Muted player that hands out its current frame.
@MainActor
private final class PreviewClip {
    let player: AVPlayer
    /// Where the shown part begins.
    var start: Double
    private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ])
    private var frame: CGImage?
    private var isPlaying = false

    init(asset: AVAsset, start: Double) async {
        self.start = start
        let item = AVPlayerItem(asset: asset)
        // The composition turns the frames upright
        item.videoComposition = try? await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset)
        item.add(output)
        player = AVPlayer(playerItem: item)
        player.isMuted = true
        await player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// - Parameter time: seconds into the shown part; nil to hold.
    func setPlaying(from time: Double?) {
        guard (time != nil) != isPlaying else { return }
        isPlaying = time != nil
        if let time {
            // Already in place the first time; not after scrubbing, or when the preview starts over
            if abs(player.currentTime().seconds - start - max(0, time)) > 0.35 { seek(to: time) }
            player.play()
        } else {
            player.pause()
        }
    }

    private func seek(to time: Double, done: (@MainActor () -> Void)? = nil) {
        let slack = CMTime(seconds: 0.1, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: start + max(0, time), preferredTimescale: 600), toleranceBefore: slack, toleranceAfter: slack) { _ in
            Task { @MainActor in done?() }
        }
    }

    private var isSeeking = false
    private var target: Double?

    /// Follows the slider, skipping moments it can't keep up with.
    func show(_ time: Double, done: @escaping @MainActor () -> Void) {
        guard !isPlaying else { return }
        target = time
        guard !isSeeking, abs(player.currentTime().seconds - start - max(0, time)) > 0.1 else { return }
        isSeeking = true
        Task { @MainActor in
            while let next = target {
                target = nil
                await withCheckedContinuation { continuation in seek(to: next) { continuation.resume() } }
                try? await Task.sleep(nanoseconds: 60_000_000)   // Until the frame reaches the output
                done()
            }
            isSeeking = false
        }
    }

    func currentFrame() -> CGImage? {
        let time = player.currentTime()
        if output.hasNewPixelBuffer(forItemTime: time),
           let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
            var image: CGImage?
            VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
            frame = image ?? frame
        }
        return frame
    }
}
