import AVFoundation
import CoreGraphics
import VideoToolbox

/// Decodes a short section of a video as upright, SDR, constant-rate frames.
/// Holds a decoder only between the first `frame(at:)` and `finish()`, and can start over.
final class ClipFrameReader {
    private let asset: AVAsset
    private let tracks: [AVAssetTrack]
    private let composition: AVVideoComposition
    private let start: Double
    private let length: Double
    private var reader: AVAssetReader?
    private var output: AVAssetReaderVideoCompositionOutput?
    private var lastTime = 0.0
    private var restarts = 0
    private var pending: CMSampleBuffer?
    private var current: CGImage?
    var lastFrame: CGImage? { current }

    /// - Parameters:
    ///   - seconds: length of the slot this clip fills in the exported video.
    ///   - trim: the part the user chose; nil for the middle.
    init?(asset: AVAsset, seconds: Double, fps: Int32, trim: ClipTrim? = nil) async {
        do {
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let length = try await asset.load(.duration).seconds
            guard !tracks.isEmpty, length.isFinite, length > 0 else { return nil }

            // The composition applies rotation; 709 tone-maps HDR iPhone footage.
            let composition = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset)
            composition.frameDuration = CMTime(value: 1, timescale: fps)
            composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

            self.asset = asset
            self.tracks = tracks
            self.composition = composition
            start = ClipWindow.start(clipLength: length, slot: seconds, trim: trim)
            self.length = min(seconds, length - start)
        } catch {
            return nil
        }
    }

    private func open() {
        finish()
        guard let reader = try? AVAssetReader(asset: asset) else { return }
        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: tracks,
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        )
        output.videoComposition = composition
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return }
        reader.add(output)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600), duration: CMTime(seconds: length, preferredTimescale: 600)
        )
        self.reader = reader
        self.output = output
        if reader.startReading() { pending = output.copyNextSampleBuffer() }
    }

    /// Frame to show `time` seconds into the slot. The last frame is held; going back starts over.
    func frame(at time: Double) -> CGImage? {
        if reader == nil || time < lastTime - 0.001 {
            open()
        } else if reader?.status == .failed, restarts < 3 {
            restarts += 1
            let shown = current
            open()
            current = current ?? shown
        }
        lastTime = time
        while let sample = pending {
            let sampleTime = CMSampleBufferGetPresentationTimeStamp(sample).seconds - start
            if current != nil && sampleTime > time + 0.001 { break }
            if let buffer = CMSampleBufferGetImageBuffer(sample) {
                var image: CGImage?
                VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
                current = image ?? current
            }
            pending = output?.copyNextSampleBuffer()
        }
        return current
    }

    func finish() {
        pending = nil
        current = nil
        if reader?.status == .reading { reader?.cancelReading() }
        reader = nil
        output = nil
    }
}
