import XCTest
import AVFoundation
import UIKit
import SwiftUI
import MapKit
@testable import GeoTrace

/// Renders real files with synthetic media and inspects the result.
class RenderingTestCase: XCTestCase {
    let shots = URL(fileURLWithPath: "/tmp/geotrace-shots")
    let exporter = TripVideoExporter()

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
    }

    func trip(in country: String) -> Trip? {
        TripClusterer().buildTrips(from: DemoData.points, homeZones: []).first { $0.countries.contains(country) }
    }

    func slides(_ count: Int, clip: Int?) -> [PhotoPoint] {
        let points = DemoData.points.filter { $0.countryName == "Japan" }.evenlySampled(count)
        return points.enumerated().map { i, p in
            PhotoPoint(id: p.id, source: p.source, kind: i == clip ? .video : .photo, timestamp: p.timestamp,
                       latitude: p.latitude, longitude: p.longitude, durationSeconds: i == clip ? 6 : nil)
        }
    }

    func saveFrames(of url: URL, count: Int, duration: Double, name: String) async throws {
        for i in 0..<count {
            try await saveFrame(of: url, at: duration * (Double(i) + 0.5) / Double(count), name: "\(name)-\(i)")
        }
    }

    func still(_ color: UIColor) -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600), format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
            ("UP" as NSString).draw(at: CGPoint(x: 330, y: 200), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 160)])
        }.cgImage!
    }

    /// 640x360 clip that fades from black to white.
    func makeClip(seconds: Int) async throws -> URL {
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

    func brightness(_ image: CGImage) -> Double {
        var pixel = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(pixel[0]) / 255
    }

    func check(_ url: URL, seconds: Double, size: CGSize) async throws {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, seconds, accuracy: 0.1)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let natural = try await XCTUnwrap(tracks.first).load(.naturalSize)
        XCTAssertEqual(natural, size)
    }

    func saveFrame(of url: URL, at seconds: Double, name: String) async throws {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        try UIImage(cgImage: image).jpegData(compressionQuality: 0.8)?.write(to: shots.appendingPathComponent("\(name).jpg"))
    }
}

final class ExporterTests: RenderingTestCase {
    func testMapVideoWithPhotoAndClip() async throws {
        let clip = AVURLAsset(url: try await makeClip(seconds: 6))
        var options = JourneyPlan.Options()
        options.zoom = .wholeTrip
        options.photosPerStop = 2
        let plan = JourneyPlan(trip: try XCTUnwrap(trip(in: "Japan")), options: options)
        XCTAssertTrue(plan.popups.contains { $0.hasNext })
        let picture = still(.systemOrange)
        let out = shots.appendingPathComponent("map.mp4")
        try await exporter.exportMapVideo(plan: plan, look: .init(), outputURL: out, load: { $0.kind == .video ? .video(clip) : .image(picture) }) { _ in }
        if let pair = plan.popups.first(where: \.hasPrevious) { try await saveFrame(of: out, at: pair.start + 0.12, name: "map-crossfade") }
        try await check(out, seconds: plan.timeline.duration, size: CGSize(width: 1080, height: 1920))
        try await saveFrames(of: out, count: 4, duration: plan.timeline.duration, name: "map")
    }

    func testSlideshowMixesPhotosAndClipsInEveryShape() async throws {
        let points = slides(4, clip: 1)
        let clip = AVURLAsset(url: try await makeClip(seconds: 6)), picture = still(.systemTeal)
        for shape in PiPShape.allCases {
            var config = PiPMiniMapConfig()
            config.shape = shape
            config.normalizedWidth = 0.45
            let out = shots.appendingPathComponent("pip-\(shape.rawValue).mp4")
            let missing = try await exporter.exportPiPSlideshow(
                slides: points, settings: .init(photoSeconds: 1, maxClipSeconds: 2), pipConfig: config,
                aspectRatio: .square1x1, outputURL: out, load: { $0.kind == .video ? .video(clip) : .image(picture) }
            ) { _ in }
            XCTAssertEqual(missing, 0)
            try await check(out, seconds: 5, size: CGSize(width: 1080, height: 1080))
            try await saveFrame(of: out, at: 0.5, name: "pip-\(shape.rawValue)-photo")
            try await saveFrame(of: out, at: 2.7, name: "pip-\(shape.rawValue)-clip")
        }
    }

