import AVFoundation
import CoreGraphics

/// Supplies the photos and clips over a map video, loading each shortly before it appears and dropping it afterwards.
final class PopupLoader {
    typealias Load = @Sendable (PhotoPoint) async -> ShowcaseMedia?

    private struct Loaded: @unchecked Sendable { let media: ShowcaseMedia? }
    private enum Picture {
        case still(CGImage)
        case clip(ClipFrameReader)
        case unavailable
    }

    /// Shows clips as still pictures; set when decoding keeps breaking the export.
    var avoidsClips = false
    private(set) var missing = Set<Int>()
    /// Clips shown as still pictures.
    private(set) var replaced = Set<Int>()

    private let popups: [JourneyPlan.Popup]
    private let load: Load
    private let poster: @Sendable (PhotoPoint) async -> CGImage?
    private var pictures: [Int: Picture] = [:]
    private var pending: [Int: Task<Loaded, Never>] = [:]

    init(popups: [JourneyPlan.Popup], poster: @escaping @Sendable (PhotoPoint) async -> CGImage?, load: @escaping Load) {
        self.popups = popups
        self.poster = poster
        self.load = load
    }

    deinit { finish() }

    /// - Parameters:
    ///   - current: the popup on screen, if any.
    ///   - last: the popup on screen or the last one before.
    func prepare(current: Int?, last: Int?) async {
        // The one before is still needed while it fades out
        for index in pictures.keys where index < (current ?? (last ?? -1) + 1) - 1 || index > (last ?? -1) { drop(index) }
        if let current, pictures[current] == nil {
            pictures[current] = await fetch(current)
            // Only the clip on screen may keep a decoder busy; the one before holds its last picture
            if case .clip(let clip)? = pictures[current - 1] {
                pictures[current - 1] = clip.lastFrame.map(Picture.still) ?? .unavailable
                clip.finish()
            }
        }
        let next = (last ?? -1) + 1
        for ahead in next..<(next + 3) where ahead < popups.count && pictures[ahead] == nil { _ = request(ahead) }
    }

    private func fetch(_ index: Int) async -> Picture {
        let popup = popups[index]
        let media = await request(index).value.media
        pending[index] = nil
        switch media {
        case .image(let image)?:
            return .still(image)
        case .video(let asset)?:
            if !avoidsClips, let clip = await ClipFrameReader(asset: asset, seconds: popup.length, fps: Int32(MapStage.fps), trim: popup.point.trim) {
                return .clip(clip)
            }
            replaced.insert(index)
        case nil:
            break
        }
        if let image = await poster(popup.point) { return .still(image) }
        missing.insert(index)
        return .unavailable
    }

    private func request(_ index: Int) -> Task<Loaded, Never> {
        if let running = pending[index] { return running }
        let load = load, point = popups[index].point
        let task = Task { Loaded(media: await load(point)) }
        pending[index] = task
        return task
    }

    func image(_ index: Int, at time: Double) -> CGImage? {
        switch pictures[index] {
        case .still(let image)?: return image
        case .clip(let clip)?: return clip.frame(at: time)
        case .unavailable?, nil: return nil
        }
    }

    private func drop(_ index: Int) {
        if case .clip(let clip)? = pictures[index] { clip.finish() }
        pictures[index] = nil
    }

    /// Forgets what is on screen, so a part can be redone.
    func reset() { for index in Array(pictures.keys) { drop(index) } }

    func finish() {
        pending.values.forEach { $0.cancel() }
        pending = [:]
        reset()
    }
}
