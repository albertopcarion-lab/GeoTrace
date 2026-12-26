import MapKit

/// One framing rule for live previews and exported map snapshots.
enum MapRegionFitter {
    /// All places a route passes, with the position of each stop among them.
    static func route(
        _ coordinates: [CLLocationCoordinate2D], styles: [RouteAnimationStyle], roads: RoadPaths
    ) -> (places: [CLLocationCoordinate2D], stops: [Int]) {
        let between = roads.between(coordinates.map { ($0.latitude, $0.longitude) }, styles: styles)
        var places: [CLLocationCoordinate2D] = [], stops: [Int] = []
        for (i, coordinate) in coordinates.enumerated() {
            stops.append(places.count)
            places.append(coordinate)
            if between.indices.contains(i) {
                places += between[i].map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            }
        }
        return (places, stops)
    }

    /// - Parameter followsRoute: false for unrelated places, where the order means nothing.
    static func region(for coordinates: [CLLocationCoordinate2D], followsRoute: Bool = true) -> MKCoordinateRegion? {
        guard !coordinates.isEmpty else { return nil }
        let lats = coordinates.map(\.latitude)
        let raw = coordinates.map(\.longitude)
        let lons = followsRoute ? RouteGeometry.unwrappedLongitudes(raw) : raw
        let minLat = lats.min() ?? 0, maxLat = lats.max() ?? 0
        let minLon = lons.min() ?? 0, maxLon = lons.max() ?? 0
        let centerLat = (minLat + maxLat) / 2
        // One place alone needs its surroundings to be recognizable
        let isOnePlace = maxLat - minLat < 0.01 && maxLon - minLon < 0.01
        let minSpan = isOnePlace ? 0.4 : 0.02
        // MapKit throws an exception for spans that run past the poles or around the globe.
        let latLimit = max(1, (89 - abs(centerLat)) * 2)
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centerLat, longitude: wrapped((minLon + maxLon) / 2)),
            span: MKCoordinateSpan(
                latitudeDelta: min(latLimit, max(minSpan, (maxLat - minLat) * 1.45)),
                longitudeDelta: min(350, max(minSpan, (maxLon - minLon) * 1.45))
            )
        )
    }

    /// Back into -180...180.
    static func wrapped(_ longitude: Double) -> Double {
        longitude - (longitude / 360).rounded() * 360
    }
}
