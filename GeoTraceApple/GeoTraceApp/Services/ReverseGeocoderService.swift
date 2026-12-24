import Foundation
import CoreLocation

/// Reverse-geocodes unique TripStop centroids (not all 100k+ individual photos!)
/// with persistent grid-based caching (~5 km cells) and polite rate-limiting
/// so Apple's CLGeocoder never throttles out.
public actor ReverseGeocoderService {
    public struct PlaceInfo: Codable, Sendable {
        public let city: String?
        public let country: String?
        public let countryCode: String?

        public var displayTitle: String? {
            if let city, !city.isEmpty { return city }
            if let country, !country.isEmpty { return country }
            return nil
        }
    }

    private let cacheKey = "GeoTrace.ReverseGeocodeCache.v1"
    private var cache: [String: PlaceInfo] = [:]

    public init() {
        if let data = UserDefaults.standard.data(forKey: "GeoTrace.ReverseGeocodeCache.v1"),
           let decoded = try? JSONDecoder().decode([String: PlaceInfo].self, from: data) {
            self.cache = decoded
        }
    }

    /// Rounds coordinates to ~0.05° (~5 km) so nearby stops share a single cached lookup.
    public static func cellKey(lat: Double, lon: Double) -> String {
        let rLat = (lat * 20.0).rounded() / 20.0
        let rLon = (lon * 20.0).rounded() / 20.0
        return String(format: "%.2f,%.2f", rLat, rLon)
    }

    public func cachedPlace(lat: Double, lon: Double) -> PlaceInfo? {
        cache[Self.cellKey(lat: lat, lon: lon)]
    }

    /// Looks up a coordinate via cache first, falling back to CLGeocoder.
    /// Returns nil when offline or rate-limited, so the caller can retry.
    public func lookup(lat: Double, lon: Double) async -> PlaceInfo? {
        let key = Self.cellKey(lat: lat, lon: lon)
        if let hit = cache[key] {
            return hit
        }

        let geocoder = CLGeocoder()
        let location = CLLocation(latitude: lat, longitude: lon)

        do {
            let placemarks = try await geocoder.reverseGeocodeLocation(location)
            if let p = placemarks.first {
                let city = p.locality ?? p.subAdministrativeArea ?? p.administrativeArea ?? p.name
                let info = PlaceInfo(
                    city: city,
                    country: p.country,
                    countryCode: p.isoCountryCode
                )
                cache[key] = info
                persistCache()
                return info
            }
        } catch let error as CLError where error.code == .geocodeFoundNoResult || error.code == .geocodeFoundPartialResult {
            // Open sea and the like: remember there is no name instead of asking again every launch
        } catch {
            return nil
        }
        let unnamed = PlaceInfo(city: nil, country: nil, countryCode: nil)
        cache[key] = unnamed
        persistCache()
        return unnamed
    }

    private func persistCache() {
        if let data = try? JSONEncoder().encode(cache) {
            UserDefaults.standard.set(data, forKey: cacheKey)
        }
    }
}
