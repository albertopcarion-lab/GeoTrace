import Foundation

/// Timing shared by the live previews and the MP4 exporter, so both show the same moment.

// MARK: - Mode 1

/// Travels stop to stop, pausing at stops that have a photo or clip to showcase.
public struct JourneyTimeline: Sendable {
    public struct State: Sendable, Equatable {
        /// 0 at the first stop, 1 at the second, 1.5 halfway from the second to the third...
        public var routePosition: Double
        /// Stop whose photo or clip is on screen, if any.
        public var showcaseStop: Int?
        /// Seconds since that showcase appeared.
        public var showcaseTime: Double
        /// Cycles walked on the current leg, for `WalkingFigure`.
        public var stride = 0.0
    }

    private struct Segment: Sendable {
        var start: Double
        var length: Double
        var stop: Int
        var isDwell: Bool
        var isEased = false
    }

    public static let endHoldSeconds = 1.0

    public let duration: Double
    private let segments: [Segment]
    private let lastStop: Int

    /// - Parameters:
    ///   - dwellSeconds: stop index -> seconds its photo or clip stays on screen.
    ///   - legSeconds: travel time per leg; nil spreads a fixed total evenly.
    ///   - easedLegs: legs that start and end gently, for a camera that zooms along the way.
    public init(
        stopCount: Int, dwellSeconds: [Int: Double], speedFactor: Double = 1,
        legSeconds: [Double]? = nil, easedLegs: [Bool] = []
    ) {
        let legs = max(0, stopCount - 1)
        let perLeg = legs == 0 ? 0 : min(14.0, max(3.0, Double(legs) * 0.9)) / Double(legs) * speedFactor
        var built: [Segment] = []
        var t = 0.0
        for stop in 0..<max(0, stopCount) {
            if let dwell = dwellSeconds[stop], dwell > 0 {
                built.append(Segment(start: t, length: dwell, stop: stop, isDwell: true))
                t += dwell
            }
            if stop < legs {
                let length = legSeconds?[stop] ?? perLeg
                let isEased = easedLegs.indices.contains(stop) && easedLegs[stop]
                built.append(Segment(start: t, length: length, stop: stop, isDwell: false, isEased: isEased))
                t += length
            }
        }
        segments = built
        lastStop = legs
        duration = max(3.0, t + Self.endHoldSeconds)
    }

    public func start(ofShowcase stop: Int) -> Double? { segments.first { $0.isDwell && $0.stop == stop }?.start }

    public func state(at time: Double) -> State {
        for s in segments where time < s.start + s.length {
            let local = max(0, time - s.start)
            let fraction = s.isEased ? RouteGeometry.ease(local / s.length) : local / s.length
            let stride = local / s.length * WalkingFigure.cycles(in: s.length)
            return s.isDwell
                ? State(routePosition: Double(s.stop), showcaseStop: s.stop, showcaseTime: local)
                : State(routePosition: Double(s.stop) + fraction, showcaseStop: nil, showcaseTime: 0, stride: stride)
        }
        return State(routePosition: Double(lastStop), showcaseStop: nil, showcaseTime: 0)
    }
}

/// Picks what is shown at each stop of a map video.
public enum ShowcasePlan {
    public static let maxStops = 12
    public static let photoSeconds = 1.6
    public static let maxClipSeconds = 3.0

    /// Only iCloud items qualify: Android and Takeout imports are metadata without image bytes.
    /// - Parameters:
    ///   - perStop: how many to choose for each of the busiest stops.
    ///   - picks: the user's own choice. Every one of them is shown and the other settings don't apply.
    /// - Returns: stop index -> photos and clips in the order taken.
    public static func items(
        for trip: Trip, preferClips: Bool, maxStops: Int = maxStops, perStop: Int = 1, picks: Set<String>? = nil
    ) -> [Int: [PhotoPoint]] {
        var result: [Int: [PhotoPoint]] = [:]
        if let picks {
            for (index, stop) in trip.stops.enumerated() {
                let chosen = stop.photoPoints.filter { $0.source == .iCloudPhotoKit && picks.contains($0.id) }
                if !chosen.isEmpty { result[index] = chosen.sorted { $0.timestamp < $1.timestamp } }
            }
            return result
        }

        var sizes: [(stop: Int, count: Int)] = []
        for (index, stop) in trip.stops.enumerated() {
            let media = stop.photoPoints.filter { $0.source == .iCloudPhotoKit }
            guard let main = main(of: media, preferClips: preferClips) else { continue }
            var chosen = Set([main.id])
            if perStop > 1 {
                let others = media.filter { $0.id != main.id }
                chosen.formUnion(SlidePicker.pick(perStop - 1, from: others))
            }
            result[index] = media.filter { chosen.contains($0.id) }.sorted { $0.timestamp < $1.timestamp }
            sizes.append((index, media.count))
        }
        let busiest = Set(sizes.sorted { ($0.count, $1.stop) > ($1.count, $0.stop) }.prefix(maxStops).map(\.stop))
        return result.filter { busiest.contains($0.key) }
    }

