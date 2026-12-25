import Foundation

/// Title card, ending card and captions. Shared by both studios.
public struct VideoExtras: Codable, Hashable, Sendable {
    public enum Captions: String, CaseIterable, Identifiable, Codable, Sendable {
        case off = "Off", place = "Place", placeAndDate = "Place & Date"
        public var id: String { rawValue }
    }

    public enum CaptionPosition: String, CaseIterable, Identifiable, Codable, Sendable {
        case top = "Top", bottom = "Bottom"
        public var id: String { rawValue }
    }

    public var showsTitle = true
    public var showsEnding = true
    public var captions: Captions = .placeAndDate
    public var captionPosition: CaptionPosition = .top

    public init() {}
}

/// Where the title, the video itself and the ending fall.
public struct VideoScript: Equatable, Sendable {
    public enum Card: Sendable { case title, ending }

    public static let titleSeconds = 3.0
    public static let endingSeconds = 4.0
    static let fade = 0.5

    public let intro: Double
    public let main: Double
    public let outro: Double
    public var duration: Double { intro + main + outro }

    public init(main: Double, intro: Double, outro: Double) {
        self.main = main
        self.intro = intro
        self.outro = outro
    }

    /// Time within the video proper; it waits on its first and last moment while a card is up.
    public func mainTime(_ time: Double) -> Double { min(main, max(0, time - intro)) }

    /// Card on screen. The title is there from the first frame, which apps use as the video's cover.
    public func card(at time: Double) -> (card: Card, seconds: Double, alpha: Double)? {
        if time < intro { return (.title, time, min(1, (intro - time) / Self.fade)) }
        let ending = time - intro - main
        if outro > 0, ending > 0 { return (.ending, ending, min(1, ending / Self.fade)) }
        return nil
    }
}

/// Text that names the place on screen, fading between places.
public struct CaptionTrack: Equatable, Sendable {
    public struct Caption: Equatable, Sendable {
        public var title: String
        public var subtitle: String
        public var isEmpty: Bool { title.isEmpty && subtitle.isEmpty }
    }

    struct Segment: Equatable, Sendable {
        var start: Double
        var end: Double
        var caption: Caption
    }

    static let fade = 0.25
    let segments: [Segment]

    /// - Parameter items: start time and caption, in order. Equal neighbors become one.
    public init(_ items: [(start: Double, caption: Caption)], duration: Double) {
        var built: [Segment] = []
        for (index, item) in items.enumerated() {
            let end = index + 1 < items.count ? items[index + 1].start : duration
            if let last = built.last, last.caption == item.caption {
                built[built.count - 1].end = end
            } else {
                built.append(Segment(start: item.start, end: end, caption: item.caption))
            }
        }
        segments = built
    }

    public func state(at time: Double) -> (caption: Caption, alpha: Double)? {
        // Binary search: slideshows can have hundreds of captions
        var low = 0, high = segments.count
        while low < high {
            let middle = (low + high) / 2
            if segments[middle].start <= time { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return nil }
        let segment = segments[low - 1]
        guard !segment.caption.isEmpty else { return nil }
        // Very quick captions would only flicker
        let fade = min(Self.fade, (segment.end - segment.start) / 4)
        guard fade > 0 else { return (segment.caption, 1) }
        let fadesIn = segments.first != segment, fadesOut = segments.last != segment
        let rise = fadesIn ? (time - segment.start) / fade : 1
        let fall = fadesOut ? (segment.end - time) / fade : 1
        return (segment.caption, max(0, min(1, rise, fall)))
    }

    public static func caption(place: String?, country: String?, date: Date, style: VideoExtras.Captions) -> Caption {
        let name = place.flatMap { $0.isEmpty ? nil : $0 } ?? country ?? ""
        return Caption(
            title: style == .off ? "" : name,
            subtitle: style == .placeAndDate ? date.formatted(.dateTime.year().month(.abbreviated).day()) : ""
        )
    }

    /// Captions for a slideshow, naming the trip stop each slide belongs to.
    public static func slideshow(
        _ slides: [PhotoPoint], in trip: Trip, timeline: SlideshowTimeline, style: VideoExtras.Captions
    ) -> CaptionTrack? {
        guard style != .off, !slides.isEmpty else { return nil }
        var stops: [String: Int] = [:]
        for (index, stop) in trip.stops.enumerated() { for point in stop.photoPoints { stops[point.id] = index } }
        let items = slides.enumerated().map { index, slide -> (start: Double, caption: Caption) in
            let stop = stops[slide.id].map { trip.stops[$0] }
            return (timeline.start(of: index), caption(place: stop?.title, country: stop?.countryName, date: slide.timestamp, style: style))
        }
        return CaptionTrack(items, duration: timeline.duration)
    }

    /// Captions for a map video, changing halfway between stops.
    public static func journey(_ plan: JourneyPlan, style: VideoExtras.Captions) -> CaptionTrack? {
        guard style != .off, !plan.trip.stops.isEmpty else { return nil }
        var items: [(start: Double, caption: Caption)] = []
        var shown = -1
        let step = 1.0 / 30
        for tick in 0...Int(plan.timeline.duration / step) {
            let time = Double(tick) * step
            let index = min(plan.trip.stops.count - 1, Int(plan.timeline.state(at: time).routePosition.rounded()))
            guard index != shown else { continue }
            shown = index
            let stop = plan.trip.stops[index]
            items.append((time, caption(place: stop.title, country: stop.countryName, date: stop.arrivalDate, style: style)))
        }
        return CaptionTrack(items, duration: plan.timeline.duration)
    }
}

/// Numbers for the ending card.
public struct TripStats: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public var value: String
        public var label: String
    }

    public let items: [Item]
    /// Countries to color on a world map; only for a year in review.
    public let countryCodes: [String]?

    public init(_ trip: Trip) {
        func item(_ count: Int, _ one: String, _ many: String) -> Item? {
            count > 0 ? Item(value: count.formatted(), label: count == 1 ? one : many) : nil
        }
        let countries = Set(trip.stops.compactMap { $0.countryName ?? $0.countryCode }).count
        let places = trip.cityNames.count
        items = [
            trip.year.flatMap { item($0.tripCount, "trip", "trips") },
            item(trip.year?.days ?? trip.dayCount, "day", "days"),
            countries > 1 || trip.year != nil ? item(countries, "country or region", "countries & regions") : nil,
            item(places, "city", "cities"),
            item(Int(trip.totalDistanceKm.rounded()), "km", "km"),
            item(trip.mediaCount, "memory", "memories")
        ].compactMap { $0 }
        if trip.year == nil {
            countryCodes = nil
        } else {
            var codes: [String] = []
            for code in trip.stops.compactMap(\.countryCode) where !codes.contains(code) { codes.append(code) }
            countryCodes = codes
        }
    }
}

