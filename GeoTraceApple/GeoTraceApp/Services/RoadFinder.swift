import MapKit
import Observation

/// Asks Apple Maps for the road or footpath between stops and remembers every answer.
@Observable
@MainActor
final class RoadFinder {
    private(set) var paths = RoadPaths()
    /// Set while roads are being looked up.
    private(set) var progress: (done: Int, total: Int)?

    @ObservationIgnored private var loading: Task<RoadPaths, Never>?
    /// Found but not yet shown; every update redraws the studios.
    @ObservationIgnored private var fresh: [(leg: RoadPaths.Leg, points: [RoadPaths.Place])] = []
    @ObservationIgnored private var lastUpdate = Date.distantPast
    @ObservationIgnored private var running: [RoadPaths.Leg: Task<Bool, Never>] = [:]
    /// Apple allows about 50 requests a minute.
    @ObservationIgnored private var pausedUntil = Date.distantPast

    private nonisolated static var fileURL: URL { URL.cachesDirectory.appendingPathComponent("roads.plist") }

    init() {
        loading = Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: Self.fileURL),
                  let saved = try? PropertyListDecoder().decode([String: Data].self, from: data) else { return RoadPaths() }
            return RoadPaths(packed: saved)
        }
    }

    /// Looks up the roads that aren't known yet. Stops early when cancelled, offline or out of time;
    /// what is still missing is asked for again next time.
    func find(_ legs: [RoadPaths.Leg], within seconds: Double = 3600) async {
        if let loading {
            let saved = await loading.value
            if self.loading != nil {
                self.loading = nil
                paths = saved
            }
        }
        var seen = Set<RoadPaths.Leg>()
        var waiting = legs.filter { !paths.knows($0) && seen.insert($0).inserted }[...]
        guard !waiting.isEmpty, !Task.isCancelled else { return }

        let deadline = Date().addingTimeInterval(seconds), total = waiting.count
        var done = 0, failures = 0, active = 0
        progress = (0, total)
        await withTaskGroup(of: Bool.self) { group in
            while true {
                while active < 3, failures < 3, !Task.isCancelled, Date() < deadline, let leg = waiting.popFirst() {
                    group.addTask { await self.lookUp(leg, until: deadline) }
                    active += 1
                }
                guard active > 0, let found = await group.next() else { break }
                active -= 1
                done += 1
                failures = found ? 0 : failures + 1
                progress = (done, total)
                if Date().timeIntervalSince(lastUpdate) > 1.5 { update() }
            }
        }
        progress = nil
        update()
        await save()
    }

    private func update() {
        guard !fresh.isEmpty else { return }
        var new = paths
        for item in fresh { new.add(item.points, for: item.leg) }
        fresh = []
        lastUpdate = Date()
        paths = new
    }

    private func save() async {
        let packed = paths.packed
        await Task.detached(priority: .utility) {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try? encoder.encode(packed).write(to: Self.fileURL, options: .atomic)
        }.value
    }

    /// - Returns: false when there was no answer.
    private func lookUp(_ leg: RoadPaths.Leg, until deadline: Date) async -> Bool {
        if paths.knows(leg) || fresh.contains(where: { $0.leg == leg }) { return true }
        if let task = running[leg] { return await task.value }
        let task = Task { await self.ask(for: leg, until: deadline) }
        running[leg] = task
        defer { running[leg] = nil }
        return await task.value
    }

    private func ask(for leg: RoadPaths.Leg, until deadline: Date) async -> Bool {
        // Footpaths first for walks; a road is the next best thing, and the other way round for short drives
        var kinds: [MKDirectionsTransportType] = leg.isWalk ? [.walking, .automobile] : [.automobile]
        if !leg.isWalk && leg.km < 15 { kinds.append(.walking) }
        for kind in kinds {
            var attempts = 0
            asking: while true {
                let pause = pausedUntil.timeIntervalSinceNow
                if pause > 0 {
                    guard pausedUntil < deadline else { return false }
                    try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                }
                let limit = min(20, deadline.timeIntervalSinceNow)
                guard limit > 0.5 else { return false }
                switch await DirectionsRequest.run(leg, by: kind, limit: limit) {
                case .road(let points, let km):
                    guard leg.accepts(roadKm: km) else { break asking }
                    fresh.append((leg, points))
                    return true
                case .none:
                    break asking
                case .tooMany:
                    attempts += 1
                    guard attempts < 6 else { return false }
                    pausedUntil = max(pausedUntil, Date().addingTimeInterval(15))
                case .noAnswer:
                    return false
                }
            }
        }
        fresh.append((leg, []))
        return true
    }
}

/// One request for directions that always ends, with an answer or at the time limit.
@MainActor
private final class DirectionsRequest {
    enum Answer {
        case road([RoadPaths.Place], km: Double)
        case none, tooMany, noAnswer
    }

    private let directions: MKDirections
    private var continuation: CheckedContinuation<Answer, Never>?

    private init(_ leg: RoadPaths.Leg, by kind: MKDirectionsTransportType) {
        func item(_ lat: Double, _ lon: Double) -> MKMapItem {
            MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon)))
        }
        let request = MKDirections.Request()
        request.source = item(leg.fromLat, leg.fromLon)
        request.destination = item(leg.toLat, leg.toLon)
        request.transportType = kind
        directions = MKDirections(request: request)
    }

    static func run(_ leg: RoadPaths.Leg, by kind: MKDirectionsTransportType, limit seconds: Double) async -> Answer {
        let request = DirectionsRequest(leg, by: kind)
        let timer = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { request.finish(.noAnswer) }
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { request.start($0) }
    }

    private func start(_ continuation: CheckedContinuation<Answer, Never>) {
        self.continuation = continuation
        directions.calculate { response, error in
            let answer = Self.answer(response, error)
            Task { @MainActor in self.finish(answer) }
        }
    }

    private nonisolated static func answer(_ response: MKDirections.Response?, _ error: Error?) -> Answer {
        if let route = response?.routes.first {
            let line = route.polyline
            var places = [CLLocationCoordinate2D](repeating: CLLocationCoordinate2D(), count: line.pointCount)
            line.getCoordinates(&places, range: NSRange(location: 0, length: line.pointCount))
            return .road(places.map { ($0.latitude, $0.longitude) }, km: route.distance / 1000)
        }
        switch (error as? MKError)?.code {
        case .directionsNotFound?, .placemarkNotFound?: return .none
        case .loadingThrottled?: return .tooMany
        default: return .noAnswer
        }
    }

    private func finish(_ answer: Answer) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: answer)
        if case .noAnswer = answer { directions.cancel() }
    }
}
