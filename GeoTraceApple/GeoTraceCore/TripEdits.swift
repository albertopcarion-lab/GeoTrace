import Foundation

/// What the user changed about their trips. Everything is tied to moments and photos rather than trips,
/// so edits survive a new sync, a moved home zone or a change of place-name language.
public struct TripEdits: Codable, Equatable, Sendable {
    public struct Name: Codable, Equatable, Sendable {
        public var date: Date
        public var text: String
    }

    public struct Join: Codable, Equatable, Sendable {
        public var from: Date
        public var to: Date
    }

    public var names: [Name] = []
    /// Start of each hidden trip.
    public var hidden: [Date] = []
    /// Photo ids chosen as covers.
    public var covers: [String] = []
    /// A new trip starts at each of these photos.
    public var breaks: [Date] = []
    /// No trip ends inside these spans.
    public var joins: [Join] = []

    public init() {}

    // MARK: Changes

    /// An empty name goes back to the automatic one.
    public mutating func rename(_ trip: Trip, to text: String) {
        names.removeAll { trip.span.contains($0.date) }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { names.append(Name(date: trip.startDate, text: text)) }
    }

    public mutating func setHidden(_ isHidden: Bool, _ trip: Trip) {
        hidden.removeAll { trip.span.contains($0) }
        if isHidden { hidden.append(trip.startDate) }
    }

    public mutating func setCover(_ photoID: String, of trip: Trip) {
        let ids = Set(trip.stops.flatMap(\.photoPoints).map(\.id))
        covers.removeAll(where: ids.contains)
        covers.append(photoID)
    }

    /// Joins two trips, along with anything that lies between them.
    public mutating func merge(_ a: Trip, _ b: Trip) {
        let (first, second) = a.startDate <= b.startDate ? (a, b) : (b, a)
        let gap = first.endDate...max(first.endDate, second.startDate)
        breaks.removeAll { gap.contains($0) }
        joins.append(Join(from: gap.lowerBound, to: gap.upperBound))
        hidden.removeAll { (first.startDate...max(first.startDate, second.endDate)).contains($0) }
    }

    /// Starts a new trip at the photo taken at `date`.
    public mutating func split(at date: Date) {
        if !breaks.contains(date) { breaks.append(date) }
    }

    // MARK: Use

    /// True or false when the user decided whether a trip ends between two photos; nil when they didn't.
    func endsTrip(between a: Date, and b: Date) -> Bool? {
        if breaks.contains(where: { a < $0 && $0 <= b }) { return true }
        if joins.contains(where: { $0.from <= a && b <= $0.to }) { return false }
        return nil
    }

    /// Applies names, covers and hiding.
    public func applied(to trips: [Trip]) -> [Trip] {
        let covers = Set(covers)
        return trips.map { trip in
            var copy = trip
            copy.customName = names.filter { trip.span.contains($0.date) }.min { $0.date < $1.date }?.text
            copy.isHidden = hidden.contains(where: trip.span.contains)
            copy.coverID = covers.isEmpty ? nil : trip.stops.lazy.flatMap(\.photoPoints).first { covers.contains($0.id) }?.id
            copy.refreshTitle()
            return copy
        }
    }
}

// MARK: - Names

public extension Trip {
    var span: ClosedRange<Date> { startDate...max(startDate, endDate) }

    /// Calendar days from the first photo to the last, counting both.
    var dayCount: Int {
        if let year { return year.days }   // Days away, not first to last
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: startDate), to: calendar.startOfDay(for: endDate)
        ).day ?? 0
        return max(1, days + 1)
    }

    /// Countries in the order visited, e.g. "France & Italy" or "Japan, Korea & 2 more".
    var countryText: String {
        var names: [String] = []
        for name in stops.compactMap(\.countryName) where !names.contains(name) { names.append(name) }
        switch names.count {
        case 0, 1: return names.first ?? ""
        case 2: return "\(names[0]) & \(names[1])"
        case 3: return "\(names[0]), \(names[1]) & \(names[2])"
        default: return "\(names[0]), \(names[1]) & \(names.count - 2) more"
        }
    }

    /// Cities by number of photos, busiest first. Airports and quick stopovers end up last.
    var cityNames: [String] {
        var counts: [String: Int] = [:], order: [String] = []
        for stop in stops where stop.isNamed && stop.title != stop.countryName {
            if counts[stop.title] == nil { order.append(stop.title) }
            counts[stop.title, default: 0] += stop.photoPoints.count
        }
        return order.enumerated()
            .sorted { (counts[$0.element] ?? 0, -$0.offset) > (counts[$1.element] ?? 0, -$1.offset) }
            .map(\.element)
    }

    /// The three busiest cities in the order visited, e.g. "Tokyo, Kyoto, Osaka +4".
    var cityText: String {
        let all = cityNames
        let top = Set(all.prefix(3))
        var shown: [String] = []
        for stop in stops where top.contains(stop.title) && !shown.contains(stop.title) { shown.append(stop.title) }
        let more = all.count - shown.count
        return shown.joined(separator: ", ") + (more > 0 ? " +\(more)" : "")
    }

    /// Short name: the user's own, or the countries.
    var headline: String {
        if let customName { return customName }
        if let year { return "\(year.number) in Review" }
        if !countryText.isEmpty { return countryText }
        if !cityText.isEmpty { return cityText }
        return "Trip in \(startDate.formatted(.dateTime.month(.wide).year()))"
    }

    mutating func refreshTitle() {
        countries = Array(Set(stops.compactMap { $0.countryName ?? $0.countryCode })).sorted()
        if customName != nil || year != nil || countryText.isEmpty || cityText.isEmpty {
            title = headline
        } else {
            title = "\(countryText) · \(cityText)"
        }
    }

    /// Photo for the trip list: the user's choice, else a favorite, else one from the busiest place.
    var cover: PhotoPoint? {
        let media = stops.lazy.flatMap(\.photoPoints).filter { $0.source == .iCloudPhotoKit }
        if let coverID, let chosen = media.first(where: { $0.id == coverID }) { return chosen }
        if let favorite = media.first(where: { $0.isFavorite && $0.kind == .photo }) { return favorite }
        let busiest = stops
            .map { $0.photoPoints.filter { $0.source == .iCloudPhotoKit } }
            .max { $0.count < $1.count } ?? []
        let photos = busiest.filter { $0.kind == .photo }
        let choices = photos.isEmpty ? busiest : photos
        return choices.isEmpty ? nil : choices[choices.count / 2]
    }

    /// True when every word of the search appears in the trip's names, places, months or years.
    func matches(_ search: String) -> Bool {
        let words = search.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return true }
        var text = Set(stops.flatMap { [$0.title, $0.countryName ?? ""] })
        text.formUnion([title, customName ?? ""] + countries)
        for date in [startDate, endDate] { text.insert(date.formatted(.dateTime.year().month(.wide))) }
        return words.allSatisfy { word in
            text.contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}

public struct TripYear: Identifiable, Sendable {
    public let id: Int
    public let trips: [Trip]

    /// Newest year first, keeping the order of the trips inside each.
    public static func groups(_ trips: [Trip]) -> [TripYear] {
        Dictionary(grouping: trips) { Calendar.current.component(.year, from: $0.startDate) }
            .map { TripYear(id: $0.key, trips: $0.value) }
            .sorted { $0.id > $1.id }
    }
}
