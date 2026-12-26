import Foundation
import Photos
import CoreLocation
import AVFoundation
#if canImport(UIKit)
import UIKit
public typealias PlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit
public typealias PlatformImage = NSImage
#endif

/// Zero-download iCloud Photo Library metadata indexer using PhotoKit.
///
/// Even with "Optimize Storage" enabled on iPhone/iPad/Mac, `PHAsset.fetchAssets`
/// reads `location` and `creationDate` purely from Apple's local metadata index
/// without downloading full-resolution image or video binaries.
public actor PhotoKitIndexer {
    private let imageManager = PHCachingImageManager()

    public init() {}

    /// Current status without prompting.
    public nonisolated var authorizationStatus: PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    public func requestAuthorization() async -> PHAuthorizationStatus {
        await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    /// Indexes all geotagged photos & videos in batches (handles 100,000+ assets in seconds).
    public func indexAllGeotags(
        onProgress: @MainActor @Sendable (Int, Int) -> Void
    ) async -> [PhotoPoint] {
        let fetchOptions = PHFetchOptions()
        fetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        fetchOptions.includeHiddenAssets = false

        let fetchResult = PHAsset.fetchAssets(with: fetchOptions)
        let total = fetchResult.count
        var points: [PhotoPoint] = []
        points.reserveCapacity(min(total, 150_000))

        let batchSize = 2000
        for index in 0..<total {
            let asset = fetchResult.object(at: index)
            if let loc = asset.location, let date = asset.creationDate {
                let kind: MediaKind = asset.mediaType == .video ? .video : .photo
                points.append(PhotoPoint(
                    id: asset.localIdentifier,
                    source: .iCloudPhotoKit,
                    kind: kind,
                    timestamp: date,
                    latitude: loc.coordinate.latitude,
                    longitude: loc.coordinate.longitude,
                    isFavorite: asset.isFavorite,
                    durationSeconds: kind == .video ? asset.duration : nil
                ))
            }
            if index % batchSize == 0 || index == total - 1 {
                await onProgress(index + 1, total)
            }
        }
        return points
    }

    /// Streams a single thumbnail on demand from iCloud ONLY for photos inside an opened trip or slideshow.
    public func loadThumbnail(
        for localIdentifier: String,
        targetSize: CGSize = CGSize(width: 600, height: 600)
    ) async -> PlatformImage? {
        #if DEBUG
        if let demo = DemoData.picture(for: localIdentifier) { return demo }
        #endif
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = result.firstObject else { return nil }

        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true // Fetch single thumbnail on demand if cloud-only

        return await withCheckedContinuation { continuation in
            var resumed = false
            imageManager.requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFill,
                options: options
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if !isDegraded && !resumed {
                    resumed = true
                    continuation.resume(returning: image)
                }
            }
        }
    }

    /// Quick low-quality version first, then the sharp one. Stops the request when the consumer goes away,
    /// so flinging through thousands of photos doesn't queue thousands of downloads.
    public func thumbnails(for localIdentifier: String, side: CGFloat) -> AsyncStream<(image: PlatformImage, isFinal: Bool)> {
        let manager = imageManager
        return AsyncStream { continuation in
            #if DEBUG
            if let demo = DemoData.picture(for: localIdentifier) {
                continuation.yield((demo, true))
                continuation.finish()
                return
            }
            #endif
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
                continuation.finish()
                return
            }
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            let request = manager.requestImage(
                for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFill, options: options
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if let image { continuation.yield((image, !isDegraded)) }
                if !isDegraded { continuation.finish() }
            }
            continuation.onTermination = { reason in
                if case .cancelled = reason { manager.cancelImageRequest(request) }
            }
        }
    }

    /// Same as `loadThumbnail`, as an upright CGImage for the exporter (`UIImage.cgImage` ignores rotation).
    public func loadCGImage(for localIdentifier: String, targetSize: CGSize) async -> CGImage? {
        guard let image = await loadThumbnail(for: localIdentifier, targetSize: targetSize) else { return nil }
        #if canImport(UIKit)
        if image.imageOrientation == .up { return image.cgImage }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format)
            .image { _ in image.draw(at: .zero) }
            .cgImage
        #else
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
    }

    /// Photo or clip ready for the exporter. Falls back to a still if a clip can't be loaded.
    public func loadMedia(for point: PhotoPoint, side: CGFloat) async -> ShowcaseMedia? {
        if point.kind == .video, let asset = await loadVideoAsset(for: point.id) { return .video(asset) }
        return await loadCGImage(for: point.id, targetSize: CGSize(width: side, height: side)).map(ShowcaseMedia.image)
    }

    /// Streams an AVAsset on demand from iCloud ONLY for video clips selected in a trip showcase.
    public func loadVideoAsset(for localIdentifier: String) async -> AVAsset? {
        #if DEBUG
        if localIdentifier.hasPrefix("demo-") { return await DemoData.clip() }
        #endif
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = result.firstObject, asset.mediaType == .video else { return nil }

        let options = PHVideoRequestOptions()
        options.deliveryMode = .mediumQualityFormat
        options.isNetworkAccessAllowed = true

        return await withCheckedContinuation { continuation in
            imageManager.requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                continuation.resume(returning: avAsset)
            }
        }
    }
}