    func testEveryTransition() async throws {
        let points = slides(2, clip: nil)
        let pictures = [points[0].id: still(.systemOrange), points[1].id: still(.systemTeal)]
        for style in SlideTransition.allCases where style != .mix {
            let out = shots.appendingPathComponent("transition-\(style.rawValue).mp4")
            _ = try await exporter.exportPiPSlideshow(
                slides: points, settings: .init(photoSeconds: 1, transition: style, transitionSeconds: 0.6),
                pipConfig: PiPMiniMapConfig(), aspectRatio: .portrait9x16, outputURL: out,
                load: { pictures[$0.id].map(ShowcaseMedia.image) }
            ) { _ in }
            for (i, t) in [0.8, 0.95, 1.05, 1.2].enumerated() {
                try await saveFrame(of: out, at: t, name: "transition-\(style.rawValue)-\(i)")
            }
        }
    }

    func testManySlidesWithSomeMissing() async throws {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let points: [PhotoPoint] = (0..<150).map { i in
            PhotoPoint(id: "m\(i)", source: .iCloudPhotoKit, timestamp: base.addingTimeInterval(Double(i) * 600),
                       latitude: 35 + Double(i) * 0.01, longitude: 135 + Double(i) * 0.02)
        }
        let picture = still(.systemPurple)
        let out = shots.appendingPathComponent("many.mp4")
        var config = PiPMiniMapConfig()
        config.zoom = .city
        let missing = try await exporter.exportPiPSlideshow(
            slides: points, settings: .init(photoSeconds: 0.25, transition: .mix, transitionSeconds: 0.2), pipConfig: config,
            aspectRatio: .square1x1, outputURL: out, load: { $0.id.hasSuffix("7") ? nil : .image(picture) }
        ) { _ in }
        XCTAssertEqual(missing, 15)
        try await check(out, seconds: 37.5, size: CGSize(width: 1080, height: 1080))
        try await saveFrame(of: out, at: 20, name: "many")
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
        // Auckland to Los Angeles crosses the 180th meridian.
        let start = Date(timeIntervalSince1970: 0)
        let points: [PhotoPoint] = [
            PhotoPoint(id: "w0", source: .iCloudPhotoKit, timestamp: start, latitude: -36.85, longitude: 174.76),
            PhotoPoint(id: "w1", source: .iCloudPhotoKit, timestamp: start.addingTimeInterval(3600), latitude: -36.86, longitude: 174.77),
            PhotoPoint(id: "w2", source: .iCloudPhotoKit, timestamp: start.addingTimeInterval(7200), latitude: 34.05, longitude: -118.24)
        ]
        let world = TripClusterer().buildTrips(from: points, homeZones: [])[0]
        let japan = try XCTUnwrap(trip(in: "Japan"))
        for theme in MapVisualTheme.allCases {
            let subject = theme == .satellite ? world : japan
            let out = shots.appendingPathComponent("poster-\(theme.rawValue).png")
            let look = TripVideoExporter.MapVideoLook(
                routeStyle: .planeArc, provider: .appleMaps, theme: theme, color: .sakuraPink, aspectRatio: .landscape16x9,
                popup: PhotoPopupStyle(shape: theme == .dark ? .tall : .square)
            )
            try await exporter.exportMapPoster(
                trip: subject, look: look, popup: (subject.stops.count - 1, still(.systemGreen)), outputURL: out
            )
            XCTAssertEqual(UIImage(contentsOfFile: out.path)?.size, CGSize(width: 1920, height: 1080))
        }
    }

