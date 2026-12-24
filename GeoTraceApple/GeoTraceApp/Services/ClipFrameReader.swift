import AVFoundation
import CoreGraphics
import VideoToolbox

/// Decodes a short section of a video as upright, SDR, constant-rate frames.
final class ClipFrameReader {
    private let reader: AVAssetReader
    private let output: AVAssetReaderVideoCompositionOutput
    private let start: Double
    private var started = false
    private var pending: CMSampleBuffer?
    private var current: CGImage?

    /// - Parameter seconds: length of the slot this clip fills in the exported video.
    init?(asset: AVAsset, seconds: Double, fps: Int32) async {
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

            let output = AVAssetReaderVideoCompositionOutput(
                videoTracks: tracks,
                videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            )
            output.videoComposition = composition
            output.alwaysCopiesSampleData = false

            let reader = try AVAssetReader(asset: asset)
            guard reader.canAdd(output) else { return nil }
            reader.add(output)
            let start = ClipWindow.start(clipLength: length, slot: seconds)
            reader.timeRange = CMTimeRange(
                start: CMTime(seconds: start, preferredTimescale: 600),
                duration: CMTime(seconds: min(seconds, length - start), preferredTimescale: 600)
            )
            self.reader = reader
            self.output = output
            self.start = start
        } catch {
            return nil
        }
    }

    /// Frame to show `time` seconds into the slot. Times must not go backwards; the last frame is held.
    func frame(at time: Double) -> CGImage? {
        if !started {
            started = true
            guard reader.startReading() else { return nil }
            pending = output.copyNextSampleBuffer()
        }
        while let sample = pending {
            let sampleTime = CMSampleBufferGetPresentationTimeStamp(sample).seconds - start
            if current != nil && sampleTime > time + 0.001 { break }
            if let buffer = CMSampleBufferGetImageBuffer(sample) {
                var image: CGImage?
                VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
                current = image ?? current
            }
            pending = output.copyNextSampleBuffer()
        }
        return current
    }

    func finish() {
        pending = nil
        current = nil
        if reader.status == .reading { reader.cancelReading() }
    }
}
