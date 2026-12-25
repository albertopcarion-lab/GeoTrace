import CoreGraphics
import Vision
import UIKit

/// Chooses the best-looking picture from each shortlist, using small thumbnails only.
enum PhotoScorer {
    static func best(
        of groups: [[PhotoPoint]], indexer: PhotoKitIndexer, onProgress: @MainActor @Sendable (Double) -> Void
    ) async -> Set<String> {
        var chosen = Set<String>()
        for (index, group) in groups.enumerated() {
            if Task.isCancelled { break }
            if group.count == 1 {
                chosen.insert(group[0].id)
            } else {
                let scores = await withTaskGroup(of: (Int, Double).self) { tasks in
                    for (position, point) in group.enumerated() {
                        tasks.addTask {
                            guard let image = await indexer.loadCGImage(for: point.id, targetSize: CGSize(width: 400, height: 400)) else {
                                return (position, -.infinity)
                            }
                            return (position, await score(image))
                        }
                    }
                    return await tasks.reduce(into: [Int: Double]()) { $0[$1.0] = $1.1 }
                }
                let winner = group.indices.max { (scores[$0] ?? 0, $1) < (scores[$1] ?? 0, $0) } ?? 0
                chosen.insert(group[winner].id)
            }
            await onProgress(Double(index + 1) / Double(groups.count))
        }
        return chosen
    }

    static func score(_ image: CGImage) async -> Double {
        if #available(iOS 18.0, *), let result = try? await CalculateImageAestheticsScoresRequest().perform(on: image) {
            // Receipts, menus and screenshots count as "utility"
            return Double(result.overallScore) - (result.isUtility ? 1 : 0)
        }
        return sharpness(image)
    }

    /// Detail minus a penalty for very dark or blown-out pictures, roughly 0 to 1.
    static func sharpness(_ image: CGImage) -> Double {
        let side = 96
        var pixels = [UInt8](repeating: 0, count: side * side)
        guard let ctx = CGContext(
            data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return 0 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var edges = 0.0, total = 0.0
        for y in 1..<(side - 1) {
            for x in 1..<(side - 1) {
                let i = y * side + x
                let around = Int(pixels[i - 1]) + Int(pixels[i + 1]) + Int(pixels[i - side]) + Int(pixels[i + side])
                edges += abs(Double(around - 4 * Int(pixels[i])))
                total += Double(pixels[i])
            }
        }
        let count = Double((side - 2) * (side - 2))
        let brightness = total / count / 255
        return min(1, edges / count / 60) - max(0, abs(brightness - 0.5) - 0.3) * 2
    }
}
