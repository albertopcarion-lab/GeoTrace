import Foundation
import CoreLocation

/// Handles WGS-84 <-> GCJ-02 coordinate conversion and Mainland China geofencing.
///
/// Photos from iPhone and Samsung S23 Ultra store raw GPS in WGS-84.
/// AMap (高德地图) and Mainland China road layers require GCJ-02 to avoid a 100–500 m offset.
/// Hong Kong, Macao, and Taiwan use WGS-84 on Google/Apple Maps and are excluded from the China shift.
public enum ChinaCoordinateConverter {
    private static let a = 6378245.0
    private static let ee = 0.00669342162296594323

    /// Returns true if the coordinate lies in Mainland China (excluding Hong Kong, Macao, and Taiwan).
    public static func isInMainlandChina(lat: Double, lon: Double) -> Bool {
        // Quick outer bounding box for China
        guard lat >= 18.15 && lat <= 53.56 && lon >= 73.50 && lon <= 135.09 else {
            return false
        }
        // Exclude Taiwan
        if lat >= 21.85 && lat <= 25.35 && lon >= 119.95 && lon <= 122.10 {
            return false
        }
        // Exclude Hong Kong
        if lat >= 22.14 && lat <= 22.57 && lon >= 113.82 && lon <= 114.45 {
            return false
        }
        // Exclude Macao
        if lat >= 22.10 && lat <= 22.22 && lon >= 113.52 && lon <= 113.60 {
            return false
        }
        return true
    }

    /// Converts WGS-84 (raw GPS EXIF) to GCJ-02 (AMap / Mainland China maps).
    public static func wgs84ToGcj02(lat: Double, lon: Double) -> CLLocationCoordinate2D {
        guard isInMainlandChina(lat: lat, lon: lon) else {
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        var dLat = transformLat(x: lon - 105.0, y: lat - 35.0)
        var dLon = transformLon(x: lon - 105.0, y: lat - 35.0)
        let radLat = lat / 180.0 * .pi
        var magic = sin(radLat)
        magic = 1.0 - ee * magic * magic
        let sqrtMagic = sqrt(magic)
        dLat = (dLat * 180.0) / ((a * (1.0 - ee)) / (magic * sqrtMagic) * .pi)
        dLon = (dLon * 180.0) / (a / sqrtMagic * cos(radLat) * .pi)
        return CLLocationCoordinate2D(latitude: lat + dLat, longitude: lon + dLon)
    }

    /// Resolves the best display coordinate for a given MapProvider.
    public static func displayCoordinate(
        for point: PhotoPoint,
        provider: MapProvider
    ) -> CLLocationCoordinate2D {
        let resolved = resolveProvider(provider, lat: point.latitude, lon: point.longitude)
        switch resolved {
        case .amap:
            return wgs84ToGcj02(lat: point.latitude, lon: point.longitude)
        case .googleMaps, .appleMaps, .auto:
            return point.wgs84Coordinate
        }
    }

    /// Resolves `.auto` to `.amap` inside Mainland China and `.googleMaps` elsewhere.
    public static func resolveProvider(_ provider: MapProvider, lat: Double, lon: Double) -> MapProvider {
        guard provider == .auto else { return provider }
        return isInMainlandChina(lat: lat, lon: lon) ? .amap : .googleMaps
    }

    /// Coordinates to draw for a whole route. The first stop decides the provider in `.auto`,
    /// and the GCJ-02 shift applies only when that provider is AMap.
    public static func routeCoordinates(for stops: [TripStop], provider: MapProvider) -> [CLLocationCoordinate2D] {
        guard let first = stops.first else { return [] }
        let usesAMap = resolveProvider(provider, lat: first.latitude, lon: first.longitude) == .amap
        return stops.map {
            usesAMap
                ? wgs84ToGcj02(lat: $0.latitude, lon: $0.longitude)
                : CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
        }
    }

    private static func transformLat(x: Double, y: Double) -> Double {
        var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
        ret += (20.0 * sin(y * .pi) + 40.0 * sin(y / 3.0 * .pi)) * 2.0 / 3.0
        ret += (160.0 * sin(y / 12.0 * .pi) + 320.0 * sin(y * .pi / 30.0)) * 2.0 / 3.0
        return ret
    }

    private static func transformLon(x: Double, y: Double) -> Double {
        var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
        ret += (20.0 * sin(x * .pi) + 40.0 * sin(x / 3.0 * .pi)) * 2.0 / 3.0
        ret += (150.0 * sin(x / 12.0 * .pi) + 300.0 * sin(x / 30.0 * .pi)) * 2.0 / 3.0
        return ret
    }
}