    func testCancelledExportStopsAndCleansUp() async throws {
        let plan = JourneyPlan(trip: try XCTUnwrap(trip(in: "Japan")), options: .init())
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("cancel.mp4")
        let exporter = exporter
        let task = Task {
            try await exporter.exportMapVideo(plan: plan, look: .init(), outputURL: out) { _ in }
        }
        task.cancel()
        do {
            try await task.value
            XCTFail("expected cancellation")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }
}

/// The moving map at different zooms.
final class FollowCameraTests: RenderingTestCase {
    func testAutoZoom() async throws { try await render("Japan", .auto, .circle) }
    func testStreetZoom() async throws { try await render("Japan", .street, .polaroid) }
    /// Taipei to San Francisco, over the 180th meridian.
    func testCityZoomOverThePacific() async throws { try await render("Taiwan", .city, .portrait) }

    /// A stroll through central Tokyo, there and part of the way back.
    func testWalkingThroughTown() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let path = [(35.6812, 139.7671), (35.6840, 139.7690), (35.6868, 139.7715), (35.6890, 139.7745), (35.6862, 139.7700), (35.6835, 139.7665)]
        let points = path.enumerated().map { i, p in
            PhotoPoint(id: "walk\(i)", source: .iCloudPhotoKit, timestamp: start.addingTimeInterval(Double(i) * 600),
                       latitude: p.0, longitude: p.1)
        }
        let trip = try XCTUnwrap(TripClusterer().buildTrips(from: points, homeZones: []).first)
        try await render("Walk", .street, .circle, trip: trip)
    }

    /// The preview's walker beside the exporter's, right- and left-facing.
    @MainActor
    func testWalkerPreviewMatchesExport() throws {
        let strides = [0, 0.125, 0.25, 0.375, 0.5, 0.75]
        let row = HStack(spacing: 4) {
            ForEach(strides, id: \.self) { WalkerBadge(stride: $0, facesLeft: $0 > 0.4, color: .blue, unit: 4) }
        }
        let renderer = ImageRenderer(content: row)
        renderer.scale = 1
        let preview = try XCTUnwrap(renderer.uiImage)

        let radius = FrameRenderer.walkerRadius * 4
        let size = CGSize(width: preview.size.width, height: radius * 2)
        XCTAssertEqual(preview.size.height, size.height, accuracy: 1)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let both = UIGraphicsImageRenderer(size: CGSize(width: size.width, height: size.height * 2 + 4), format: format).image { context in
            preview.draw(at: .zero)
            let ctx = context.cgContext
            ctx.translateBy(x: 0, y: size.height * 2 + 4)
            ctx.scaleBy(x: 1, y: -1)
            for (i, stride) in strides.enumerated() {
                FrameRenderer.drawWalker(
                    stride: stride, facesLeft: stride > 0.4,
                    at: CGPoint(x: radius + CGFloat(i) * (radius * 2 + 4), y: radius),
                    scale: 4, color: RGBAColor(swiftUIColor: .blue).cgColor, in: ctx
                )
            }
        }
        try both.pngData()?.write(to: shots.appendingPathComponent("walker.png"))
    }

    @MainActor
    private final class Peak {
        var value: UInt64 = 0
        nonisolated init() {}
    }

    /// The figure iOS itself uses to decide whether an app takes too much memory.
    private nonisolated static func memoryInUse() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    private func render(
        _ country: String, _ zoom: MapZoom, _ shape: PhotoPopupStyle.Shape, trip custom: Trip? = nil
    ) async throws {
        var options = JourneyPlan.Options()
        options.zoom = zoom
        options.maxPhotoStops = 2
        options.prefersClips = false
        let plan = JourneyPlan(trip: try XCTUnwrap(custom ?? trip(in: country)), options: options)
        var look = TripVideoExporter.MapVideoLook()
        look.popup = PhotoPopupStyle(shape: shape)
        let picture = still(.systemIndigo)
        let name = "follow-\(country)-\(zoom.rawValue)"
        let out = shots.appendingPathComponent("\(name).mp4")
        let began = Date()
        let peak = Peak()
        try await exporter.exportMapVideo(
            plan: plan, look: look, outputURL: out, load: { _ in .image(picture) }
        ) { _ in peak.value = max(peak.value, Self.memoryInUse()) }
        let peakMB = await peak.value >> 20
        print("\(name): \(plan.timeline.duration) s video took \(Date().timeIntervalSince(began)) s, peak memory \(peakMB) MB")
        // iPhones end apps that use much more than this
        XCTAssertGreaterThan(peakMB, 0)
        XCTAssertLessThan(peakMB, 1_200)
        try await check(out, seconds: plan.timeline.duration, size: CGSize(width: 1080, height: 1920))
        try await saveFrames(of: out, count: 10, duration: plan.timeline.duration, name: name)
    }
}

