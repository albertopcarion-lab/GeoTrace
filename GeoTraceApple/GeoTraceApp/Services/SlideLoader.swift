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
    private(set) var failures = 0

    init(slides: [PhotoPoint], timeline: SlideshowTimeline, load: @escaping Load) {
        self.slides = slides
        self.timeline = timeline
        self.load = load
    }

    deinit { finish() }

    /// Times must not go backwards.
    func prepare(_ time: Double) async {
        let state = timeline.state(at: time)
        let first = state.transition?.from ?? state.slide
        let last = max(state.slide, state.transition?.to ?? 0)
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
            case .video(let asset)?:
                clips[index] = await ClipFrameReader(asset: asset, seconds: timeline.durations[index], fps: Int32(MapStage.fps))
            case nil:
                break
            }
            if stills[index] == nil && clips[index] == nil {
                // Keep the previous picture up rather than showing black
                failures += 1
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

    func finish() {
        pending.values.forEach { $0.cancel() }
        clips.values.forEach { $0.finish() }
        clips = [:]
    }
}
