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
        public init() {}
    }

    public let trip: Trip
    public let showcases: [Int: PhotoPoint]
    public let timeline: JourneyTimeline
    /// Nil when the camera stays still over the whole trip.
    public let camera: CameraPath?

    public init(trip source: Trip, options: Options) {
        var trip = source
        if let day = options.day { trip = trip.limited(to: day) }
        if trip.year != nil { trip = trip.condensed(maxStops: 40) }
        if let radius = options.zoom.stopRadiusKm { trip = trip.detailed(radiusKm: radius, maxStops: 80) }
        self.trip = trip

        let showcases = options.showsPhotos
            ? ShowcasePlan.items(for: trip, preferClips: options.prefersClips, maxStops: options.maxPhotoStops) : [:]
        self.showcases = showcases
        let dwell = showcases.mapValues(ShowcasePlan.seconds(for:))

        let places = trip.stops.map { (lat: $0.latitude, lon: $0.longitude) }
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
            let shown = ChinaCoordinateConverter.routeCoordinates(for: trip.stops, provider: options.provider)
            camera = CameraPath(
                coordinates: shown.map { ($0.latitude, $0.longitude) },
                legStyles: RouteGeometry.legStyles(for: places, style: options.style),
                zoom: options.zoom,
                position: { timeline.state(at: $0).routePosition }
            )
        }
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