/// Map servers that don't answer. Needs no real maps, so it is quick.
final class BadConnectionTests: RenderingTestCase {
    /// The time limit must hold even when MapKit doesn't answer.
    @MainActor
    func testMapRequestObeysItsTimeLimit() async {
        let options = MKMapSnapshotter.Options()
        options.size = CGSize(width: 500, height: 900)
        let began = Date()
        let result = await SnapshotRequest.run(options, limit: 0.001)
        XCTAssertNil(result)
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
    }

    func testUnreachableMapServerEndsTheExport() async throws {
        let stage = try await stage { _, _, _ in nil }
        let began = Date()
        do {
            for frame in 0..<600 { try await stage.prepare(Double(frame) / 30) }
            XCTFail("expected an error")
        } catch TripVideoExporter.ExportError.mapUnavailable {}
        XCTAssertLessThan(Date().timeIntervalSince(began), 30)
    }

    func testCancelInterruptsAMapDownload() async throws {
        let stage = try await stage { _, _, _ in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            return nil
        }
        let began = Date()
        let task = Task { try await stage.prepare(0) }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        do {
            try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(began), 10)
    }

    private func stage(source: @escaping MapStage.TileSource) async throws -> MapStage {
        let plan = JourneyPlan(trip: try XCTUnwrap(trip(in: "Japan")), options: .init())
        let places = plan.trip.stops.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        return try await MapStage(
            coordinates: places,
            legStyles: RouteGeometry.legStyles(for: places.map { ($0.latitude, $0.longitude) }, style: .smartAuto),
            path: plan.camera, duration: plan.timeline.duration, rect: CGRect(x: 0, y: 0, width: 1080, height: 1920),
            look: .init(theme: .standard, color: .accentBlue, scale: 2), source: source
        )
    }
}

/// Cards, captions, music and clip sound in real files.
final class ExtrasTests: RenderingTestCase {
    /// A song with a drum hit twice a second.
    private func makeSong(seconds: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let count = AVAudioFrameCount(seconds * 44_100)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
        buffer.frameLength = count
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        for i in 0..<Int(count) {
            let t = Double(i) / 44_100, hit = t.truncatingRemainder(dividingBy: 0.5)
            samples[i] = Float(sin(t * 2 * .pi * 330) * 0.05 + sin(hit * 2 * .pi * 80) * exp(-hit * 18) * 0.8)
        }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        return url
    }

