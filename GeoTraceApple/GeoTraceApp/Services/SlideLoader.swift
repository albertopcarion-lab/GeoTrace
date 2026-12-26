import CoreGraphics

/// Loads slides just before they appear and releases them afterwards, so memory doesn't limit how many there are.
final class SlideLoader {
    typealias Load = @Sendable (PhotoPoint) async -> ShowcaseMedia?

    private struct Loaded: @unchecked Sendable { let media: ShowcaseMedia? }

    private let slides: [PhotoPoint]
    private let timeline: SlideshowTimeline
    private let load: Load
    private var stills: [Int: CGImage] = [:]
    private var clips: [Int: ClipFrameReader] = [:]
    private var pending: [Int: Task<Loaded, Never>] = [:]
    private var next = 0
    private var failed = Set<Int>()
    /// Slides that couldn't be loaded.
    var failures: Int { failed.count }
    /// Shows clips as still pictures; set when decoding keeps breaking the export.
    var avoidsClips = false
    private let poster: @Sendable (PhotoPoint) async -> CGImage?

    init(slides: [PhotoPoint], timeline: SlideshowTimeline, poster: @escaping @Sendable (PhotoPoint) async -> CGImage? = { _ in nil }, load: @escaping Load) {
        self.slides = slides
        self.timeline = timeline
        self.load = load
        self.poster = poster
    }

    deinit { finish() }

    /// Times must not go backwards, except after `reset()`.
    func prepare(_ time: Double) async {
        let state = timeline.state(at: time)
        let first = state.transition?.from ?? state.slide
        let last = max(state.slide, state.transition?.to ?? 0)
        next = max(next, isReset ? first : next)
        isReset = false
        while next <= last {
            let index = next
            next += 1
            let media = await request(index).value.media
            pending[index] = nil
            // Download ahead while this slide renders
            for ahead in (index + 1)..<(index + 4) where ahead < slides.count { _ = request(ahead) }

            switch media {
            case .image(let image)?:
                stills[index] = image
            case .video? where avoidsClips:
                stills[index] = await poster(slides[index])
            case .video(let asset)?:
                clips[index] = await ClipFrameReader(asset: asset, seconds: timeline.durations[index], fps: Int32(MapStage.fps), trim: slides[index].trim)
            case nil:
                break
            }
            if stills[index] == nil && clips[index] == nil {
                // Keep the previous picture up rather than showing black
                failed.insert(index)
                stills[index] = stills[index - 1] ?? clips[index - 1]?.frame(at: 0)
            }
        }
        for index in stills.keys where index < first { stills[index] = nil }
        for index in clips.keys where index < first {
            clips[index]?.finish()
            clips[index] = nil
        }
    }

    private func request(_ index: Int) -> Task<Loaded, Never> {
        if let running = pending[index] { return running }
        let load = load, slide = slides[index]
        let task = Task { Loaded(media: await load(slide)) }
        pending[index] = task
        return task
    }

    func image(_ index: Int, at time: Double) -> CGImage? {
        stills[index] ?? clips[index]?.frame(at: time - timeline.start(of: index))
    }

    func isStill(_ index: Int) -> Bool { stills[index] != nil }

    private var isReset = false

    /// Forgets what is on screen, so an earlier time can be prepared again.
    func reset() {
        clips.values.forEach { $0.finish() }
        clips = [:]
        stills = [:]
        next = 0
        isReset = true
    }

    func finish() {
        pending.values.forEach { $0.cancel() }
        clips.values.forEach { $0.finish() }
        clips = [:]
    }
}
