import SwiftUI
import MapKit
import CoreLocation

#if canImport(GoogleMaps)
import GoogleMaps
#endif

#if canImport(MAMapKit)
import MAMapKit
#endif

/// Unified Multi-Map view supporting Apple Maps (built-in), Google Maps SDK, and AMap (高德地图).
/// Automatically resolves `.auto` to AMap with WGS-84 -> GCJ-02 conversion inside Mainland China.
public struct UnifiedMapView: View {
    public let stops: [TripStop]
    public let provider: MapProvider
    public let theme: MapVisualTheme
    public let routeColor: Color
    public let activeStopIndex: Int?
    public let homeZones: [HomeZone]

    public init(
        stops: [TripStop],
        provider: MapProvider = .auto,
        theme: MapVisualTheme = .standard,
        routeColor: Color = .blue,
        activeStopIndex: Int? = nil,
        homeZones: [HomeZone] = []
    ) {
        self.stops = stops
        self.provider = provider
        self.theme = theme
        self.routeColor = routeColor
        self.activeStopIndex = activeStopIndex
        self.homeZones = homeZones
    }

    private var resolvedProvider: MapProvider {
        guard let first = stops.first else { return provider == .auto ? .appleMaps : provider }
        return ChinaCoordinateConverter.resolveProvider(provider, lat: first.latitude, lon: first.longitude)
    }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            switch resolvedProvider {
            case .googleMaps:
                #if canImport(GoogleMaps)
                GoogleMapsBridgeView(stops: stops, theme: theme, routeColor: routeColor)
                #else
                AppleMapKitView(stops: stops, theme: theme, routeColor: routeColor, activeStopIndex: activeStopIndex, homeZones: homeZones)
                    .overlay(alignment: .bottomLeading) {
                        providerNoticeBadge("Google Maps SDK key pending — showing MapKit fallback")
                    }
                #endif

            case .amap:
                #if canImport(MAMapKit)
                AMapBridgeView(stops: stops, theme: theme, routeColor: routeColor)
                #else
                AppleMapKitView(stops: stops, theme: theme, routeColor: routeColor, activeStopIndex: activeStopIndex, homeZones: homeZones, useGCJ02: true)
                    .overlay(alignment: .bottomLeading) {
                        providerNoticeBadge("AMap (高德) GCJ-02 active — add AMap SDK key in Secrets.xcconfig")
                    }
                #endif

            case .appleMaps, .auto:
                AppleMapKitView(stops: stops, theme: theme, routeColor: routeColor, activeStopIndex: activeStopIndex, homeZones: homeZones)
            }

            // Provider badge
            Text(resolvedProvider == .amap ? "AMap · GCJ-02" : resolvedProvider.rawValue)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(8)
        }
    }

    private func providerNoticeBadge(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 6))
            .padding(8)
    }
}

// MARK: - Built-in Apple MapKit Implementation

private struct AppleMapKitView: View {
    let stops: [TripStop]
    let theme: MapVisualTheme
    let routeColor: Color
    let activeStopIndex: Int?
    let homeZones: [HomeZone]
    var useGCJ02: Bool = false

    private var coordinates: [CLLocationCoordinate2D] {
        stops.map { stop in
            if useGCJ02 {
                return ChinaCoordinateConverter.wgs84ToGcj02(lat: stop.latitude, lon: stop.longitude)
            }
            return CLLocationCoordinate2D(latitude: stop.latitude, longitude: stop.longitude)
        }
    }

    var body: some View {
        Map {
            if coordinates.count >= 2 {
                MapPolyline(coordinates: coordinates)
                    .stroke(routeColor, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, dash: [8, 5]))
            }

            ForEach(Array(stops.enumerated()), id: \.element.id) { idx, stop in
                let coord = coordinates[idx]
                Annotation(stop.title, coordinate: coord) {
                    ZStack {
                        Circle()
                            .fill(activeStopIndex == idx ? Color.pink : routeColor)
                            .frame(width: activeStopIndex == idx ? 18 : 12, height: activeStopIndex == idx ? 18 : 12)
                        Circle()
                            .stroke(.white, lineWidth: 2)
                            .frame(width: activeStopIndex == idx ? 18 : 12, height: activeStopIndex == idx ? 18 : 12)
                    }
                }
            }

            ForEach(homeZones.filter(\.isEnabled)) { home in
                MapCircle(
                    center: CLLocationCoordinate2D(latitude: home.latitude, longitude: home.longitude),
                    radius: home.radiusKm * 1000.0
                )
                .foregroundStyle(.orange.opacity(0.15))
                .stroke(.orange, lineWidth: 1.5)
            }
        }
        .mapStyle(resolvedMapStyle)
    }

    private var resolvedMapStyle: MapStyle {
        switch theme {
        case .standard, .minimal: return .standard(elevation: .realistic)
        case .dark:               return .standard(elevation: .flat, emphasis: .muted)
        case .satellite:          return .hybrid(elevation: .realistic)
        }
    }
}
