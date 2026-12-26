import Foundation
import CoreLocation
import CoreGraphics

// MARK: - Media & Location Points

public enum MediaSource: String, Codable, Sendable {
    case iCloudPhotoKit
    case androidCompanion
    case googleTakeout
    case googlePhotosPicker
}

public enum MediaKind: String, Codable, Sendable {
    case photo
    case video
}

/// Lightweight metadata record for a single photo or video (zero image bytes downloaded).
public struct PhotoPoint: Identifiable, Codable, Hashable, Sendable {
    public let id: String                 // PHAsset.localIdentifier or external asset ID
    public let source: MediaSource
    public let kind: MediaKind
    public let timestamp: Date
    public let latitude: Double           // Always stored in WGS-84
    public let longitude: Double          // Always stored in WGS-84
    public let isFavorite: Bool
    public let durationSeconds: Double?   // Non-nil for video
    public let countryCode: String?       // ISO-3166-1 alpha-2, e.g. "JP", "CN", "MO"
    public let countryName: String?
    public let cityName: String?
    public let relativeThumbnailPath: String? // Optional path for S23U imported thumbnails
    /// Set only while a studio works with the photo; the choice itself is stored by id.
    public var trim: ClipTrim?

    public init(
        id: String,
        source: MediaSource,
        kind: MediaKind = .photo,
        timestamp: Date,
        latitude: Double,
        longitude: Double,
        isFavorite: Bool = false,
        durationSeconds: Double? = nil,
        countryCode: String? = nil,
        countryName: String? = nil,
        cityName: String? = nil,
        relativeThumbnailPath: String? = nil
    ) {
        self.id = id
        self.source = source
        self.kind = kind
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.isFavorite = isFavorite
        self.durationSeconds = durationSeconds
        self.countryCode = countryCode
        self.countryName = countryName
        self.cityName = cityName
        self.relativeThumbnailPath = relativeThumbnailPath
    }

    public var wgs84Coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

// MARK: - Home Zone

public struct HomeZone: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var latitude: Double
    public var longitude: Double
    public var radiusKm: Double
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        latitude: Double,
        longitude: Double,
        radiusKm: Double = 25.0,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.radiusKm = radiusKm
        self.isEnabled = isEnabled
    }
}

// MARK: - Trips & Stops

public struct TripStop: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var countryCode: String?
    public var countryName: String?
    public var latitude: Double
    public var longitude: Double
    public var arrivalDate: Date
    public var departureDate: Date
    public var photoPoints: [PhotoPoint]

    public init(
        id: UUID = UUID(),
        title: String,
        countryCode: String? = nil,
        countryName: String? = nil,
        latitude: Double,
        longitude: Double,
        arrivalDate: Date,
        departureDate: Date,
        photoPoints: [PhotoPoint]
    ) {
        self.id = id
        self.title = title
        self.countryCode = countryCode
        self.countryName = countryName
        self.latitude = latitude
        self.longitude = longitude
        self.arrivalDate = arrivalDate
        self.departureDate = departureDate
        self.photoPoints = photoPoints
    }

    public var isNamed: Bool { !title.isEmpty }

    /// Title for lists. Coordinates mean nothing to people, so they are never shown.
    public var displayTitle: String { isNamed ? title : "Unnamed place" }

    /// A slideshow item treated as a map stop.
    public init(slide point: PhotoPoint) {
        self.init(
            id: UUID(stableFrom: "slide:\(point.id)"), title: "",
            latitude: point.latitude, longitude: point.longitude,
            arrivalDate: point.timestamp, departureDate: point.timestamp, photoPoints: [point]
        )
    }

    /// Suggested highlight photos/videos (favorites first, evenly spaced fallback).
    public var suggestedHighlights: [PhotoPoint] {
        let favorites = photoPoints.filter { $0.isFavorite }
        if !favorites.isEmpty { return Array(favorites.prefix(6)) }
        return photoPoints.evenlySampled(6)
    }
}

public struct Trip: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var startDate: Date
    public var endDate: Date
    public var countries: [String]
    public var stops: [TripStop]
    public var totalDistanceKm: Double
    /// Set by `TripEdits`.
    public var customName: String?
    public var isHidden = false
    public var coverID: String?
    /// Set when this stands for all trips of a year.
    public var year: Year?

    public init(
        id: UUID = UUID(),
        title: String,
        startDate: Date,
        endDate: Date,
        countries: [String],
        stops: [TripStop],
        totalDistanceKm: Double
    ) {
        self.id = id
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.countries = countries
        self.stops = stops
        self.totalDistanceKm = totalDistanceKm
    }

    public var allPoints: [PhotoPoint] {
        stops.flatMap(\.photoPoints).sorted { $0.timestamp < $1.timestamp }
    }

    public var mediaCount: Int { stops.reduce(0) { $0 + $1.photoPoints.count } }

    public var usesMainlandChinaMap: Bool {
        stops.contains { ChinaCoordinateConverter.isInMainlandChina(lat: $0.latitude, lon: $0.longitude) }
    }
}

// MARK: - Map & Video Studio Configuration

