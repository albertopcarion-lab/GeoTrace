import Foundation

/// Parses both GeoTrace Android Companion `.geotrace.json` bundles
/// and Google Takeout per-photo `.json` sidecar files.
public enum ExternalImportParser {

    public struct ImportResult: Sendable {
        public var points: [PhotoPoint] = []
        public var filesRead: Int = 0
        public var filesSkipped: Int = 0
        public init() {}
    }

    public static func parseGeoTraceBundle(data: Data) throws -> ExternalGeoTraceBundle {
        // Android's ISO_INSTANT writes fractional seconds ("2024-05-01T10:20:30.123Z"),
        // which JSONDecoder's built-in .iso8601 strategy rejects, so accept both forms.
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = plain.date(from: raw) ?? fractional.date(from: raw) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO-8601 date: \(raw)")
        }
        return try decoder.decode(ExternalGeoTraceBundle.self, from: data)
    }

    /// Parses a Google Takeout photo metadata sidecar JSON (contains `geoData` and `photoTakenTime`).
    public static func parseGoogleTakeoutSidecar(data: Data, fileName: String) throws -> PhotoPoint? {
        struct TakeoutSidecar: Decodable {
            struct TimeValue: Decodable { let timestamp: String? }
            struct GeoData: Decodable {
                let latitude: Double?
                let longitude: Double?

                /// Takeout writes 0,0 when a location is unknown.
                var valid: (lat: Double, lon: Double)? {
                    guard let latitude, let longitude, !(latitude == 0 && longitude == 0) else { return nil }
                    return (latitude, longitude)
                }
            }
            let title: String?
            let photoTakenTime: TimeValue?
            let geoData: GeoData?
            let geoDataExif: GeoData?
        }

        let sidecar = try JSONDecoder().decode(TakeoutSidecar.self, from: data)
        guard let geo = sidecar.geoDataExif?.valid ?? sidecar.geoData?.valid,
              let tsString = sidecar.photoTakenTime?.timestamp,
              let unix = Double(tsString) else {
            return nil
        }

        let title = sidecar.title ?? fileName
        let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "3gp", "mkv", "webm"]
        let isVideo = videoExtensions.contains((title as NSString).pathExtension.lowercased())

        return PhotoPoint(
            id: "takeout:\(title):\(Int(unix))",
            source: .googleTakeout,
            kind: isVideo ? .video : .photo,
            timestamp: Date(timeIntervalSince1970: unix),
            latitude: geo.lat,
            longitude: geo.lon
        )
    }

    /// Reads any mix of `.geotrace.json` bundles, Takeout sidecars, and folders of either (searched recursively).
    public static func importFiles(at urls: [URL]) -> ImportResult {
        var result = ImportResult()
        for url in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                result.filesSkipped += 1
                continue
            }
            if isDirectory.boolValue {
                let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
                while let file = files?.nextObject() as? URL {
                    guard file.pathExtension.lowercased() == "json" else { continue }
                    importFile(file, into: &result)
                }
            } else {
                importFile(url, into: &result)
            }
        }
        return result
    }

    private static func importFile(_ url: URL, into result: inout ImportResult) {
        guard let data = try? Data(contentsOf: url) else {
            result.filesSkipped += 1
            return
        }
        if let bundle = try? parseGeoTraceBundle(data: data) {
            result.points.append(contentsOf: bundle.points)
            result.filesRead += 1
        } else if let parsed = try? parseGoogleTakeoutSidecar(data: data, fileName: url.lastPathComponent) {
            result.points.append(parsed)
            result.filesRead += 1
        } else {
            result.filesSkipped += 1
        }
    }
}
