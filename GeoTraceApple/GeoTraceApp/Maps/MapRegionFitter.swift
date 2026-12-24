import MapKit

/// One framing rule for live previews and exported map snapshots.
enum MapRegionFitter {
    static func region(for coordinates: [CLLocationCoordinate2D]) -> MKCoordinateRegion? {
        guard let first = coordinates.first else { return nil }
        var minLat = first.latitude, maxLat = first.latitude
        var minLon = first.longitude, maxLon = first.longitude
        for c in coordinates {
            minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude)
            minLon = min(minLon, c.longitude); maxLon = max(maxLon, c.longitude)
        }
        let centerLat = (minLat + maxLat) / 2
        // MapKit throws an exception for spans that run past the poles or around the globe.
        let latLimit = max(1, (89 - abs(centerLat)) * 2)
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: centerLat, longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(
                latitudeDelta: min(latLimit, max(0.08, (maxLat - minLat) * 1.45)),
                longitudeDelta: min(350, max(0.08, (maxLon - minLon) * 1.45))
            )
        )
    }
}
