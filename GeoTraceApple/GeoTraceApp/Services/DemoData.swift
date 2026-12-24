#if DEBUG
import Foundation

/// Sample trips for UI tests (launch argument `-demoData`). Not compiled into release builds.
enum DemoData {
    static let points: [PhotoPoint] = {
        let places: [(day: Int, lat: Double, lon: Double, city: String, country: String, count: Int)] = [
            (0, 35.6812, 139.7671, "Tokyo", "Japan", 14),
            (2, 35.3606, 138.7274, "Fujinomiya", "Japan", 6),
            (3, 35.0116, 135.7681, "Kyoto", "Japan", 11),
            (4, 34.6937, 135.5023, "Osaka", "Japan", 9),
            (90, 48.8566, 2.3522, "Paris", "France", 12),
            (92, 45.4642, 9.1900, "Milan", "Italy", 7),
            (93, 41.9028, 12.4964, "Rome", "Italy", 10),
            (200, 39.9042, 116.4074, "Beijing", "China", 8),
            (201, 31.2304, 121.4737, "Shanghai", "China", 8)
        ]
        let start = Date(timeIntervalSince1970: 1_743_465_600)
        return places.flatMap { place in
            (0..<place.count).map { i in
                PhotoPoint(
                    id: "demo-\(place.city)-\(i)",
                    source: .iCloudPhotoKit,
                    kind: i % 5 == 4 ? .video : .photo,
                    timestamp: start.addingTimeInterval(Double(place.day) * 86_400 + Double(i) * 1_800),
                    latitude: place.lat + Double(i % 4) * 0.004,
                    longitude: place.lon + Double(i % 3) * 0.005,
                    isFavorite: i == 1,
                    durationSeconds: i % 5 == 4 ? 6 : nil,
                    countryName: place.country,
                    cityName: place.city
                )
            }
        }
    }()
}
#endif
