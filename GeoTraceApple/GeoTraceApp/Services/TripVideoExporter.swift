import Foundation
import AVFoundation
import CoreGraphics
import CoreImage
import MapKit
import Photos
#if canImport(UIKit)
import UIKit
#endif

/// Hardware-accelerated MP4 & PNG exporter for both:
/// - Mode 1: Map-First Journey Video & Poster (real MKMapSnapshotter base + animated route + vehicle/arrow + stop photo popups)
/// - Mode 2: Photo Slideshow + Customizable Animated PiP Mini-Map (real photos + MKMapSnapshotter PiP + Circle/Square/Star/Sakura)
public actor TripVideoExporter {
    public enum ExportError: LocalizedError {
        case emptySelection
        case writerSetupFailed
        case pixelBufferCreationFailed
        case snapshotFailed

        public var errorDescription: String? {
            switch self {
            case .emptySelection: return "Select a trip with at least one stop or photo first."
            case .writerSetupFailed: return "Could not initialize MP4 video writer."
            case .pixelBufferCreationFailed: return "Could not allocate video frame buffer."
            case .snapshotFailed: return "Could not render map snapshot."
            }
        }
    }

    public init() {}

    // MARK: - Map Snapshot Helper

    /// Captures a real MapKit snapshot covering all given coordinates and returns the CGImage + point projection closure.
    @MainActor
    private func captureMapSnapshot(
        coordinates: [CLLocationCoordinate2D],
        size: CGSize,
        theme: MapVisualTheme
    ) async -> (image: CGImage?, mapSnapshot: MKMapSnapshotter.Snapshot?) {
        guard !coordinates.isEmpty else { return (nil, nil) }

        let lats = coordinates.map(\.latitude)
        let lons = coordinates.map(\.longitude)
        let minLat = lats.min() ?? 0
        let maxLat = lats.max() ?? 0
        let minLon = lons.min() ?? 0
        let maxLon = lons.max() ?? 0

        let center = CLLocationCoordinate2D(
            latitude: (minLat + maxLat) / 2.0,
            longitude: (minLon + maxLon) / 2.0
        )
        let span = MKCoordinateSpan(
            latitudeDelta: max(0.08, (maxLat - minLat) * 1.45),
            longitudeDelta: max(0.08, (maxLon - minLon) * 1.45)
        )

        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(center: center, span: span)
        options.size = size
        options.scale = 1.0
        switch theme {
        case .satellite:
            options.mapType = .hybrid
        case .standard, .dark, .minimal:
            options.mapType = .standard
        }
        #if canImport(UIKit)
        if theme == .dark {
            options.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        } else {
            options.traitCollection = UITraitCollection(userInterfaceStyle: .light)
        }
        #endif

        let snapshotter = MKMapSnapshotter(options: options)
        do {
            let snap = try await snapshotter.start()
            #if canImport(UIKit)
            return (snap.image.cgImage, snap)
            #else
            return (nil, snap)
            #endif
        } catch {
            return (nil, nil)
        }
    }

    // MARK: - Mode 1: Map-First Journey Video (MP4) & Poster (PNG)

    public func exportMapVideo(
        trip: Trip,
        routeStyle: RouteAnimationStyle,
        mapTheme: MapVisualTheme,
        routeColor: RGBAColor,
        aspectRatio: VideoAspectRatio,
        showPhotoPopups: Bool,
        stopThumbnails: [UUID: CGImage],
        durationSeconds: Double = 8.0,
        fps: Int32 = 30,
        outputURL: URL,
        onProgress: @MainActor @Sendable (Double) -> Void
    ) async throws -> URL {
        guard !trip.stops.isEmpty else { throw ExportError.emptySelection }
        try? FileManager.default.removeItem(at: outputURL)

        let size = aspectRatio.pixelSize
        let coords = trip.stops.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        let snapResult = await captureMapSnapshot(coordinates: coords, size: size, theme: mapTheme)

        let projectedPoints: [CGPoint] = projectCoordinates(
            coords,
            snapshot: snapResult.mapSnapshot,
            in: CGRect(origin: .zero, size: size),
            paddingRatio: 0.14
        )

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 10_000_000]
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height)
            ]
        )

        guard writer.canAdd(input) else { throw ExportError.writerSetupFailed }
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let totalFrames = max(30, Int(durationSeconds * Double(fps)))
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        for frameIdx in 0..<totalFrames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }

            let progress = Double(frameIdx) / Double(max(1, totalFrames - 1))

            guard let pool = adaptor.pixelBufferPool else { throw ExportError.pixelBufferCreationFailed }
            var pixelBufferOut: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBufferOut)
            guard let pixelBuffer = pixelBufferOut else { throw ExportError.pixelBufferCreationFailed }

            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let ctx = CGContext(
                data: CVPixelBufferGetBaseAddress(pixelBuffer),
                width: Int(size.width),
                height: Int(size.height),
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) {
                renderMapFrame(
                    in: ctx,
                    size: size,
                    mapImage: snapResult.image,
                    trip: trip,
                    points: projectedPoints,
                    progress: progress,
                    routeStyle: routeStyle,
                    routeColor: routeColor,
                    mapTheme: mapTheme,
                    showPhotoPopups: showPhotoPopups,
                    stopThumbnails: stopThumbnails
                )
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

            let presentationTime = CMTime(value: CMTimeValue(frameIdx), timescale: fps)
            adaptor.append(pixelBuffer, withPresentationTime: presentationTime)

            if frameIdx % 8 == 0 || frameIdx == totalFrames - 1 {
                await onProgress(Double(frameIdx + 1) / Double(totalFrames))
            }
        }

        input.markAsFinished()
        await writer.finishWriting()
        return outputURL
    }

    public func exportMapPoster(
        trip: Trip,
        routeStyle: RouteAnimationStyle,
        mapTheme: MapVisualTheme,
        routeColor: RGBAColor,
        aspectRatio: VideoAspectRatio,
        showPhotoPopups: Bool,
        stopThumbnails: [UUID: CGImage],
        outputURL: URL
    ) async throws -> URL {
        guard !trip.stops.isEmpty else { throw ExportError.emptySelection }
        let size = aspectRatio.pixelSize
        let coords = trip.stops.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        let snapResult = await captureMapSnapshot(coordinates: coords, size: size, theme: mapTheme)
        let projectedPoints = projectCoordinates(
            coords,
            snapshot: snapResult.mapSnapshot,
            in: CGRect(origin: .zero, size: size),
            paddingRatio: 0.14
        )

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ExportError.pixelBufferCreationFailed
        }

        renderMapFrame(
            in: ctx,
            size: size,
            mapImage: snapResult.image,
            trip: trip,
            points: projectedPoints,
            progress: 1.0,
            routeStyle: routeStyle,
            routeColor: routeColor,
            mapTheme: mapTheme,
            showPhotoPopups: showPhotoPopups,
            stopThumbnails: stopThumbnails
        )

        #if canImport(UIKit)
        guard let cgImg = ctx.makeImage(),
              let pngData = UIImage(cgImage: cgImg).pngData() else {
            throw ExportError.snapshotFailed
        }
        try pngData.write(to: outputURL)
        #endif
        return outputURL
    }

    // MARK: - Mode 2: Photo Slideshow + Customizable PiP Mini-Map (MP4)

    public func exportPiPSlideshow(
        photos: [(PhotoPoint, CGImage)],
        pipConfig: PiPMiniMapConfig,
        aspectRatio: VideoAspectRatio,
        secondsPerPhoto: Double = 2.5,
        fps: Int32 = 30,
        outputURL: URL,
        onProgress: @MainActor @Sendable (Double) -> Void
    ) async throws -> URL {
        guard !photos.isEmpty else { throw ExportError.emptySelection }
        try? FileManager.default.removeItem(at: outputURL)

        let size = aspectRatio.pixelSize
        let shortSide = min(size.width, size.height)
        let pipW = shortSide * CGFloat(pipConfig.normalizedWidth)
        let pipH = (pipConfig.shape.supportsFreeResize && pipConfig.freeResizeEnabled)
            ? shortSide * CGFloat(pipConfig.normalizedHeight)
            : pipW

        // Capture real MapKit snapshot for the PiP Mini-Map!
        let coords = photos.map { CLLocationCoordinate2D(latitude: $0.0.latitude, longitude: $0.0.longitude) }
        let pipSnap = await captureMapSnapshot(
            coordinates: coords,
            size: CGSize(width: max(200, pipW), height: max(200, pipH)),
            theme: pipConfig.mapTheme
        )

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000]
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height)
            ]
        )

        guard writer.canAdd(input) else { throw ExportError.writerSetupFailed }
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let framesPerPhoto = max(1, Int(secondsPerPhoto * Double(fps)))
        let totalFrames = framesPerPhoto * photos.count
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        for frameIdx in 0..<totalFrames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }

            let photoIdx = min(photos.count - 1, frameIdx / framesPerPhoto)
            let localProgress = Double(frameIdx % framesPerPhoto) / Double(framesPerPhoto)
            let globalProgress = Double(frameIdx) / Double(max(1, totalFrames - 1))

            guard let pool = adaptor.pixelBufferPool else { throw ExportError.pixelBufferCreationFailed }
            var pixelBufferOut: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBufferOut)
            guard let pixelBuffer = pixelBufferOut else { throw ExportError.pixelBufferCreationFailed }

            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let ctx = CGContext(
                data: CVPixelBufferGetBaseAddress(pixelBuffer),
                width: Int(size.width),
                height: Int(size.height),
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) {
                renderPiPSlideshowFrame(
                    in: ctx,
                    size: size,
                    image: photos[photoIdx].1,
                    coords: coords,
                    pipMapImage: pipSnap.image,
                    pipSnapshot: pipSnap.mapSnapshot,
                    localProgress: localProgress,
                    globalProgress: globalProgress,
                    pipConfig: pipConfig
                )
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

            let presentationTime = CMTime(value: CMTimeValue(frameIdx), timescale: fps)
            adaptor.append(pixelBuffer, withPresentationTime: presentationTime)

            if frameIdx % 8 == 0 || frameIdx == totalFrames - 1 {
                await onProgress(Double(frameIdx + 1) / Double(totalFrames))
            }
        }

        input.markAsFinished()
        await writer.finishWriting()
        return outputURL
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

    // MARK: - Frame Drawing

    private func projectCoordinates(
        _ coords: [CLLocationCoordinate2D],
        snapshot: MKMapSnapshotter.Snapshot?,
        in rect: CGRect,
        paddingRatio: CGFloat
    ) -> [CGPoint] {
        if let snapshot {
            // Note: MKMapSnapshotter uses top-left origin, CGContext uses bottom-left origin
            return coords.map { coord in
                let p = snapshot.point(for: coord)
                return CGPoint(
                    x: rect.minX + p.x,
                    y: rect.maxY - p.y
                )
            }
        }

        let lats = coords.map(\.latitude)
        let lons = coords.map(\.longitude)
        let minLat = (lats.min() ?? 0) - 0.05
        let maxLat = (lats.max() ?? 1) + 0.05
        let minLon = (lons.min() ?? 0) - 0.05
        let maxLon = (lons.max() ?? 1) + 0.05
        let padX = rect.width * paddingRatio
        let padY = rect.height * paddingRatio

        return coords.map { coord in
            let nx = (coord.longitude - minLon) / max(0.0001, maxLon - minLon)
            let ny = (coord.latitude - minLat) / max(0.0001, maxLat - minLat)
            return CGPoint(
                x: rect.minX + padX + CGFloat(nx) * (rect.width - 2 * padX),
                y: rect.minY + padY + CGFloat(ny) * (rect.height - 2 * padY)
            )
        }
    }

    private func renderMapFrame(
        in ctx: CGContext,
        size: CGSize,
        mapImage: CGImage?,
        trip: Trip,
        points: [CGPoint],
        progress: Double,
        routeStyle: RouteAnimationStyle,
        routeColor: RGBAColor,
        mapTheme: MapVisualTheme,
        showPhotoPopups: Bool,
        stopThumbnails: [UUID: CGImage]
    ) {
        let fullRect = CGRect(origin: .zero, size: size)
        if let mapImage {
            ctx.draw(mapImage, in: fullRect)
        } else {
            let bg = mapTheme == .dark
                ? CGColor(red: 0.09, green: 0.12, blue: 0.18, alpha: 1)
                : CGColor(red: 0.90, green: 0.95, blue: 0.99, alpha: 1)
            ctx.setFillColor(bg)
            ctx.fill(fullRect)
        }

        let scale = min(size.width, size.height) / 540.0
        drawAnimatedRoute(
            in: ctx,
            points: points,
            progress: progress,
            routeStyle: routeStyle,
            routeColor: routeColor,
            scale: scale
        )

        // Optional stop photo popup card
        if showPhotoPopups && !points.isEmpty {
            let stopIdx = min(trip.stops.count - 1, Int(progress * Double(trip.stops.count)))
            let stop = trip.stops[stopIdx]
            if let thumb = stopThumbnails[stop.id] {
                let pt = points[stopIdx]
                let cardW = 190.0 * scale
                let cardH = 150.0 * scale
                let cx = max(24 * scale, min(size.width - cardW - 24 * scale, pt.x - cardW / 2))
                let cy = max(24 * scale, min(size.height - cardH - 24 * scale, pt.y + 20 * scale))
                let cardRect = CGRect(x: cx, y: cy, width: cardW, height: cardH)

                ctx.saveGState()
                let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 14 * scale, cornerHeight: 14 * scale, transform: nil)
                ctx.setShadow(offset: CGSize(width: 0, height: -4 * scale), blur: 16 * scale, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                ctx.addPath(cardPath)
                ctx.fillPath()
                ctx.restoreGState()

                let inset = 8.0 * scale
                let imgRect = cardRect.insetBy(dx: inset, dy: inset)
                ctx.saveGState()
                ctx.addPath(CGPath(roundedRect: imgRect, cornerWidth: 10 * scale, cornerHeight: 10 * scale, transform: nil))
                ctx.clip()
                ctx.draw(thumb, in: imgRect)
                ctx.restoreGState()
            }
        }
    }

    private func renderPiPSlideshowFrame(
        in ctx: CGContext,
        size: CGSize,
        image: CGImage,
        coords: [CLLocationCoordinate2D],
        pipMapImage: CGImage?,
        pipSnapshot: MKMapSnapshotter.Snapshot?,
        localProgress: Double,
        globalProgress: Double,
        pipConfig: PiPMiniMapConfig
    ) {
        // 1. Background full-bleed photo with subtle Ken Burns zoom (1.0 -> 1.08)
        let scale = 1.0 + 0.08 * localProgress
        let imgAspect = CGFloat(image.width) / CGFloat(max(1, image.height))
        let canvasAspect = size.width / size.height
        var drawW = size.width * scale
        var drawH = size.height * scale
        if imgAspect > canvasAspect {
            drawW = drawH * imgAspect
        } else {
            drawH = drawW / imgAspect
        }
        let drawRect = CGRect(
            x: (size.width - drawW) / 2,
            y: (size.height - drawH) / 2,
            width: drawW,
            height: drawH
        )
        ctx.draw(image, in: drawRect)

        // 2. PiP Mini-Map rect (supports proportional or free W x H resize for Rounded Square)
        let shortSide = min(size.width, size.height)
        let pipW = shortSide * CGFloat(pipConfig.normalizedWidth)
        let pipH = (pipConfig.shape.supportsFreeResize && pipConfig.freeResizeEnabled)
            ? shortSide * CGFloat(pipConfig.normalizedHeight)
            : pipW
        let pipRect = CGRect(
            x: size.width * CGFloat(pipConfig.normalizedCenterX) - pipW / 2,
            y: size.height * (1.0 - CGFloat(pipConfig.normalizedCenterY)) - pipH / 2,
            width: pipW,
            height: pipH
        )

        let maskPath = PiPMaskShape.cgPath(
            for: pipConfig.shape,
            in: pipRect,
            cornerRadiusRatio: pipConfig.cornerRadiusRatio
        )

        // 3. Draw clipped PiP map & animated route with configured opacity
        ctx.saveGState()
        ctx.setAlpha(CGFloat(pipConfig.opacity))
        ctx.addPath(maskPath)
        ctx.clip()

        if let pipMapImage {
            ctx.draw(pipMapImage, in: pipRect)
        } else {
            let bgColor = pipConfig.mapTheme == .dark
                ? CGColor(red: 0.11, green: 0.14, blue: 0.20, alpha: 1)
                : CGColor(red: 0.91, green: 0.95, blue: 0.98, alpha: 1)
            ctx.setFillColor(bgColor)
            ctx.fill(pipRect)
        }

        let projected = projectCoordinates(coords, snapshot: pipSnapshot, in: pipRect, paddingRatio: 0.18)
        drawAnimatedRoute(
            in: ctx,
            points: projected,
            progress: globalProgress,
            routeStyle: pipConfig.routeStyle,
            routeColor: pipConfig.timelineColor,
            scale: max(0.65, min(pipW, pipH) / 360.0)
        )
        ctx.restoreGState()

        // 4. Optional PiP Outline
        if pipConfig.outlineEnabled && pipConfig.outlineThickness > 0 {
            ctx.saveGState()
            ctx.setAlpha(CGFloat(pipConfig.opacity))
            ctx.addPath(maskPath)
            ctx.setStrokeColor(pipConfig.outlineColor.cgColor)
            ctx.setLineWidth(CGFloat(pipConfig.outlineThickness) * (shortSide / 360.0))
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    private func drawAnimatedRoute(
        in ctx: CGContext,
        points: [CGPoint],
        progress: Double,
        routeStyle: RouteAnimationStyle,
        routeColor: RGBAColor,
        scale: CGFloat
    ) {
        guard !points.isEmpty else { return }
        if points.count == 1 {
            let p = points[0]
            let r = 8.0 * scale
            ctx.setFillColor(routeColor.cgColor)
            ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            return
        }

        let totalSegs = points.count - 1
        let exact = max(0, min(Double(totalSegs), progress * Double(totalSegs)))
        let idx = min(totalSegs - 1, Int(exact))
        let frac = CGFloat(exact - Double(idx))

        // Dimmed preview path
        ctx.saveGState()
        ctx.setAlpha(0.28)
        ctx.setStrokeColor(routeColor.cgColor)
        ctx.setLineWidth(4.0 * scale)
        ctx.setLineDash(phase: 0, lengths: [8 * scale, 6 * scale])
        ctx.beginPath()
        ctx.move(to: points[0])
        for p in points.dropFirst() { ctx.addLine(to: p) }
        ctx.strokePath()
        ctx.restoreGState()

        // Active completed route
        ctx.saveGState()
        ctx.setStrokeColor(routeColor.cgColor)
        ctx.setLineWidth(5.5 * scale)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if routeStyle == .dashedLine || routeStyle == .planeArc {
            ctx.setLineDash(phase: 0, lengths: [12 * scale, 7 * scale])
        }
        ctx.beginPath()
        ctx.move(to: points[0])
        if idx >= 1 {
            for i in 1...idx { ctx.addLine(to: points[i]) }
        }
        let pA = points[idx]
        let pB = points[idx + 1]
        let head = CGPoint(x: pA.x + (pB.x - pA.x) * frac, y: pA.y + (pB.y - pA.y) * frac)
        ctx.addLine(to: head)
        ctx.strokePath()
        ctx.restoreGState()

        // Stop pins
        for (i, p) in points.enumerated() {
            let reached = Double(i) <= exact + 0.05
            let r = (reached ? 7.0 : 5.0) * scale
            ctx.setFillColor(reached ? routeColor.cgColor : CGColor(red: 0.6, green: 0.65, blue: 0.72, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.setLineWidth(2.0 * scale)
            ctx.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }

        // Moving Head (Arrow / Car / Plane / Train)
        let angle = atan2(pB.y - pA.y, pB.x - pA.x)
        ctx.saveGState()
        ctx.translateBy(x: head.x, y: head.y)
        ctx.rotate(by: angle)
        ctx.setFillColor(routeColor.cgColor)
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.setLineWidth(2.0 * scale)

        let resolved = routeStyle == .smartAuto ? (idx % 2 == 0 ? RouteAnimationStyle.planeArc : .miniCar) : routeStyle
        switch resolved {
        case .miniCar, .train:
            let w: CGFloat = (resolved == .train ? 28 : 22) * scale
            let h: CGFloat = 13 * scale
            let carPath = CGPath(roundedRect: CGRect(x: -w / 2, y: -h / 2, width: w, height: h), cornerWidth: 4 * scale, cornerHeight: 4 * scale, transform: nil)
            ctx.addPath(carPath)
            ctx.drawPath(using: .fillStroke)
        case .planeArc:
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 15 * scale, y: 0))
            ctx.addLine(to: CGPoint(x: -3 * scale, y: -14 * scale))
            ctx.addLine(to: CGPoint(x: -5 * scale, y: -3 * scale))
            ctx.addLine(to: CGPoint(x: -14 * scale, y: -6 * scale))
            ctx.addLine(to: CGPoint(x: -11 * scale, y: 0))
            ctx.addLine(to: CGPoint(x: -14 * scale, y: 6 * scale))
            ctx.addLine(to: CGPoint(x: -5 * scale, y: 3 * scale))
            ctx.addLine(to: CGPoint(x: -3 * scale, y: 14 * scale))
            ctx.closePath()
            ctx.drawPath(using: .fillStroke)
        default:
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 14 * scale, y: 0))
            ctx.addLine(to: CGPoint(x: -9 * scale, y: -9 * scale))
            ctx.addLine(to: CGPoint(x: -4 * scale, y: 0))
            ctx.addLine(to: CGPoint(x: -9 * scale, y: 9 * scale))
            ctx.closePath()
            ctx.drawPath(using: .fillStroke)
        }
        ctx.restoreGState()
    }
}
