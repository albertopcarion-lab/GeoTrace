import SwiftUI
import AVKit
import UIKit

struct PlatformImageView: View {
    let image: PlatformImage

    var body: some View {
        Color.clear
            .overlay { Image(uiImage: image).resizable().scaledToFill() }
            .clipped()
    }
}

/// Small in-memory cache so scrolling back doesn't re-request thumbnails.
@MainActor
enum ThumbnailCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 400
        return cache
    }()

    static func image(for point: PhotoPoint, side: CGFloat, indexer: PhotoKitIndexer) async -> UIImage? {
        // Android and Takeout imports carry only metadata
        guard point.source == .iCloudPhotoKit else { return nil }
        let key = "\(point.id)@\(Int(side))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let image = await indexer.loadThumbnail(for: point.id, targetSize: CGSize(width: side, height: side)) else {
            return nil
        }
        cache.setObject(image, forKey: key)
        return image
    }
}

/// Square thumbnail that loads only when it scrolls into view.
struct ThumbnailCell: View {
    @Environment(GeoTraceStore.self) private var store
    let point: PhotoPoint
    @State private var image: UIImage?
    @State private var didLoad = false

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.15)
            if let image {
                PlatformImageView(image: image)
            } else if didLoad {
                Image(systemName: point.source == .iCloudPhotoKit ? "exclamationmark.icloud" : "smartphone")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.mini)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .overlay(alignment: .bottomLeading) {
            if point.kind == .video {
                Label(durationText, systemImage: "play.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .shadow(radius: 2)
                    .padding(4)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(point.kind == .video ? "Video" : "Photo"), \(point.timestamp.formatted(date: .abbreviated, time: .shortened))")
        .task(id: point.id) {
            image = await ThumbnailCache.image(for: point, side: 300, indexer: store.indexer)
            didLoad = true
        }
    }

    private var durationText: String {
        let seconds = Int((point.durationSeconds ?? 0).rounded())
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// Muted clip without controls, for the live slideshow preview.
struct SlideClipView: UIViewRepresentable {
    let asset: AVAsset
    let startSeconds: Double
    let isPlaying: Bool

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> PlayerView {
        let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        player.isMuted = true
        player.seek(to: CMTime(seconds: startSeconds, preferredTimescale: 600))
        let view = PlayerView()
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        if isPlaying { view.playerLayer.player?.play() } else { view.playerLayer.player?.pause() }
    }

    static func dismantleUIView(_ view: PlayerView, coordinator: ()) {
        view.playerLayer.player?.pause()
        view.playerLayer.player = nil
    }
}

/// Progress, result message, and share button used by both studios.
struct ExportStatusView: View {
    let progress: Double?
    let message: String?
    let url: URL?

    var body: some View {
        if let progress {
            ProgressView(value: progress) {
                Text("\(message ?? "Rendering...") \(Int(progress * 100))%").font(.caption)
            }
        } else if let message {
            Text(message).font(.caption).foregroundStyle(.secondary)
        }
        if let url {
            ShareLink(item: url) {
                Label("Share Exported File", systemImage: "square.and.arrow.up")
            }
        }
    }
}

/// State of one export, including an honest result when saving to Photos fails.
@Observable
@MainActor
final class ExportJob {
    private(set) var progress: Double?
    private(set) var message: String?
    private(set) var url: URL?
    private var task: Task<Void, Never>?

    var isRunning: Bool { progress != nil }

    /// - Parameter work: writes the file to the given URL.
    func run(
        named prefix: String,
        extension ext: String,
        status: String,
        save: @escaping (URL) async throws -> Void,
        work: @escaping (URL) async throws -> Void
    ) {
        guard !isRunning else { return }
        progress = 0
        message = status
        url = nil
        // Backgrounding stops the video encoder, so keep the screen from locking.
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task {
            let output = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(prefix)-\(Int(Date().timeIntervalSince1970)).\(ext)")
            do {
                try await work(output)
                url = output
                do {
                    try await save(output)
                    message = "✓ Saved to Photos."
                } catch {
                    message = "Export finished, but it couldn't be saved to Photos. Use Share to keep it."
                }
            } catch is CancellationError {
                message = "Export cancelled."
            } catch {
                message = "Export failed: \(error.localizedDescription)"
            }
            progress = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    func update(_ value: Double) { if progress != nil { progress = value } }
    func cancel() { task?.cancel() }
}
