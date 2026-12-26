import Foundation

/// The part of a video clip the user wants to see, in seconds.
public struct ClipTrim: Codable, Hashable, Sendable {
    public private(set) var start: Double
    public private(set) var length: Double

    public static let shortest = 0.5
    public static let longest = 60.0

    /// Kept inside the clip.
    public init(start: Double, length: Double, clipLength: Double) {
        let clip = max(0, clipLength)
        self.length = max(min(Self.shortest, clip), min(length, Self.longest, clip))
        self.start = max(0, min(start, clip - self.length))
    }

    public var end: Double { start + length }

    /// Drags the beginning; the end stays.
    public func movingStart(to time: Double, clipLength: Double) -> ClipTrim {
        let new = max(0, end - Self.longest, min(time, end - Self.shortest))
        return ClipTrim(start: new, length: end - new, clipLength: clipLength)
    }

    /// Drags the end; the beginning stays.
    public func movingEnd(to time: Double, clipLength: Double) -> ClipTrim {
        let new = min(clipLength, start + Self.longest, max(time, start + Self.shortest))
        return ClipTrim(start: start, length: new - start, clipLength: clipLength)
    }

    /// Drags the whole window.
    public func moving(to time: Double, clipLength: Double) -> ClipTrim {
        ClipTrim(start: time, length: length, clipLength: clipLength)
    }
}

/// Where to start inside a clip that is longer than its slot.
public enum ClipWindow {
    /// The part the user chose, otherwise the middle section.
    /// - Parameter slot: how long the clip is shown; music can make it differ a little from the chosen length.
    public static func start(clipLength: Double, slot: Double, trim: ClipTrim? = nil) -> Double {
        let latest = max(0, clipLength - slot)
        return trim.map { min($0.start, latest) } ?? latest / 2
    }
}

public extension Trip {
    /// The same trip with the user's cuts noted on its clips.
    func trimmed(by trims: [String: ClipTrim]) -> Trip {
        guard !trims.isEmpty else { return self }
        var copy = self
        for i in copy.stops.indices where copy.stops[i].photoPoints.contains(where: { trims[$0.id] != nil }) {
            copy.stops[i].photoPoints = copy.stops[i].photoPoints.map {
                var point = $0
                point.trim = trims[$0.id]
                return point
            }
        }
        return copy
    }
}
