import Foundation
import CoreLocation

/// Names trip stops (not all 100k+ photos), remembering every answer per ~5 km cell and language.
actor ReverseGeocoderService {
    struct PlaceInfo: Codable, Sendable {
        let city: String?
        let country: String?
        let countryCode: String?

        var displayTitle: String? {
            if let city, !city.isEmpty { return city }
            if let country, !country.isEmpty { return country }
            return nil
        }
    }

    private static let cacheKey = "GeoTrace.ReverseGeocodeCache.v2"
    private static let oldCacheKey = "GeoTrace.ReverseGeocodeCache.v1"

    /// "language|cell" -> place
    private var cache: [String: PlaceInfo] = [:]
    /// Cell -> country, from any language; tells `local` which language to ask for.
    private var countryCodes: [String: String] = [:]

    private static var phoneLanguage: String { Locale.preferredLanguages.first ?? "en" }

    init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.cacheKey),
           let saved = try? JSONDecoder().decode([String: PlaceInfo].self, from: data) {
            cache = saved
        } else if let data = defaults.data(forKey: Self.oldCacheKey),
                  let saved = try? JSONDecoder().decode([String: PlaceInfo].self, from: data) {
            // v1 held names in the phone's language only
            for (cell, info) in saved { cache["\(Self.phoneLanguage)|\(cell)"] = info }
        }
        for (key, info) in cache {
            if let code = info.countryCode, let cell = key.split(separator: "|").last {
                countryCodes[String(cell)] = code
            }
        }
    }

    /// Rounds coordinates to ~0.05° (~5 km) so nearby stops share a single cached lookup.
    static func cellKey(lat: Double, lon: Double) -> String {
        let rLat = (lat * 20.0).rounded() / 20.0
        let rLon = (lon * 20.0).rounded() / 20.0
        return String(format: "%.2f,%.2f", rLat, rLon)
    }

    /// Nil when `local` is chosen but the country isn't known yet.
    private func languageCode(for language: PlaceLanguage, cell: String) -> String? {
        switch language {
        case .system:
            return Self.phoneLanguage
        case .local:
            if let code = countryCodes[cell] { return PlaceLanguage.localLanguage(countryCode: code) ?? Self.phoneLanguage }
            // Already looked up and in no country (open sea)
            return cache["\(Self.phoneLanguage)|\(cell)"] == nil ? nil : Self.phoneLanguage
        default:
            return language.rawValue
        }
    }

    func cachedPlace(lat: Double, lon: Double, language: PlaceLanguage) -> PlaceInfo? {
        let cell = Self.cellKey(lat: lat, lon: lon)
        return languageCode(for: language, cell: cell).flatMap { cache["\($0)|\(cell)"] }
    }

    /// Every already known name, by cell.
    func cachedPlaces(for stops: [TripStop], language: PlaceLanguage) -> [String: PlaceInfo] {
        var result: [String: PlaceInfo] = [:]
        for stop in stops {
            let key = Self.cellKey(lat: stop.latitude, lon: stop.longitude)
            if result[key] == nil { result[key] = cachedPlace(lat: stop.latitude, lon: stop.longitude, language: language) }
        }
        return result
    }

    /// Looks up a coordinate via cache first, falling back to CLGeocoder.
    /// Returns nil when offline or rate-limited, so the caller can retry.
    func lookup(lat: Double, lon: Double, language: PlaceLanguage) async -> PlaceInfo? {
        let cell = Self.cellKey(lat: lat, lon: lon)
        if let code = languageCode(for: language, cell: cell) {
            return await fetch(lat: lat, lon: lon, cell: cell, code: code)
        }
        // Local names: find the country first, then ask again in its language
        guard let first = await fetch(lat: lat, lon: lon, cell: cell, code: Self.phoneLanguage) else { return nil }
        guard let code = languageCode(for: language, cell: cell), code != Self.phoneLanguage else { return first }
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        return await fetch(lat: lat, lon: lon, cell: cell, code: code)
    }

    private func fetch(lat: Double, lon: Double, cell: String, code: String) async -> PlaceInfo? {
        let key = "\(code)|\(cell)"
        if let hit = cache[key] { return hit }

        var info = PlaceInfo(city: nil, country: nil, countryCode: nil)
        do {
            let placemarks = try await CLGeocoder().reverseGeocodeLocation(
                CLLocation(latitude: lat, longitude: lon), preferredLocale: Locale(identifier: code)
            )
            if let p = placemarks.first {
                info = PlaceInfo(
                    city: p.locality ?? p.subAdministrativeArea ?? p.administrativeArea ?? p.name,
                    country: p.country,
                    countryCode: p.isoCountryCode
                )
            }
        } catch let error as CLError where error.code == .geocodeFoundNoResult || error.code == .geocodeFoundPartialResult {
            // Open sea and the like: remember there is no name instead of asking again every launch
        } catch {
            return nil
        }
        cache[key] = info
        if let country = info.countryCode { countryCodes[cell] = country }
        if let data = try? JSONEncoder().encode(cache) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
        return info
    }
}
