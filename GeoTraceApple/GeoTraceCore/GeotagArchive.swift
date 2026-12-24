import Foundation

/// Compact on-disk form of the geotag index, so 100k+ points reload at launch without re-syncing.
/// Stored column-by-column: far smaller and faster to decode than 100k individual Codable records.
public enum GeotagArchive {
    public enum ArchiveError: Error { case corrupt }

    private struct Columns: Codable {
        var version = 1
        var ids: [String]
        var sources: Data
        var kinds: Data
        var favorites: Data
        var timestamps: Data
        var latitudes: Data
        var longitudes: Data
        var durations: Data            // NaN = none
        var extras: [String: Extra]    // Sparse: only points that carry place names or thumbnails
    }

    private struct Extra: Codable {
        var countryCode: String?
        var countryName: String?
        var cityName: String?
        var thumbnailPath: String?
    }

    private static let sourceOrder: [MediaSource] = [.iCloudPhotoKit, .androidCompanion, .googleTakeout, .googlePhotosPicker]

    public static func encode(_ points: [PhotoPoint]) throws -> Data {
        var extras: [String: Extra] = [:]
        for (i, p) in points.enumerated()
        where p.countryCode != nil || p.countryName != nil || p.cityName != nil || p.relativeThumbnailPath != nil {
            extras[String(i)] = Extra(
                countryCode: p.countryCode, countryName: p.countryName,
                cityName: p.cityName, thumbnailPath: p.relativeThumbnailPath
            )
        }
        let columns = Columns(
            ids: points.map(\.id),
            sources: Data(points.map { UInt8(sourceOrder.firstIndex(of: $0.source) ?? 0) }),
            kinds: Data(points.map { $0.kind == .video ? 1 : 0 }),
            favorites: Data(points.map { $0.isFavorite ? 1 : 0 }),
            timestamps: pack(points.map(\.timestamp.timeIntervalSinceReferenceDate)),
            latitudes: pack(points.map(\.latitude)),
            longitudes: pack(points.map(\.longitude)),
            durations: pack(points.map { $0.durationSeconds ?? .nan }),
            extras: extras
        )
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(columns)
    }

    public static func decode(_ data: Data) throws -> [PhotoPoint] {
        let c = try PropertyListDecoder().decode(Columns.self, from: data)
        let n = c.ids.count
        guard c.version == 1, c.sources.count == n, c.kinds.count == n, c.favorites.count == n else {
            throw ArchiveError.corrupt
        }
        let sources = [UInt8](c.sources), kinds = [UInt8](c.kinds), favorites = [UInt8](c.favorites)
        let times = try unpack(c.timestamps, count: n)
        let lats = try unpack(c.latitudes, count: n)
        let lons = try unpack(c.longitudes, count: n)
        let durations = try unpack(c.durations, count: n)

        return try (0..<n).map { i in
            guard Int(sources[i]) < sourceOrder.count else { throw ArchiveError.corrupt }
            let extra = c.extras.isEmpty ? nil : c.extras[String(i)]
            return PhotoPoint(
                id: c.ids[i],
                source: sourceOrder[Int(sources[i])],
                kind: kinds[i] == 1 ? .video : .photo,
                timestamp: Date(timeIntervalSinceReferenceDate: times[i]),
                latitude: lats[i],
                longitude: lons[i],
                isFavorite: favorites[i] == 1,
                durationSeconds: durations[i].isNaN ? nil : durations[i],
                countryCode: extra?.countryCode,
                countryName: extra?.countryName,
                cityName: extra?.cityName,
                relativeThumbnailPath: extra?.thumbnailPath
            )
        }
    }

    private static func pack(_ values: [Double]) -> Data {
        values.withUnsafeBytes { Data($0) }
    }

    private static func unpack(_ data: Data, count: Int) throws -> [Double] {
        guard data.count == count * MemoryLayout<Double>.stride else { throw ArchiveError.corrupt }
        var values = [Double](repeating: 0, count: count)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return values
    }
}
