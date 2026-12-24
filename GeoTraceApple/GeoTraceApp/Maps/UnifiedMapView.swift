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
struct UnifiedMapView: View {
    let stops: [TripStop]
    var provider: MapProvider = .auto
    var theme: MapVisualTheme = .standard
    var routeColor: Color = .blue
    var routeStyle: RouteAnimationStyle = .dashedLine
    /// Set to animate the route exactly as the export does; nil draws the whole route.
    var routePosition: Double?
    /// Photo shown above a stop while its showcase is active.
    var popup: (stop: Int, image: PlatformImage)?
    var homeZones: [HomeZone] = []
    /// Hides badges and gestures, for the PiP and studio previews.
    var compact: Bool = false

    private var resolvedProvider: MapProvider {
        guard let first = stops.first else { return provider == .auto ? .appleMaps : provider }
        return ChinaCoordinateConverter.resolveProvider(provider, lat: first.latitude, lon: first.longitude)
    }

    var body: some View {
        Group {
            switch resolvedProvider {
            case .googleMaps:
                #if canImport(GoogleMaps)
                GoogleMapsBridgeView(stops: stops, theme: theme, routeColor: routeColor)
                #else
                appleMap
                #endif
            case .amap:
                #if canImport(MAMapKit)
                AMapBridgeView(stops: stops, theme: theme, routeColor: routeColor)
                #else
                appleMap
                #endif
            case .appleMaps, .auto:
                appleMap
            }
        }
        .overlay(alignment: .topTrailing) {
            if !compact, let badge {
                Text(badge)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(8)
            }
        }
    }

    /// Only shown when the map on screen isn't the provider that was asked for by name.
    private var badge: String? {
        switch provider {
        case .auto, .appleMaps: return nil
        case .googleMaps:
            #if canImport(GoogleMaps)
            return nil
            #else
            return "Apple Maps (Google Maps needs an API key)"
            #endif
        case .amap:
            #if canImport(MAMapKit)
            return nil
            #else
            return "Apple Maps (AMap needs an API key)"
            #endif
        }
    }

    private var appleMap: some View {
        AppleMapKitView(
            stops: stops,
            coordinates: ChinaCoordinateConverter.routeCoordinates(for: stops, provider: provider),
            theme: theme,
            routeColor: routeColor,
            routeStyle: routeStyle,
            routePosition: routePosition,
            popup: popup,
            homeZones: homeZones,
            compact: compact
        )
    }
}

// MARK: - Built-in Apple MapKit Implementation

private struct AppleMapKitView: View {
    let stops: [TripStop]
    let coordinates: [CLLocationCoordinate2D]
    let theme: MapVisualTheme
    let routeColor: Color
    let routeStyle: RouteAnimationStyle
    let routePosition: Double?
    let popup: (stop: Int, image: PlatformImage)?
    let homeZones: [HomeZone]
    let compact: Bool

    @State private var camera: MapCameraPosition = .automatic

    private var legStyles: [RouteAnimationStyle] {
        RouteGeometry.legStyles(for: stops.map { ($0.latitude, $0.longitude) }, style: routeStyle)
    }

    /// Same leg shapes as the exporter, computed in flat map space.
    private func makeLegs(_ styles: [RouteAnimationStyle]) -> [[CGPoint]] {
        let flat = coordinates.map { c -> CGPoint in
            let p = MKMapPoint(c)
            return CGPoint(x: p.x, y: p.y)
        }
        return styles.indices.map { RouteGeometry.leg(from: flat[$0], to: flat[$0 + 1], style: styles[$0], up: -1) }
    }

    private func toCoordinates(_ points: [CGPoint]) -> [CLLocationCoordinate2D] {
        points.map { MKMapPoint(x: $0.x, y: $0.y).coordinate }
    }

    var body: some View {
        let styles = legStyles
        let legs = makeLegs(styles)
        let head = routePosition.flatMap { RouteGeometry.head(along: legs, position: $0) }
        let isAnimated = routePosition != nil

        Map(position: $camera, interactionModes: compact ? [] : [.pan, .zoom]) {
            if !legs.isEmpty {
                MapPolyline(coordinates: toCoordinates(legs.flatMap { $0 }))
                    .stroke(
                        routeColor.opacity(isAnimated ? 0.4 : 1),
                        style: StrokeStyle(lineWidth: compact ? 2 : 3, lineCap: .round, dash: [6, 5])
                    )
            }
            if let head {
                MapPolyline(coordinates: toCoordinates(head.travelled))
                    .stroke(routeColor, style: StrokeStyle(
                        lineWidth: compact ? 3 : 4, lineCap: .round, lineJoin: .round,
                        dash: styles[head.legIndex] == .dashedLine ? [8, 7] : []
                    ))
            }

            ForEach(Array(stops.enumerated()), id: \.element.id) { index, stop in
                Annotation(compact ? "" : stop.title, coordinate: coordinates[index]) {
                    pin(reached: routePosition.map { Double(index) <= $0 + 0.02 } ?? true)
                }
            }

            if let head {
                Annotation("", coordinate: toCoordinates([head.point])[0]) {
                    vehicle(styles[head.legIndex], angle: head.angle)
                }
            }

            if let popup, coordinates.indices.contains(popup.stop) {
                Annotation("", coordinate: coordinates[popup.stop], anchor: .bottom) {
                    PlatformImageView(image: popup.image)
                        .frame(width: 84, height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .padding(3)
                        .background(.white, in: RoundedRectangle(cornerRadius: 10))
                        .shadow(radius: 5)
                        .padding(.bottom, 12)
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
        .mapControlVisibility(compact ? .hidden : .automatic)
        // MapKit has no dark map style of its own: it follows the color scheme.
        .environment(\.colorScheme, theme == .dark ? .dark : .light)
        .onChange(of: stops.map(\.id), initial: true) {
            camera = MapRegionFitter.region(for: coordinates).map { .region($0) } ?? .automatic
        }
    }

    private func pin(reached: Bool) -> some View {
        Circle()
            .fill(reached ? routeColor : Color.gray)
            .frame(width: compact ? 8 : 12, height: compact ? 8 : 12)
            .overlay(Circle().stroke(.white, lineWidth: compact ? 1.5 : 2))
    }

    private func vehicle(_ style: RouteAnimationStyle, angle: CGFloat) -> some View {
        let symbol: String
        switch style {
        case .planeArc: symbol = "airplane"
        case .miniCar: symbol = "car.fill"
        case .train: symbol = "tram.fill"
        case .arrowLine, .dashedLine, .smartAuto: symbol = "arrowtriangle.right.fill"
        }
        // Side-on symbols stay upright; the arrow and plane point where they are going.
        let turns = style != .miniCar && style != .train
        return Image(systemName: symbol)
            .font(.system(size: compact ? 11 : 15, weight: .bold))
            .rotationEffect(turns ? .radians(Double(angle)) : .zero)
            .foregroundStyle(.white)
            .padding(compact ? 4 : 6)
            .background(routeColor, in: Circle())
            .overlay(Circle().stroke(.white, lineWidth: 1.5))
    }

    private var resolvedMapStyle: MapStyle {
        switch theme {
        case .standard, .dark: return .standard(elevation: .flat)
        case .minimal: return .standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll)
        case .satellite: return .hybrid(elevation: .flat)
        }
    }
}