    /// Loudness of a file's sound between two moments; nil without a sound track.
    private func loudness(_ url: URL, _ from: Double, _ to: Double) async throws -> Double? {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600), end: CMTime(seconds: to, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        reader.add(output)
        reader.startReading()
        var sum = 0.0, count = 0.0
        while let sample = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample) {
            var chunk = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(block) / 2)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: chunk.count * 2, destination: &chunk)
            for value in chunk { sum += pow(Double(value) / 32_768, 2) }
            count += Double(chunk.count)
        }
        return count == 0 ? 0 : (sum / count).squareRoot()
    }

    func testSlideshowWithSongCardsAndClipSound() async throws {
        let track = try await MusicLibrary.importTrack(from: makeSong(seconds: 12))
        let song = MusicLibrary.url(for: track.id)
        defer { try? FileManager.default.removeItem(at: song) }
        XCTAssertEqual(track.duration, 12, accuracy: 0.2)
        XCTAssertGreaterThan(track.beats.count, 18)
        let grid = try XCTUnwrap(BeatGrid(track: track, start: 0))
        XCTAssertEqual(grid.interval, 0.5, accuracy: 0.02)

        // A clip that has sound of its own
        let silentClip = try await makeClip(seconds: 6)
        let clip = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        try await SoundMixer.add(.init(music: .init(url: song, start: 0, volume: 1), keepsClipSound: false), clips: [], to: silentClip, duration: 6, output: clip)

        let trip = try XCTUnwrap(trip(in: "Japan"))
        let slides = slides(6, clip: 3)
        var settings = TripVideoExporter.SlideshowSettings()
        settings.photoSeconds = 1.8
        settings.transition = .zoom
        let intro = VideoOverlays.intro(grid)
        let timeline = settings.timeline(for: slides, beats: grid, offset: intro)
        for index in 1..<slides.count {
            let cut = intro + timeline.start(of: index)
            XCTAssertEqual(try XCTUnwrap(grid.nearest(to: cut, within: 1)), cut, accuracy: 0.02)
        }
        let overlays = VideoOverlays(
            trip: trip, main: timeline.duration, extras: VideoExtras(), title: "",
            captions: CaptionTrack.slideshow(slides, in: trip, timeline: timeline, style: .placeAndDate), color: .sakuraPink, beats: grid
        )
        let picture = still(.systemTeal), out = shots.appendingPathComponent("extras-slideshow.mp4")
        let missing = try await exporter.exportPiPSlideshow(
            slides: slides, settings: settings, timeline: timeline, pipConfig: PiPMiniMapConfig(), aspectRatio: .portrait9x16,
            overlays: overlays, sound: .init(music: .init(url: song, start: 0, volume: 0.6), keepsClipSound: true), outputURL: out,
            load: { $0.kind == .video ? .video(AVURLAsset(url: clip)) : .image(picture) }
        ) { _ in }
        XCTAssertEqual(missing, 0)
        let length = overlays.script.duration
        try await check(out, seconds: length, size: CGSize(width: 1080, height: 1920))
        let early = try await loudness(out, 0.5, 2.5), end = try await loudness(out, length - 0.3, length)
        XCTAssertGreaterThan(try XCTUnwrap(early), 0.02)
        XCTAssertLessThan(try XCTUnwrap(end), try XCTUnwrap(early) * 0.4, "fades out")
        try await saveFrame(of: out, at: 0, name: "extras-title")
        try await saveFrame(of: out, at: intro + 0.9, name: "extras-caption")
        try await saveFrame(of: out, at: length - 0.5, name: "extras-ending")
    }

    /// iOS may stop the video encoder at any moment; the export must carry on.
    func testExportSurvivesEncoderFailures() async throws {
        let clip = try await makeClip(seconds: 4)
        let slides = slides(12, clip: 7)
        var settings = TripVideoExporter.SlideshowSettings()
        settings.photoSeconds = 2
        let length = settings.timeline(for: slides).duration
        XCTAssertGreaterThan(length, 20, "needs several parts")
        let picture = still(.systemTeal), out = shots.appendingPathComponent("recovered.mp4")

        // One failure in the middle, then a clip that breaks it twice
        let breaks = Countdown([100: 1, 440: 2])
        await exporter.simulateFailures { breaks.hit($0) }
        _ = try await exporter.exportPiPSlideshow(
            slides: slides, settings: settings, pipConfig: PiPMiniMapConfig(), aspectRatio: .square1x1, outputURL: out,
            load: { $0.kind == .video ? .video(AVURLAsset(url: clip)) : .image(picture) }, poster: { _ in picture }
        ) { _ in }
        XCTAssertEqual(breaks.total, 3)
        try await check(out, seconds: length, size: CGSize(width: 1080, height: 1080))
        try await saveFrame(of: out, at: 10.1, name: "recovered-join")

        // One that never recovers must end with a message, not hang
        await exporter.simulateFailures { $0 == 5 }
        do {
            _ = try await exporter.exportPiPSlideshow(
                slides: slides, settings: settings, pipConfig: PiPMiniMapConfig(), aspectRatio: .square1x1, outputURL: out,
                load: { _ in .image(picture) }
            ) { _ in }
            XCTFail("should give up")
        } catch TripVideoExporter.ExportError.writerFailed {}
        await exporter.simulateFailures(nil)
    }

    private final class Countdown: @unchecked Sendable {
        private let lock = NSLock()
        private var left: [Int: Int]
        private(set) var total = 0
        init(_ left: [Int: Int]) { self.left = left }
        func hit(_ frame: Int) -> Bool {
            lock.withLock {
                guard let count = left[frame], count > 0 else { return false }
                left[frame] = count - 1
                total += 1
                return true
            }
        }
    }

    func testMapVideoWithCardsAndSong() async throws {
        let song = try makeSong(seconds: 5)   // Shorter than the video, so it repeats
        var options = JourneyPlan.Options()
        options.zoom = .wholeTrip
        options.showsPhotos = false
        let plan = JourneyPlan(trip: try XCTUnwrap(trip(in: "Japan")), options: options)
        let overlays = VideoOverlays(
            trip: plan.trip, main: plan.timeline.duration, extras: VideoExtras(), title: "日本の春 2025",
            captions: CaptionTrack.journey(plan, style: .placeAndDate), color: .accentBlue
        )
        let out = shots.appendingPathComponent("extras-map.mp4")
        try await exporter.exportMapVideo(
            plan: plan, look: .init(), overlays: overlays,
            sound: .init(music: .init(url: song, start: 1, volume: 0.8), keepsClipSound: false), outputURL: out
        ) { _ in }
        try await check(out, seconds: overlays.script.duration, size: CGSize(width: 1080, height: 1920))
        let late = try await loudness(out, 6, 8)
        XCTAssertGreaterThan(try XCTUnwrap(late), 0.02, "the song repeats")
        try await saveFrame(of: out, at: 1, name: "extras-map-title")
        try await saveFrame(of: out, at: 4.5, name: "extras-map-caption")
    }

    /// Every shape of video, long and Chinese titles, and the year map.
    func testCardsInEveryShape() throws {
        let trips = TripClusterer().buildTrips(from: DemoData.points, homeZones: [])
        let year = try XCTUnwrap(TripYear.groups(trips).compactMap(Trip.init(year:)).first)
        let titles = ["", "兩個人的歐洲蜜月旅行：巴黎、米蘭、羅馬與更多城市", "Our very long summer journey across half of the world and back again"]
        for (ratio, title) in zip([VideoAspectRatio.portrait9x16, .square1x1, .landscape16x9], titles) {
            for (kind, trip) in [("trip", trips[0]), ("year", year)] {
                let overlays = VideoOverlays(trip: trip, main: 10, extras: VideoExtras(), title: title, captions: nil, color: .sakuraPink)
                for (name, time) in [("title", 1.5), ("ending", overlays.script.duration)] {
                    let size = ratio.pixelSize
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
                        let ctx = context.cgContext
                        ctx.translateBy(x: 0, y: size.height)
                        ctx.scaleBy(x: 1, y: -1)
                        ctx.setFillColor(CGColor(red: 0.4, green: 0.6, blue: 0.7, alpha: 1))
                        ctx.fill(CGRect(origin: .zero, size: size))
                        FrameRenderer.drawOverlays(overlays, at: time, in: ctx, size: size)
                    }
                    try image.jpegData(compressionQuality: 0.8)?.write(to: shots.appendingPathComponent("card-\(kind)-\(name)-\(Int(size.width))x\(Int(size.height)).jpg"))
                }
            }
        }
    }

    func testScorerPrefersDetailOverBlank() async {
        XCTAssertGreaterThan(PhotoScorer.sharpness(still(.gray)), PhotoScorer.sharpness(blank))
        let groups = SmartPicker.groups(6, from: DemoData.points.filter { $0.countryName == "Japan" })
        let picked = await PhotoScorer.best(of: groups, indexer: PhotoKitIndexer()) { _ in }
        XCTAssertEqual(picked.count, 6)
    }

    private var blank: CGImage {
        UIGraphicsImageRenderer(size: CGSize(width: 300, height: 300)).image { ctx in
            UIColor.gray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
        }.cgImage!
    }
}

