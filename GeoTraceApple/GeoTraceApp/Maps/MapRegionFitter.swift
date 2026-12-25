import MapKit

/// One framing rule for live previews and exported map snapshots.
enum MapRegionFitter {
    /// - Parameter followsRoute: false for unrelated places, where the order means nothing.
    static func region(for coordinates: [CLLocationCoordinate2D], followsRoute: Bool = true) -> MKCoordinateRegion? {
        guard !coordinates.isEmpty else { return nil }
        let lats = coordinates.map(\.latitude)
        let raw = coordinates.map(\.longitude)
        let lons = followsRoute ? RouteGeometry.unwrappedLongitudes(raw) : raw
        let minLat = lats.min() ?? 0, maxLat = lats.max() ?? 0
        let minLon = lons.min() ?? 0, maxLon = lons.max() ?? 0
        let centerLat = (minLat + maxLat) / 2
        // MapKit throws an exception for spans that run past the poles or around the globe.
        let latLimit = max(1, (89 - abs(centerLat)) * 2)
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centerLat, longitude: wrapped((minLon + maxLon) / 2)),
            span: MKCoordinateSpan(
                latitudeDelta: min(latLimit, max(0.08, (maxLat - minLat) * 1.45)),
                longitudeDelta: min(350, max(0.08, (maxLon - minLon) * 1.45))
            )
        )
    }

    /// Back into -180...180.
    static func wrapped(_ longitude: Double) -> Double {
        longitude - (longitude / 360).rounded() * 360
    }
}
