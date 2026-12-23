import Foundation
import AVFoundation
import CoreGraphics
import CoreImage

/// Hardware-accelerated MP4 & PNG exporter for both:
/// - Mode 1: Map-First Journey Video (route animation + vehicle/arrow + photo popups)
/// - Mode 2: Photo Slideshow + Customizable Animated PiP Mini-Map
public actor TripVideoExporter {
    public enum ExportError: Error {
        case emptySelection
        case writerSetupFailed
        case pixelBufferCreationFailed
    }

    public init() {}

    /// Exports Mode 2: Photo Slideshow with animated PiP Mini-Map overlay (Circle, Rounded Square, Star, Sakura).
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
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 12_000_000
            ]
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
                    allPoints: photos.map(\.0),
                    localProgress: localProgress,
                    globalProgress: globalProgress,
                    pipConfig: pipConfig
                )
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

            let presentationTime = CMTime(value: CMTimeValue(frameIdx), timescale: fps)
            adaptor.append(pixelBuffer, withPresentationTime: presentationTime)

            if frameIdx % 10 == 0 || frameIdx == totalFrames - 1 {
                await onProgress(Double(frameIdx + 1) / Double(totalFrames))
            }
        }

        input.markAsFinished()
        await writer.finishWriting()
        return outputURL
    }

    private func renderPiPSlideshowFrame(
        in ctx: CGContext,
        size: CGSize,
        image: CGImage,
        allPoints: [PhotoPoint],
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

        // Map backdrop (in full app, swap with cached MKMapSnapshotter / Google / AMap tile snapshot)
        let bgColor = pipConfig.mapTheme == .dark
            ? CGColor(red: 0.11, green: 0.14, blue: 0.20, alpha: 1)
            : CGColor(red: 0.91, green: 0.95, blue: 0.98, alpha: 1)
        ctx.setFillColor(bgColor)
        ctx.fill(pipRect)

        // Draw animated route polyline inside PiP
        if allPoints.count >= 2 {
            let lats = allPoints.map(\.latitude)
            let lons = allPoints.map(\.longitude)
            let minLat = (lats.min() ?? 0) - 0.05
            let maxLat = (lats.max() ?? 1) + 0.05
            let minLon = (lons.min() ?? 0) - 0.05
            let maxLon = (lons.max() ?? 1) + 0.05
            let pad = min(pipW, pipH) * 0.18

            func project(_ pt: PhotoPoint) -> CGPoint {
                let nx = (pt.longitude - minLon) / max(0.0001, maxLon - minLon)
                let ny = (pt.latitude - minLat) / max(0.0001, maxLat - minLat)
                return CGPoint(
                    x: pipRect.minX + pad + CGFloat(nx) * (pipRect.width - 2 * pad),
                    y: pipRect.minY + pad + CGFloat(ny) * (pipRect.height - 2 * pad)
                )
            }

            let projected = allPoints.map(project)
            let activeSegments = globalProgress * Double(projected.count - 1)
            let completedIdx = Int(activeSegments)
            let segFrac = activeSegments - Double(completedIdx)

            ctx.setStrokeColor(pipConfig.timelineColor.cgColor)
            ctx.setLineWidth(max(3.0, shortSide * 0.006))
            ctx.setLineCap(.round)
            if pipConfig.routeStyle == .dashedLine {
                ctx.setLineDash(phase: 0, lengths: [10, 6])
            }

            ctx.beginPath()
            ctx.move(to: projected[0])
            for i in 1...min(completedIdx, projected.count - 1) {
                ctx.addLine(to: projected[i])
            }
            var head = projected[min(completedIdx, projected.count - 1)]
            if completedIdx + 1 < projected.count {
                let next = projected[completedIdx + 1]
                head = CGPoint(
                    x: head.x + (next.x - head.x) * CGFloat(segFrac),
                    y: head.y + (next.y - head.y) * CGFloat(segFrac)
                )
                ctx.addLine(to: head)
            }
            ctx.strokePath()

            // Active moving marker dot
            ctx.setFillColor(pipConfig.timelineColor.cgColor)
            let dotR = max(5.0, shortSide * 0.01)
            ctx.fillEllipse(in: CGRect(x: head.x - dotR, y: head.y - dotR, width: dotR * 2, height: dotR * 2))
        }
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
}
