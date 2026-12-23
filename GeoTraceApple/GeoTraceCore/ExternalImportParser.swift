import Foundation

/// Parses both GeoTrace Android Companion `.geotrace.json` bundles
/// and Google Takeout per-photo `.json` sidecar files.
public enum ExternalImportParser {

    public static func parseGeoTraceBundle(data: Data) throws -> ExternalGeoTraceBundle {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ExternalGeoTraceBundle.self, from: data)
    }

    /// Parses a Google Takeout photo metadata sidecar JSON (contains `geoData` and `photoTakenTime`).
    public static func parseGoogleTakeoutSidecar(data: Data, fileName: String) throws -> PhotoPoint? {
        struct TakeoutSidecar: Decodable {
            struct TimeValue: Decodable { let timestamp: String? }
            struct GeoData: Decodable {
                let latitude: Double?
                let longitude: Double?
            }
            let title: String?
            let photoTakenTime: TimeValue?
            let geoData: GeoData?
            let geoDataExif: GeoData?
        }

        let sidecar = try JSONDecoder().decode(TakeoutSidecar.self, from: data)
        let geo = sidecar.geoDataExif ?? sidecar.geoData
        guard let lat = geo?.latitude, let lon = geo?.longitude, !(lat == 0 && lon == 0) else {
            return nil
        }
        guard let tsString = sidecar.photoTakenTime?.timestamp,
              let unix = Double(tsString) else {
            return nil
        }

        let title = sidecar.title ?? fileName
        let isVideo = title.lowercased().hasSuffix(".mp4") || title.lowercased().hasSuffix(".mov")

        return PhotoPoint(
            id: "takeout:\(title):\(Int(unix))",
            source: .googleTakeout,
            kind: isVideo ? .video : .photo,
            timestamp: Date(timeIntervalSince1970: unix),
            latitude: lat,
            longitude: lon
        )
    }
}