/// Everything drawn over a video, for one moment to be asked at a time.
public struct VideoOverlays: Sendable {
    public let script: VideoScript
    public let title: String
    public let subtitle: String
    public let stats: TripStats
    public let captions: CaptionTrack?
    public let captionPosition: VideoExtras.CaptionPosition
    public let color: RGBAColor

    /// - Parameter beats: when set, the title gives way on a beat.
    public init(
        trip: Trip, main: Double, extras: VideoExtras, title: String, captions: CaptionTrack?,
        color: RGBAColor, beats: BeatGrid? = nil
    ) {
        script = VideoScript(
            main: main,
            intro: extras.showsTitle ? Self.intro(beats) : 0,
            outro: extras.showsEnding ? VideoScript.endingSeconds : 0
        )
        let typed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = typed.isEmpty ? trip.headline : typed
        subtitle = trip.dateText
        stats = TripStats(trip)
        self.captions = captions
        captionPosition = extras.captionPosition
        self.color = color
    }

    /// Length of the title card, moved to a beat where there is one.
    public static func intro(_ beats: BeatGrid?) -> Double {
        beats?.nearest(to: VideoScript.titleSeconds, within: 1) ?? VideoScript.titleSeconds
    }
}

// MARK: - Year in review

public extension Trip {
    struct Year: Codable, Hashable, Sendable {
        public var number: Int
        public var tripCount: Int
        public var days: Int
    }

    /// "Dec 19 – 22, 2026"
    var dateText: String {
        let formatter = DateIntervalFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: startDate, to: endDate)
    }

    /// All trips of one year as a single journey.
    init?(year: TripYear) {
        let trips = year.trips.sorted { $0.startDate < $1.startDate }
        guard let first = trips.first, let last = trips.last else { return nil }
        self.init(
            id: UUID(stableFrom: "year:\(year.id)"), title: "", startDate: first.startDate, endDate: last.endDate,
            countries: [], stops: trips.flatMap(\.stops), totalDistanceKm: trips.map(\.totalDistanceKm).reduce(0, +)
        )
        self.year = Year(number: year.id, tripCount: trips.count, days: trips.map(\.dayCount).reduce(0, +))
        refreshTitle()
    }

    /// Only the stops with the most photos, still in order, so a whole year fits a short video.
    /// - Parameter picks: photos whose stops always stay.
    func condensed(maxStops: Int, keeping picks: Set<String> = []) -> Trip {
        guard stops.count > maxStops else { return self }
        let picked = picks.isEmpty ? [] : Set(stops.indices.filter { stops[$0].photoPoints.contains { picks.contains($0.id) } })
        let kept = Set(stops.indices.sorted {
            (stops[$0].photoPoints.count, $1) > (stops[$1].photoPoints.count, $0)
        }.prefix(maxStops))
        var copy = self
        copy.stops = stops.indices.filter { kept.contains($0) || picked.contains($0) }.map { stops[$0] }
        return copy
    }
}
