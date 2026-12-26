#if DEBUG
import AVFoundation
import UIKit

/// Sample trips for UI tests (launch argument `-demoData`). Not compiled into release builds.
enum DemoData {
    private struct Place {
        let day: Double
        let lat: Double
        let lon: Double
        let city: String
        let country: String
        let count: Int
    }

    private static let places: [Place] = [
        Place(day: 0, lat: 35.6812, lon: 139.7671, city: "Tokyo", country: "Japan", count: 14),
        Place(day: 2, lat: 35.3606, lon: 138.7274, city: "Fujinomiya", country: "Japan", count: 6),
        Place(day: 3, lat: 35.0116, lon: 135.7681, city: "Kyoto", country: "Japan", count: 11),
        Place(day: 4, lat: 34.6937, lon: 135.5023, city: "Osaka", country: "Japan", count: 9),
        Place(day: 90, lat: 48.8566, lon: 2.3522, city: "Paris", country: "France", count: 12),
        Place(day: 92, lat: 45.4642, lon: 9.1900, city: "Milan", country: "Italy", count: 7),
        Place(day: 93, lat: 41.9028, lon: 12.4964, city: "Rome", country: "Italy", count: 10),
        Place(day: 200, lat: 39.9042, lon: 116.4074, city: "Beijing", country: "China", count: 8),
        Place(day: 201, lat: 31.2304, lon: 121.4737, city: "Shanghai", country: "China", count: 8),
        Place(day: 300, lat: 25.0330, lon: 121.5654, city: "Taipei", country: "Taiwan", count: 6),
        Place(day: 301, lat: 37.7749, lon: -122.4194, city: "San Francisco", country: "United States", count: 9)
    ]

    /// A numbered, colored picture for a sample photo; nil for anything else.
    static func picture(for id: String) -> UIImage? {
        guard id.hasPrefix("demo-"), let number = Int(id.split(separator: "-").last ?? "") else { return nil }
        let isTall = number % 3 == 0
        let size = isTall ? CGSize(width: 600, height: 800) : CGSize(width: 800, height: 600)
        let hue = CGFloat(id.unicodeScalars.reduce(0) { $0 + Int($1.value) } % 12) / 12
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor(hue: hue, saturation: 0.55, brightness: 0.85, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let font = UIFont.boldSystemFont(ofSize: 260)
            ("\(number)" as NSString).draw(
                at: CGPoint(x: size.width / 2 - 90, y: size.height / 2 - 150),
                withAttributes: [.font: font, .foregroundColor: UIColor.white]
            )
        }
    }

    private static let clipTask = Task { try? await makeClip() }

    /// Six seconds that count up, standing in for every sample video.
    static func clip() async -> AVAsset? { await clipTask.value.map { AVURLAsset(url: $0) } }

    private static func makeClip() async throws -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("demo-\(UUID().uuidString).mov")
        let width = 480, height = 640
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)
        for i in 0..<60 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 5_000_000) }
            var made: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool else { return nil }
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            guard let buffer = made else { return nil }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let ctx = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) {
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: 1, y: -1)
                UIGraphicsPushContext(ctx)
                UIColor(hue: CGFloat(i) / 60, saturation: 0.6, brightness: 0.8, alpha: 1).setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                let text = String(format: "%.1f", Double(i) / 10) as NSString
                text.draw(at: CGPoint(x: 90, y: 220), withAttributes: [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 180, weight: .bold), .foregroundColor: UIColor.white
                ])
                UIGraphicsPopContext()
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 10))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 60, timescale: 10))
        await writer.finishWriting()
        return writer.status == .completed ? url : nil
    }

    static let points: [PhotoPoint] = {
        var points: [PhotoPoint] = []
        for place in places {
            for i in 0..<place.count {
                points.append(point(i, at: place))
            }
        }
        return points
    }()

    private static func point(_ i: Int, at place: Place) -> PhotoPoint {
        let isVideo = i % 5 == 4
        let seconds: Double = 1_743_465_600 + place.day * 86_400 + Double(i) * 1_800
        let latitude: Double = place.lat + Double(i % 4) * 0.004
        let longitude: Double = place.lon + Double(i % 3) * 0.005
        return PhotoPoint(
            id: "demo-\(place.city)-\(i)",
            source: .iCloudPhotoKit,
            kind: isVideo ? .video : .photo,
            timestamp: Date(timeIntervalSince1970: seconds),
            latitude: latitude,
            longitude: longitude,
            isFavorite: i == 1,
            durationSeconds: isVideo ? 6 : nil,
            countryCode: ["Japan": "JP", "France": "FR", "Italy": "IT", "China": "CN", "Taiwan": "TW", "United States": "US"][place.country],
            countryName: place.country,
            cityName: place.city
        )
    }
}

/// Where `FreezeWatch` writes; the signal handler can't capture anything.
private var freezeFile: Int32 = -1

/// Writes down what the main thread is doing whenever it stops answering, for the UI tests.
enum FreezeWatch {
    static func start() {
        let main = pthread_self()
        freezeFile = open("/tmp/geotrace-shots/freezes.txt", O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard freezeFile >= 0 else { return }
        signal(SIGUSR2) { _ in
            var frames = [UnsafeMutableRawPointer?](repeating: nil, count: 90)
            backtrace_symbols_fd(&frames, backtrace(&frames, 90), freezeFile)
        }
        let thread = Thread {
            func note(_ text: String) { _ = text.withCString { write(freezeFile, $0, strlen($0)) } }
            while true {
                Thread.sleep(forTimeInterval: 0.5)
                let answered = DispatchSemaphore(value: 0), began = Date()
                DispatchQueue.main.async { answered.signal() }
                guard answered.wait(timeout: .now() + 3) == .timedOut else { continue }
                for look in 1...4 {
                    note("\n=== frozen since \(began), look \(look), processor time \(clock() / 1000) ms\n")
                    pthread_kill(main, SIGUSR2)
                    if answered.wait(timeout: .now() + 1.5) == .success { break }
                    if look == 4 { answered.wait() }
                }
                note("=== answered after \(Date().timeIntervalSince(began)) s\n")
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }
}
#endif
