import XCTest
import AVFoundation
import UIKit
@testable import GeoTrace

/// Renders real files with synthetic media and inspects the result.
final class ExporterTests: XCTestCase {
    private let shots = URL(fileURLWithPath: "/tmp/geotrace-shots")
    private let exporter = TripVideoExporter()

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
    }

    func testMapVideoWithPhotoAndClip() async throws {
        let trip = try XCTUnwrap(japanTrip())
        let clip = try await makeClip(seconds: 6)
        let out = shots.appendingPathComponent("map.mp4")
        let showcases: [Int: (media: ShowcaseMedia, seconds: Double)] = [
            0: (.image(still(.systemOrange)), 1.6), 1: (.video(AVURLAsset(url: clip)), 3)
        ]
        try await exporter.exportMapVideo(
            trip: trip, routeStyle: .smartAuto, mapProvider: .auto, mapTheme: .standard, routeColor: .accentBlue,
            aspectRatio: .portrait9x16, showcases: showcases, outputURL: out
        ) { _ in }

        let timeline = JourneyTimeline(stopCount: trip.stops.count, dwellSeconds: [0: 1.6, 1: 3])
        try await check(out, seconds: timeline.duration, size: CGSize(width: 1080, height: 1920))
        let times: [Double] = [0.8, 2.0, 3.5, 5.0, timeline.duration - 0.2]
        for (i, t) in times.enumerated() {
            try await saveFrame(of: out, at: t, name: "map-\(i)")
        }
    }

    func testSlideshowMixesPhotosAndClipsInEveryShape() async throws {
        let points = DemoData.points.filter { $0.countryName == "Japan" }.evenlySampled(4)
        let clipURL = try await makeClip(seconds: 6)
        for shape in PiPShape.allCases {
            var config = PiPMiniMapConfig()
            config.shape = shape
            config.normalizedWidth = 0.45
            let slides = points.enumerated().map { i, p in
                let isClip = i == 1
                let point = PhotoPoint(id: p.id, source: p.source, kind: isClip ? .video : .photo, timestamp: p.timestamp,
                                       latitude: p.latitude, longitude: p.longitude, durationSeconds: isClip ? 6 : nil)
                return TripVideoExporter.Slide(point: point, media: isClip ? .video(AVURLAsset(url: clipURL)) : .image(still(.systemTeal)))
            }
            let out = shots.appendingPathComponent("pip-\(shape.rawValue).mp4")
            try await exporter.exportPiPSlideshow(
                slides: slides, photoSeconds: 1, maxClipSeconds: 2, pipConfig: config,
                aspectRatio: .square1x1, outputURL: out
            ) { _ in }
            try await check(out, seconds: 5, size: CGSize(width: 1080, height: 1080))
            try await saveFrame(of: out, at: 0.5, name: "pip-\(shape.rawValue)-photo")
            try await saveFrame(of: out, at: 2.7, name: "pip-\(shape.rawValue)-clip")
        }
    }

    func testClipFramesAdvance() async throws {
        let url = try await makeClip(seconds: 6)
        let loaded = await ClipFrameReader(asset: AVURLAsset(url: url), seconds: 2, fps: 30)
        let reader = try XCTUnwrap(loaded)
        // The clip fades black to white over 6 s; the slot is the middle 2 s.
        let first = brightness(try XCTUnwrap(reader.frame(at: 0)))
        let last = brightness(try XCTUnwrap(reader.frame(at: 1.9)))
        XCTAssertEqual(first, 0.33, accuracy: 0.12)
        XCTAssertEqual(last, 0.65, accuracy: 0.12)
        XCTAssertNotNil(reader.frame(at: 10), "holds the last frame")
        reader.finish()
    }

    func testPosterAndWorldSpanningTrip() async throws {
        // Auckland to Los Angeles spans 292 degrees: MapKit throws on an unclamped region.
        let start = Date(timeIntervalSince1970: 0)
        let points: [PhotoPoint] = [
            PhotoPoint(id: "w0", source: .iCloudPhotoKit, timestamp: start, latitude: -36.85, longitude: 174.76),
            PhotoPoint(id: "w1", source: .iCloudPhotoKit, timestamp: start.addingTimeInterval(3600), latitude: -36.86, longitude: 174.77),
            PhotoPoint(id: "w2", source: .iCloudPhotoKit, timestamp: start.addingTimeInterval(7200), latitude: 34.05, longitude: -118.24)
        ]
        let trip = TripClusterer().buildTrips(from: points, homeZones: [])[0]
        for theme in MapVisualTheme.allCases {
            let subject = theme == .satellite ? trip : try XCTUnwrap(japanTrip())
            let out = shots.appendingPathComponent("poster-\(theme.rawValue).png")
            try await exporter.exportMapPoster(
                trip: subject, routeStyle: .planeArc, mapProvider: .appleMaps, mapTheme: theme, routeColor: .sakuraPink,
                aspectRatio: .landscape16x9, popup: (subject.stops.count - 1, still(.systemGreen)), outputURL: out
            )
            XCTAssertEqual(UIImage(contentsOfFile: out.path)?.size, CGSize(width: 1920, height: 1080))
        }
    }

    func testCancelledExportStopsAndCleansUp() async throws {
        let trip = try XCTUnwrap(japanTrip())
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("cancel.mp4")
        let exporter = exporter
        let task = Task {
            try await exporter.exportMapVideo(
                trip: trip, routeStyle: .train, mapProvider: .auto, mapTheme: .dark, routeColor: .white,
                aspectRatio: .square1x1, showcases: [:], outputURL: out
            ) { _ in }
        }
        task.cancel()
        do {
            try await task.value
            XCTFail("expected cancellation")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    // MARK: Helpers

    private func japanTrip() -> Trip? {
        TripClusterer().buildTrips(from: DemoData.points, homeZones: []).first { $0.countries == ["Japan"] }
    }

    private func still(_ color: UIColor) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600), format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
            ("UP" as NSString).draw(at: CGPoint(x: 330, y: 200), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 160)])
        }.cgImage!
    }

    /// 640x360 clip that fades from black to white.
    private func makeClip(seconds: Int) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let frames = seconds * 30
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
            let b = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(b, [])
            memset(CVPixelBufferGetBaseAddress(b), Int32(255 * i / frames), CVPixelBufferGetDataSize(b))
            CVPixelBufferUnlockBaseAddress(b, [])
            adaptor.append(b, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return url
    }

    private func brightness(_ image: CGImage) -> Double {
        var pixel = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(pixel[0]) / 255
    }

    private func check(_ url: URL, seconds: Double, size: CGSize) async throws {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, seconds, accuracy: 0.1)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let natural = try await XCTUnwrap(tracks.first).load(.naturalSize)
        XCTAssertEqual(natural, size)
    }

    private func saveFrame(of url: URL, at seconds: Double, name: String) async throws {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        try UIImage(cgImage: image).jpegData(compressionQuality: 0.8)?.write(to: shots.appendingPathComponent("\(name).jpg"))
    }
}