/// Routes along real roads, and clips cut by the user.
final class RoadsAndTrimTests: RenderingTestCase {
    /// Over the mountains from Matsumoto to Takayama, then a walk through the old town.
    @MainActor
    func testMountainDriveFollowsRoads() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let path = [(36.2380, 137.9690), (36.1408, 137.2510), (36.1433, 137.2590), (36.1395, 137.2607)]
        let points = path.enumerated().map { i, p in
            PhotoPoint(id: "drive\(i)", source: .iCloudPhotoKit, timestamp: start.addingTimeInterval(Double(i) * 7200),
                       latitude: p.0, longitude: p.1)
        }
        let trip = try XCTUnwrap(TripClusterer().buildTrips(from: points, homeZones: []).first)
        var options = JourneyPlan.Options()
        options.showsPhotos = false
        let straight = JourneyPlan(trip: trip, options: options)
        XCTAssertFalse(straight.roadLegs.isEmpty)

        let finder = RoadFinder()
        await finder.find(straight.roadLegs, within: 120)
        let plan = JourneyPlan(trip: trip, options: options, roads: finder.paths)
        for leg in plan.roadLegs { print("road \(leg.key): \(finder.paths.packed[leg.key]?.count ?? -1) bytes, \(leg.km) km") }
        guard plan.roadLegs.contains(where: { (finder.paths.packed[$0.key]?.count ?? 0) > 0 }) else {
            throw XCTSkip("Apple Maps gave no directions on this machine")
        }
        let legs = try XCTUnwrap(plan.camera?.legs)
        XCTAssertGreaterThan(try XCTUnwrap(legs.map(\.count).max()), 20)