    /// A favorite if there is one, otherwise from the middle of the visit.
    private static func main(of media: [PhotoPoint], preferClips: Bool) -> PhotoPoint? {
        if preferClips {
            let clips = media.filter { $0.kind == .video }
            if let clip = clips.first(where: \.isFavorite) ?? clips.first { return clip }
        }
        return media.first(where: \.isFavorite) ?? media.evenlySampled(3).dropFirst().first ?? media.first
    }

    public static func seconds(for point: PhotoPoint, photoSeconds: Double = photoSeconds) -> Double {
        guard point.kind == .video, let length = point.durationSeconds, length > 0 else { return photoSeconds }
        return max(0.5, min(max(maxClipSeconds, photoSeconds), length))
    }
}

// MARK: - Mode 2

public struct SlideshowTimeline: Sendable {
    public struct Transition: Sendable, Equatable {
        public var from: Int
        public var to: Int
        /// 0...1
        public var progress: Double
    }

    public struct State: Sendable, Equatable {
        public var slide: Int
        public var slideTime: Double
        /// 0...1 within the current slide.
        public var slideProgress: Double
        /// The mini-map marker rests at the slide's location, then moves on to the next one.
        public var routePosition: Double
        /// Cycles walked on the way to the next slide, for `WalkingFigure`.
        public var stride = 0.0
        /// Set while two slides are on screen together.
        public var transition: Transition?
    }

    public let durations: [Double]
    public let duration: Double
    private let starts: [Double]
    private let transitionSeconds: Double

    /// - Parameter transitionSeconds: centered on each cut, so it never changes the total length.
    public init(durations: [Double], transitionSeconds: Double = 0) {
        let lengths = durations.map { max(0.1, $0) }
        var starts: [Double] = []
        var total = 0.0
        for length in lengths {
            starts.append(total)
            total += length
        }
        self.durations = lengths
        self.starts = starts
        self.duration = total
        self.transitionSeconds = transitionSeconds
    }

    /// Start time of a slide.
    public func start(of slide: Int) -> Double {
        starts.indices.contains(slide) ? starts[slide] : 0
    }

    public func state(at time: Double) -> State {
        guard !durations.isEmpty else {
            return State(slide: 0, slideTime: 0, slideProgress: 0, routePosition: 0)
        }
        // Binary search: slideshows can have hundreds of slides, sampled every frame
        var low = 0, high = durations.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= time { low = middle } else { high = middle - 1 }
        }
        let last = durations.count - 1
        let length = durations[low]
        let local = min(length, max(0, time - starts[low]))
        let progress = local / length
        let travel = low == last ? 0 : max(0, (progress - 0.3) / 0.7)
        let moving = RouteGeometry.ease(travel)

        var state = State(slide: low, slideTime: local, slideProgress: progress, routePosition: Double(low) + moving)
        state.stride = travel * travel * (3 - 2 * travel) * WalkingFigure.cycles(in: length * 0.7)
        if low < last, let t = transition(from: low, at: time) {
            state.transition = t
        } else if low > 0, let t = transition(from: low - 1, at: time) {
            state.transition = t
        }
        return state
    }

    private func transition(from slide: Int, at time: Double) -> Transition? {
        // Leave part of short slides undisturbed
        let length = min(transitionSeconds, 0.8 * min(durations[slide], durations[slide + 1]))
        guard length > 0 else { return nil }
        let progress = (time - (starts[slide + 1] - length / 2)) / length
        guard progress > 0, progress < 1 else { return nil }
        return Transition(from: slide, to: slide + 1, progress: progress)
    }

    public static func seconds(for point: PhotoPoint, photoSeconds: Double, maxClipSeconds: Double) -> Double {
        guard point.kind == .video, let length = point.durationSeconds, length > 0 else { return photoSeconds }
        return max(0.5, min(maxClipSeconds, length))
    }
}

/// Where to start inside a clip that is longer than its slot: the middle section.
public enum ClipWindow {
    public static func start(clipLength: Double, slot: Double) -> Double {
        max(0, (clipLength - slot) / 2)
    }
}

/// Automatic choice of slides: favorites first, then an even spread over the trip.
public enum SlidePicker {
    public static func pick(_ count: Int, from media: [PhotoPoint]) -> Set<String> {
        let favorites = media.filter(\.isFavorite)
        var chosen = favorites.evenlySampled(count)
        if chosen.count < count {
            chosen += media.filter { !$0.isFavorite }.evenlySampled(count - chosen.count)
        }
        return Set(chosen.map(\.id))
    }
}