public enum MapProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "Auto (Google / AMap in China)"
    case googleMaps = "Google Maps"
    case appleMaps = "Apple Maps"
    case amap = "AMap (高德地图)"

    public var id: String { rawValue }
}

public enum MapVisualTheme: String, CaseIterable, Identifiable, Codable, Sendable {
    case standard = "Standard"
    case dark = "Dark"
    case satellite = "Satellite"
    case minimal = "Minimal"

    public var id: String { rawValue }
    public var isDark: Bool { self == .dark || self == .satellite }
}

public enum RouteAnimationStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case arrowLine = "Arrow + Line"
    case dashedLine = "Dashed Path"
    case walk = "Walking"
    case miniCar = "Mini Car"
    case planeArc = "Plane Arc"
    case smartAuto = "Auto (Car / Plane)"
    case train = "Train"

    public var id: String { rawValue }
    /// Raw values are saved in settings, so new wording goes here.
    public var title: String { self == .smartAuto ? "Auto" : rawValue }
}

public enum VideoAspectRatio: String, CaseIterable, Identifiable, Codable, Sendable {
    case landscape16x9 = "16:9"
    case portrait9x16 = "9:16"
    case square1x1 = "1:1"

    public var id: String { rawValue }

    public var pixelSize: CGSize {
        switch self {
        case .landscape16x9: return CGSize(width: 1920, height: 1080)
        case .portrait9x16:  return CGSize(width: 1080, height: 1920)
        case .square1x1:     return CGSize(width: 1080, height: 1080)
        }
    }
}

// MARK: - Mode 2: Photo Slideshow + PiP Mini-Map Config

public enum PiPShape: String, CaseIterable, Identifiable, Codable, Sendable {
    case circle = "Circle"
    case roundedSquare = "Rounded Square"
    case star = "Star"
    case sakura = "Sakura"

    public var id: String { rawValue }

    public var supportsFreeResize: Bool {
        self == .roundedSquare
    }
}

public struct RGBAColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static let white = RGBAColor(red: 1, green: 1, blue: 1, alpha: 1)
    public static let accentBlue = RGBAColor(red: 0.23, green: 0.51, blue: 0.96, alpha: 1)
    public static let sakuraPink = RGBAColor(red: 0.96, green: 0.45, blue: 0.65, alpha: 1)
}

public struct PiPMiniMapConfig: Codable, Hashable, Sendable {
    /// Normalized center position within video frame (0.0 ... 1.0)
    public var normalizedCenterX: Double = 0.78
    public var normalizedCenterY: Double = 0.76
    /// Normalized width & height relative to video frame's shorter side (0.12 ... 0.55)
    public var normalizedWidth: Double = 0.30
    public var normalizedHeight: Double = 0.30
    public var shape: PiPShape = .roundedSquare
    public var cornerRadiusRatio: Double = 0.18     // Used when shape == .roundedSquare
    public var freeResizeEnabled: Bool = false       // Only active for .roundedSquare
    public var outlineEnabled: Bool = true
    public var outlineColor: RGBAColor = .white
    public var outlineThickness: Double = 4.0        // Points on a 360-wide canvas
    public var opacity: Double = 0.92                // 0.25 ... 1.0
    public var timelineColor: RGBAColor = .sakuraPink
    public var routeStyle: RouteAnimationStyle = .arrowLine
    public var mapProvider: MapProvider = .auto
    public var mapTheme: MapVisualTheme = .standard
    public var zoom: MapZoom = .wholeTrip

    public init() {}

    /// PiP size on a canvas. Used by both the preview and the export.
    public func pixelSize(in canvas: CGSize) -> CGSize {
        let short = min(canvas.width, canvas.height)
        let width = short * CGFloat(normalizedWidth)
        let isFree = shape.supportsFreeResize && freeResizeEnabled
        return CGSize(width: width, height: isFree ? short * CGFloat(normalizedHeight) : width)
    }

    /// PiP center on a canvas (top-left origin), kept far enough in that the whole shape stays visible.
    public func center(in canvas: CGSize) -> CGPoint {
        let pip = pixelSize(in: canvas)
        let halfW = pip.width / 2, halfH = pip.height / 2
        return CGPoint(
            x: max(halfW, min(canvas.width - halfW, canvas.width * CGFloat(normalizedCenterX))),
            y: max(halfH, min(canvas.height - halfH, canvas.height * CGFloat(normalizedCenterY)))
        )
    }

    /// Thickness is defined for a 360-point-wide canvas and scales with it.
    public func outlineWidth(in canvas: CGSize) -> CGFloat {
        CGFloat(outlineThickness) * min(canvas.width, canvas.height) / 360
    }
}

// MARK: - External Exchange Schema (Android S23U Companion -> GeoTrace)

public struct ExternalGeoTraceBundle: Codable, Sendable {
    public let schemaVersion: Int
    public let deviceName: String
    public let exportedAt: Date
    public let points: [PhotoPoint]

    public init(schemaVersion: Int = 1, deviceName: String, exportedAt: Date = Date(), points: [PhotoPoint]) {
        self.schemaVersion = schemaVersion
        self.deviceName = deviceName
        self.exportedAt = exportedAt
        self.points = points
    }
}
