import Foundation

/// Filters out Home Zone geotags, deduplicates multi-device points (iCloud + S23U),
/// and clusters travel history into Trips and Stops.
public struct TripClusterer: Sendable {
    public struct Options: Sendable {
        /// Gap in hours between consecutive travel photos that starts a new trip.
        public var newTripGapHours: Double = 48.0
        /// Radius in km within which consecutive photos belong to the same TripStop.
        public var stopClusterRadiusKm: Double = 15.0
        /// Minimum photos required to form a valid trip (reduces single stray GPS spikes).
        public var minPointsPerTrip: Int = 2

        public init(
            newTripGapHours: Double = 48.0,
            stopClusterRadiusKm: Double = 15.0,
            minPointsPerTrip: Int = 2
        ) {
            self.newTripGapHours = newTripGapHours
            self.stopClusterRadiusKm = stopClusterRadiusKm
            self.minPointsPerTrip = minPointsPerTrip
        }
    }

    public let options: Options

    public init(options: Options = Options()) {
        self.options = options
    }

    /// Haversine distance in kilometers between two WGS-84 coordinates.
    public static func distanceKm(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let r = 6371.0
        let dLat = (lat2 - lat1) * .pi / 180.0
        let dLon = (lon2 - lon1) * .pi / 180.0
        let a = sin(dLat / 2) * sin(dLat / 2) +
            cos(lat1 * .pi / 180.0) * cos(lat2 * .pi / 180.0) *
            sin(dLon / 2) * sin(dLon / 2)
        let c = 2 * atan2(sqrt(a), sqrt(1 - a))
        return r * c
    }

    /// Merges iCloud and external (S23U / Google Takeout) points, removing duplicates
    /// taken within 3 seconds and 50 meters of an existing iCloud point.
    public func deduplicate(_ points: [PhotoPoint]) -> [PhotoPoint] {
        let sorted = points.sorted {
            if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
            // Prefer iCloud PhotoKit over external imports when timestamps collide
            return $0.source == .iCloudPhotoKit && $1.source != .iCloudPhotoKit
        }

        var result: [PhotoPoint] = []
        result.reserveCapacity(sorted.count)

        for point in sorted {
            if let last = result.last {
                let dt = abs(point.timestamp.timeIntervalSince(last.timestamp))
                if dt <= 3.0 {
                    let dist = Self.distanceKm(
                        lat1: last.latitude, lon1: last.longitude,
                        lat2: point.latitude, lon2: point.longitude
                    )
                    if dist <= 0.05 { continue }
                }
            }
            result.append(point)
        }
        return result
    }

    /// Removes any points falling inside enabled HomeZones.
    public func excludeHomeZones(from points: [PhotoPoint], homeZones: [HomeZone]) -> [PhotoPoint] {
        let activeHomes = homeZones.filter(\.isEnabled)
        guard !activeHomes.isEmpty else { return points }

        return points.filter { point in
            !activeHomes.contains { home in
                Self.distanceKm(
                    lat1: point.latitude, lon1: point.longitude,
                    lat2: home.latitude, lon2: home.longitude
                ) <= home.radiusKm
            }
        }
    }

    /// Full pipeline: deduplicate -> exclude Home Zones -> cluster into Trips & Stops.
    public func buildTrips(
        from rawPoints: [PhotoPoint],
        homeZones: [HomeZone],
        dateRange: ClosedRange<Date>? = nil,
        allowedCountries: Set<String>? = nil
    ) -> [Trip] {
        var filtered = deduplicate(rawPoints)
        filtered = excludeHomeZones(from: filtered, homeZones: homeZones)

        if let dateRange {
            filtered = filtered.filter { dateRange.contains($0.timestamp) }
        }
        if let allowedCountries, !allowedCountries.isEmpty {
            filtered = filtered.filter { point in
                guard let name = point.countryName ?? point.countryCode else { return false }
                return allowedCountries.contains(name)
            }
        }

        guard !filtered.isEmpty else { return [] }

        // Split into trip buckets by time gap
        var buckets: [[PhotoPoint]] = []
        var current: [PhotoPoint] = [filtered[0]]
        let gapSeconds = options.newTripGapHours * 3600.0

        for point in filtered.dropFirst() {
            if let prev = current.last,
               point.timestamp.timeIntervalSince(prev.timestamp) > gapSeconds {
                if current.count >= options.minPointsPerTrip {
                    buckets.append(current)
                }
                current = [point]
            } else {
                current.append(point)
            }
        }
        if current.count >= options.minPointsPerTrip {
            buckets.append(current)
        }

        return buckets.map(makeTrip(from:)).sorted { $0.startDate > $1.startDate }
    }

    private func makeTrip(from points: [PhotoPoint]) -> Trip {
        var stops: [TripStop] = []
        var group: [PhotoPoint] = [points[0]]

        for point in points.dropFirst() {
            let anchor = group[0]
            let dist = Self.distanceKm(
                lat1: anchor.latitude, lon1: anchor.longitude,
                lat2: point.latitude, lon2: point.longitude
            )
            if dist <= options.stopClusterRadiusKm {
                group.append(point)
            } else {
                stops.append(makeStop(from: group))
                group = [point]
            }
        }
        stops.append(makeStop(from: group))

        var totalDistance = 0.0
        for idx in 1..<stops.count {
            totalDistance += Self.distanceKm(
                lat1: stops[idx - 1].latitude, lon1: stops[idx - 1].longitude,
                lat2: stops[idx].latitude, lon2: stops[idx].longitude
            )
        }

        let countries = Array(Set(stops.compactMap { $0.countryName ?? $0.countryCode })).sorted()
        let title: String
        if let firstCity = stops.first(where: \.isNamed)?.title, let lastCity = stops.last(where: \.isNamed)?.title, firstCity != lastCity {
            title = "\(firstCity) → \(lastCity)"
        } else if let country = countries.first {
            title = "\(country) Trip"
        } else {
            title = "Trip \(points[0].timestamp.formatted(date: .abbreviated, time: .omitted))"
        }

        return Trip(
            id: UUID(stableFrom: "trip:\(points[0].id)"),
            title: title,
            startDate: points.first!.timestamp,
            endDate: points.last!.timestamp,
            countries: countries,
            stops: stops,
            totalDistanceKm: totalDistance
        )
    }

    private func makeStop(from group: [PhotoPoint]) -> TripStop {
        let avgLat = group.map(\.latitude).reduce(0, +) / Double(group.count)
        let avgLon = group.map(\.longitude).reduce(0, +) / Double(group.count)
        let city = group.compactMap(\.cityName).first
        let countryName = group.compactMap(\.countryName).first
        let countryCode = group.compactMap(\.countryCode).first
        let title = city ?? countryName ?? ""   // Named later by reverse geocoding

        return TripStop(
            id: UUID(stableFrom: "stop:\(group[0].id)"),
            title: title,
            countryCode: countryCode,
            countryName: countryName,
            latitude: avgLat,
            longitude: avgLon,
            arrivalDate: group.first!.timestamp,
            departureDate: group.last!.timestamp,
            photoPoints: group
        )
    }
}
