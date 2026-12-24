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
    }

    private struct Segment: Sendable {
        var start: Double
        var length: Double
        var stop: Int
        var isDwell: Bool
    }

    public static let endHoldSeconds = 1.0

    public let duration: Double
    private let segments: [Segment]
    private let lastStop: Int

    /// - Parameter dwellSeconds: stop index -> seconds its photo or clip stays on screen.
    public init(stopCount: Int, dwellSeconds: [Int: Double]) {
        let legs = max(0, stopCount - 1)
        let perLeg = legs == 0 ? 0 : min(14.0, max(3.0, Double(legs) * 0.9)) / Double(legs)
        var built: [Segment] = []
        var t = 0.0
        for stop in 0..<max(0, stopCount) {
            if let dwell = dwellSeconds[stop], dwell > 0 {
                built.append(Segment(start: t, length: dwell, stop: stop, isDwell: true))
                t += dwell
            }
            if stop < legs {
                built.append(Segment(start: t, length: perLeg, stop: stop, isDwell: false))
                t += perLeg
            }
        }
        segments = built
        lastStop = legs
        duration = max(3.0, t + Self.endHoldSeconds)
    }

    public func state(at time: Double) -> State {
        for s in segments where time < s.start + s.length {
            let local = max(0, time - s.start)
            return s.isDwell
                ? State(routePosition: Double(s.stop), showcaseStop: s.stop, showcaseTime: local)
                : State(routePosition: Double(s.stop) + local / s.length, showcaseStop: nil, showcaseTime: 0)
        }
        return State(routePosition: Double(lastStop), showcaseStop: nil, showcaseTime: 0)
    }
}

/// Picks which stops get a popup and what it shows.
public enum ShowcasePlan {
    public static let maxStops = 12
    public static let photoSeconds = 1.6
    public static let maxClipSeconds = 3.0

    /// Only iCloud items qualify: Android and Takeout imports are metadata without image bytes.
    public static func items(for trip: Trip, preferClips: Bool) -> [Int: PhotoPoint] {
        let candidates = trip.stops.enumerated().compactMap { index, stop -> (Int, PhotoPoint, Int)? in
            let media = stop.photoPoints.filter { $0.source == .iCloudPhotoKit }
            guard let fallback = media.first(where: \.isFavorite) ?? media.evenlySampled(3).dropFirst().first ?? media.first else {
                return nil
            }
            let clips = media.filter { $0.kind == .video }
            let clip = clips.first(where: \.isFavorite) ?? clips.first
            return (index, preferClips ? (clip ?? fallback) : fallback, media.count)
        }
        let busiest = candidates.sorted { ($0.2, $1.0) > ($1.2, $0.0) }.prefix(maxStops)
        return Dictionary(uniqueKeysWithValues: busiest.map { ($0.0, $0.1) })
    }

    public static func seconds(for point: PhotoPoint) -> Double {
        guard point.kind == .video, let length = point.durationSeconds, length > 0 else { return photoSeconds }
        return max(0.5, min(maxClipSeconds, length))
    }
}

// MARK: - Mode 2

public struct SlideshowTimeline: Sendable {
    public struct State: Sendable, Equatable {
        public var slide: Int
        public var slideTime: Double
        /// 0...1 within the current slide.
        public var slideProgress: Double
        /// The mini-map marker rests at the slide's location, then moves on to the next one.
        public var routePosition: Double
    }

    public let durations: [Double]
    public let duration: Double

    public init(durations: [Double]) {
        self.durations = durations.map { max(0.1, $0) }
        self.duration = self.durations.reduce(0, +)
    }

    public func state(at time: Double) -> State {
        var start = 0.0
        for (i, length) in durations.enumerated() {
            if time < start + length || i == durations.count - 1 {
                let local = min(length, max(0, time - start))
                let progress = local / length
                let moving = i == durations.count - 1 ? 0 : max(0, (progress - 0.4) / 0.6)
                return State(slide: i, slideTime: local, slideProgress: progress, routePosition: Double(i) + moving)
            }
            start += length
        }
        return State(slide: 0, slideTime: 0, slideProgress: 0, routePosition: 0)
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
