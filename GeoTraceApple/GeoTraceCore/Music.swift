import Foundation

/// A song the user added, kept inside the app.
public struct Soundtrack: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public var title: String
    public var duration: Double
    /// Seconds from the start of the song.
    public var beats: [Double]

    public init(id: UUID = UUID(), title: String, duration: Double, beats: [Double]) {
        self.id = id
        self.title = title
        self.duration = duration
        self.beats = beats
    }
}

public struct MusicOptions: Codable, Hashable, Sendable {
    public var trackID: UUID?
    /// Where in the song the video starts.
    public var start = 0.0
    public var volume = 0.8
    public var matchesBeat = true
    public var keepsClipSound = false

    public init() {}
}

/// Beats in video time. The song repeats from its chosen start when the video is longer.
public struct BeatGrid: Equatable, Sendable {
    private let beats: [Double]
    private let loop: Double
    public let interval: Double

    /// Nil when the song has no steady beat to follow.
    public init?(track: Soundtrack, start: Double) {
        let start = min(max(0, start), max(0, track.duration - 1))
        let inside = track.beats.filter { $0 >= start && $0 < track.duration }.map { $0 - start }
        guard inside.count >= 4, let first = inside.first, let last = inside.last else { return nil }
        beats = inside
        loop = track.duration - start
        interval = (last - first) / Double(inside.count - 1)
        guard interval > 0.1 else { return nil }
    }

    /// Beat closest to `time`; nil when there is none within `within` seconds.
    public func nearest(to time: Double, within: Double) -> Double? {
        let turn = (time / loop).rounded(.down)
        var best: Double?
        for t in [turn - 1, turn, turn + 1] where t >= 0 {
            let local = time - t * loop
            var low = 0, high = beats.count
            while low < high {
                let middle = (low + high) / 2
                if beats[middle] < local { low = middle + 1 } else { high = middle }
            }
            for index in [low - 1, low] where beats.indices.contains(index) {
                let beat = beats[index] + t * loop
                if abs(beat - time) < abs((best ?? .infinity) - time) { best = beat }
            }
        }
        return best.flatMap { abs($0 - time) <= within ? $0 : nil }
    }

    /// Adjusts slide lengths so every cut lands on a beat (or half or quarter beat, for quick slides).
    /// - Parameter offset: video time at which the first slide appears.
    public func snapped(_ durations: [Double], offset: Double) -> [Double] {
        guard !durations.isEmpty else { return [] }
        let average = durations.reduce(0, +) / Double(durations.count)
        let parts = average >= interval * 0.75 ? 1.0 : (average >= interval * 0.375 ? 2.0 : 4.0)
        let step = interval / parts
        var target = offset, previous = offset
        return durations.map { duration in
            target += duration
            // Beat before or after the target, then the nearest subdivision of it
            var cut = target
            if let beat = nearest(to: target, within: interval) {
                cut = beat + ((target - beat) / step).rounded() * step
            }
            while cut < previous + step * 0.75 { cut += step }
            defer { previous = cut }
            return cut - previous
        }
    }
}

