import Foundation

/// Everything that decides what a Mode 1 video shows and when. The preview and the exporter share one plan.
public struct JourneyPlan: Sendable {
    public enum Speed: String, CaseIterable, Identifiable, Codable, Sendable {
        case slow = "Slow", normal = "Normal", fast = "Fast"
        public var id: String { rawValue }
        var factor: Double { self == .slow ? 1.7 : (self == .fast ? 0.55 : 1) }
    }

    public struct Options: Hashable, Sendable {
        public var zoom: MapZoom = .auto
        /// Start of the only day to show; nil for the whole trip.
        public var day: Date?
        public var speed: Speed = .normal
        public var style: RouteAnimationStyle = .smartAuto
        public var provider: MapProvider = .auto
        public var showsPhotos = true
        public var prefersClips = true
        public var maxPhotoStops = 12
        /// For the automatic choice.
        public var photosPerStop = 1
        public var photoSeconds = ShowcasePlan.photoSeconds
        /// Photos the user chose; nil for the automatic choice.
        public var picks: Set<String>?
        /// Draws the route along roads and footpaths instead of straight lines.
        public var followsRoads = true
        public init() {}
    }

    public struct Popup: Sendable, Equatable {
        public let stop: Int
        public let point: PhotoPoint
        /// On the timeline of the plan.
        public let start: Double
        public let length: Double
        /// Whether another one precedes or follows at the same stop.
        public var hasPrevious = false
        public var hasNext = false
    }

    public let trip: Trip
    /// Photos and clips over the map, in the order they appear.
    public let popups: [Popup]
    public let timeline: JourneyTimeline
    /// Nil when the camera stays still over the whole trip.
    public let camera: CameraPath?
    /// Stretches whose roads this plan can use.
    public let roadLegs: [RoadPaths.Leg]
    public let roads: RoadPaths

    /// - Parameter roads: the roads known so far; the rest of the route is straight.
    public init(trip source: Trip, options: Options, roads known: RoadPaths = RoadPaths()) {
        var trip = source
        if let day = options.day { trip = trip.limited(to: day) }
        if trip.year != nil { trip = trip.condensed(maxStops: 40, keeping: options.showsPhotos ? options.picks ?? [] : []) }
        if let radius = options.zoom.stopRadiusKm { trip = trip.detailed(radiusKm: radius, maxStops: 80) }
        self.trip = trip

        let showcases = options.showsPhotos
            ? ShowcasePlan.items(for: trip, preferClips: options.prefersClips, maxStops: options.maxPhotoStops, perStop: options.photosPerStop, picks: options.picks) : [:]
        func seconds(_ point: PhotoPoint) -> Double { ShowcasePlan.seconds(for: point, photoSeconds: options.photoSeconds) }
        let dwell = showcases.mapValues { $0.map(seconds).reduce(0, +) }

        let places = trip.stops.map { (lat: $0.latitude, lon: $0.longitude) }
        let shown = ChinaCoordinateConverter.routeCoordinates(for: trip.stops, provider: options.provider)
            .map { (lat: $0.latitude, lon: $0.longitude) }
        let styles = RouteGeometry.legStyles(for: places, style: options.style)
        roads = options.followsRoads ? known : RoadPaths()
        roadLegs = options.followsRoads ? RoadPaths.legs(along: shown, styles: styles) : []
        if options.zoom == .wholeTrip {
            timeline = JourneyTimeline(stopCount: places.count, dwellSeconds: dwell, speedFactor: options.speed.factor)
            camera = nil
        } else {
            // Long legs get time to pull back and close in again; short walks tick along
            let kms = CameraPath.legKilometers(places)
            let spans = CameraPath.spansKm(legKilometers: kms, zoom: options.zoom)
            let bumps = kms.indices.map { CameraPath.bump(km: kms[$0], from: spans[$0], to: spans[$0 + 1]) }
            let timeline = JourneyTimeline(
                stopCount: places.count,
                dwellSeconds: dwell,
                legSeconds: bumps.map { (0.6 + 0.65 * $0) * options.speed.factor },
                easedLegs: bumps.map { $0 > 0.4 }
            )
            self.timeline = timeline
            camera = CameraPath(
                coordinates: shown,
                legStyles: styles,
                roads: roads,
                zoom: options.zoom,
                position: { timeline.state(at: $0).routePosition }
            )
        }

        var popups: [Popup] = []
        for (stop, points) in showcases.sorted(by: { $0.key < $1.key }) {
            var start = timeline.start(ofShowcase: stop) ?? 0
            for (index, point) in points.enumerated() {
                let length = seconds(point)
                popups.append(Popup(
                    stop: stop, point: point, start: start, length: length,
                    hasPrevious: index > 0, hasNext: index < points.count - 1
                ))
                start += length
            }
        }
        self.popups = popups
    }

