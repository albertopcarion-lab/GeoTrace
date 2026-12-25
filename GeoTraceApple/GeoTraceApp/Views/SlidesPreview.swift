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
        let image = clips[point.id]?.currentFrame() ?? images[point.id]
        if let image { lastShown = image }
        // Keeps the previous photo up while the next one streams in
        return image ?? lastShown
    }

    func isLoaded(_ point: PhotoPoint) -> Bool {
        _ = revision   // The storage isn't observed, so this is what refreshes the caller
        return images[point.id] != nil || clips[point.id] != nil
    }

    /// - Parameter needed: the current slide first, then its neighbors.
    func load(_ needed: [PhotoPoint], slot: (PhotoPoint) -> Double, indexer: PhotoKitIndexer) async {
        let ids = Set(needed.map(\.id))
        images = images.filter { ids.contains($0.key) }
        for (id, clip) in clips where !ids.contains(id) {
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
        for point in needed where point.kind == .video && clips[point.id] == nil {
            guard let asset = await indexer.loadVideoAsset(for: point.id), !Task.isCancelled else { continue }
            let start = ClipWindow.start(clipLength: point.durationSeconds ?? 0, slot: slot(point))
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
    func setPlaying(_ ids: Set<String>) {
        for (id, clip) in clips { clip.setPlaying(ids.contains(id)) }
    }
}

/// Muted player that hands out its current frame.
@MainActor
private final class PreviewClip {
    let player: AVPlayer
    private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ])
    private var frame: CGImage?
    private var isPlaying = false

    init(asset: AVAsset, start: Double) async {
        let item = AVPlayerItem(asset: asset)
        // The composition turns the frames upright
        item.videoComposition = try? await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset)
        item.add(output)
        player = AVPlayer(playerItem: item)
        player.isMuted = true
        await player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setPlaying(_ playing: Bool) {
        guard playing != isPlaying else { return }
        isPlaying = playing
        if playing {
            player.play()
        } else {
            player.pause()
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