/// Finds the beat of a song: how strongly notes start over time, the tempo that repeats best,
/// then the steady series of beats that hits the most note starts.
public enum BeatTracker {
    /// - Parameters:
    ///   - samples: mono audio.
    ///   - rate: samples per second.
    public static func beats(in samples: [Float], rate: Double) -> [Double] {
        let hop = max(1, Int(rate / 100))   // 10 ms steps
        let frames = samples.count / hop
        guard frames > 300 else { return [] }

        // Loudness of the low notes (drums, bass) and of everything, in steps
        var low = [Double](repeating: 0, count: frames), all = low
        let smoothing = 1 - exp(-2 * Double.pi * 150 / rate)
        var filtered = 0.0
        for frame in 0..<frames {
            var lowSum = 0.0, sum = 0.0
            for index in (frame * hop)..<((frame + 1) * hop) {
                let value = Double(samples[index])
                filtered += smoothing * (value - filtered)
                lowSum += filtered * filtered
                sum += value * value
            }
            low[frame] = log(1e-7 + lowSum / Double(hop))
            all[frame] = log(1e-7 + sum / Double(hop))
        }

        // Rises in loudness, relative to their surroundings
        var onset = [Double](repeating: 0, count: frames)
        for frame in 2..<frames {
            onset[frame] = max(0, low[frame] - low[frame - 2]) + max(0, all[frame] - all[frame - 2])
        }
        var running = 0.0
        let window = 100
        var level = [Double](repeating: 0, count: frames)
        for frame in 0..<frames {
            running += onset[frame]
            if frame >= window { running -= onset[frame - window] }
            level[max(0, frame - window / 2)] = running / Double(window)
        }
        for frame in 0..<frames { onset[frame] = max(0, onset[frame] - level[frame]) }
        let mean = onset.reduce(0, +) / Double(frames)
        let spread = (onset.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(frames)).squareRoot()
        guard spread > 1e-3 else { return [] }   // Silence or one long tone
        for frame in 0..<frames { onset[frame] /= spread }

        // Tempo: 60 to 180 beats a minute, leaning toward 120
        var period = 50, best = -Double.infinity
        for lag in 33...100 {
            var sum = 0.0
            for frame in lag..<frames { sum += onset[frame] * onset[frame - lag] }
            sum /= Double(frames - lag)
            let octaves = log2(Double(lag) / 50)
            let score = sum * exp(-0.5 * pow(octaves / 0.9, 2))
            if score > best { (best, period) = (score, lag) }
        }

        // Best chain of beats about one period apart
        var score = onset, from = [Int](repeating: -1, count: frames)
        let tightness = 100.0
        for frame in (period / 2)..<frames {
            var top = 0.0, source = -1
            for previous in max(0, frame - 2 * period)...(frame - period / 2) {
                let offset = log(Double(frame - previous) / Double(period))
                let value = score[previous] - tightness * offset * offset
                if value > top { (top, source) = (value, previous) }
            }
            score[frame] += top
            from[frame] = source
        }
        var frame = (max(0, frames - period)..<frames).max { score[$0] < score[$1] } ?? frames - 1
        var beats: [Double] = []
        while frame >= 0 {
            beats.append(Double(frame) * Double(hop) / rate)
            frame = from[frame]
        }
        return beats.reversed()
    }
}

/// Shortlists for "make a video for me". The app then scores the pictures themselves.
public enum SmartPicker {
    /// One group per slide, spread over the whole trip. Near-identical shots taken seconds apart count once.
    public static func groups(_ count: Int, from media: [PhotoPoint], perGroup: Int = 4) -> [[PhotoPoint]] {
        var distinct: [PhotoPoint] = []
        for point in media.sorted(by: { $0.timestamp < $1.timestamp }) {
            if let last = distinct.last, last.kind == point.kind, point.timestamp.timeIntervalSince(last.timestamp) < 8 {
                if point.isFavorite && !last.isFavorite { distinct[distinct.count - 1] = point }
                continue
            }
            distinct.append(point)
        }
        guard count > 0, !distinct.isEmpty else { return [] }
        let groups = min(count, distinct.count)
        return (0..<groups).map { index in
            let slice = Array(distinct[(index * distinct.count / groups)..<((index + 1) * distinct.count / groups)])
            let favorites = slice.filter(\.isFavorite)
            return (favorites.isEmpty ? slice : favorites).evenlySampled(perGroup)
        }
    }

    /// Slides that fit a video of this length, and how long each photo stays.
    public static func pace(seconds: Double) -> (slides: Int, photoSeconds: Double) {
        let main = max(4, seconds - VideoScript.titleSeconds - VideoScript.endingSeconds)
        let slides = max(3, Int((main / 1.8).rounded()))
        return (slides, main / Double(slides))
    }
}