    /// The popup on screen, if any.
    public func popupIndex(at time: Double) -> Int? {
        guard let index = lastPopup(startingBy: time), time < popups[index].start + popups[index].length else { return nil }
        return index
    }

    /// The popup on screen or the last one before `time`.
    public func lastPopup(startingBy time: Double) -> Int? {
        var low = 0, high = popups.count
        while low < high {
            let middle = (low + high) / 2
            if popups[middle].start <= time { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : low - 1
    }
}

public extension Trip {
    /// Calendar days that have photos.
    var days: [Date] {
        Set(stops.flatMap(\.photoPoints).map { Calendar.current.startOfDay(for: $0.timestamp) }).sorted()
    }

    /// Only the photos and stops of one calendar day.
    func limited(to day: Date) -> Trip {
        let start = Calendar.current.startOfDay(for: day)
        let kept = stops.compactMap { stop -> TripStop? in
            let points = stop.photoPoints.filter { Calendar.current.startOfDay(for: $0.timestamp) == start }
            return points.isEmpty ? nil : TripStop(refining: stop, points: points)
        }
        return kept.isEmpty ? self : with(stops: kept)
    }

    /// Splits stops into finer ones to trace a walk. The radius grows until the result fits `maxStops`.
    func detailed(radiusKm: Double, maxStops: Int) -> Trip {
        var radius = radiusKm
        while true {
            let fine = stops.flatMap { $0.split(radiusKm: radius) }
            if fine.count <= max(maxStops, stops.count) || radius > 30 { return with(stops: fine) }
            radius *= 1.5
        }
    }

    private func with(stops: [TripStop]) -> Trip {
        var copy = self
        copy.stops = stops
        copy.startDate = stops.first?.arrivalDate ?? startDate
        copy.endDate = stops.last?.departureDate ?? endDate
        return copy
    }
}

extension TripStop {
    init(refining stop: TripStop, points: [PhotoPoint]) {
        let n = Double(points.count)
        self.init(
            id: UUID(stableFrom: "fine:\(points[0].id)"),
            title: stop.title, countryCode: stop.countryCode, countryName: stop.countryName,
            latitude: points.map(\.latitude).reduce(0, +) / n,
            longitude: points.map(\.longitude).reduce(0, +) / n,
            arrivalDate: points[0].timestamp, departureDate: points[points.count - 1].timestamp,
            photoPoints: points
        )
    }

    func split(radiusKm: Double) -> [TripStop] {
        guard var anchor = photoPoints.first else { return [self] }
        var groups: [[PhotoPoint]] = [[]]
        for point in photoPoints {
            let km = TripClusterer.distanceKm(
                lat1: anchor.latitude, lon1: anchor.longitude, lat2: point.latitude, lon2: point.longitude
            )
            if km > radiusKm {
                groups.append([])
                anchor = point
            }
            groups[groups.count - 1].append(point)
        }
        return groups.map { TripStop(refining: self, points: $0) }
    }
}