        for (name, roads) in [("straight", RoadPaths()), ("roads", finder.paths)] {
            try await exporter.exportMapPoster(
                trip: plan.trip, look: .init(), roads: roads, popup: nil, outputURL: shots.appendingPathComponent("route-\(name).png")
            )
        }
        let out = shots.appendingPathComponent("route-drive.mp4")
        try await exporter.exportMapVideo(plan: plan, look: .init(), outputURL: out) { _ in }
        try await check(out, seconds: plan.timeline.duration, size: CGSize(width: 1080, height: 1920))
        try await saveFrames(of: out, count: 8, duration: plan.timeline.duration, name: "route-drive")

        // Remembered by the next launch
        let again = RoadFinder()
        await again.find(plan.roadLegs, within: 1)
        XCTAssertEqual(again.paths.packed, finder.paths.packed)
    }

    /// The clip brightens steadily over 6 s, so brightness tells which part is shown.
    func testTrimmedPartIsPlayed() async throws {
        let asset = AVURLAsset(url: try await makeClip(seconds: 6)), picture = still(.systemTeal)
        var points = slides(2, clip: 0)
        points[0].trim = ClipTrim(start: 4.5, length: 1.5, clipLength: 6)
        let out = shots.appendingPathComponent("trimmed.mp4")
        var config = PiPMiniMapConfig()
        config.normalizedWidth = 0.16
        _ = try await exporter.exportPiPSlideshow(
            slides: points, settings: .init(photoSeconds: 1, transition: .none), pipConfig: config, aspectRatio: .square1x1,
            outputURL: out, load: { $0.kind == .video ? .video(asset) : .image(picture) }
        ) { _ in }
        try await check(out, seconds: 2.5, size: CGSize(width: 1080, height: 1080))
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: out))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: 0.1, preferredTimescale: 600)).image
        let corner = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: 0, width: 200, height: 200)))
        XCTAssertEqual(brightness(corner), 0.77, accuracy: 0.12, "4.6 s into the clip")
    }
}
