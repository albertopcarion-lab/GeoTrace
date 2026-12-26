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
    /// Roads the route follows where they are known.
    var roads = RoadPaths()
    /// Set to animate the route exactly as the export does; nil draws the whole route.
    var routePosition: Double?
    /// Cycles walked on the current leg.
    var stride = 0.0
    /// Photo shown above a stop while its showcase is active.
    var popup: (stop: Int, image: PlatformImage)?
    var popupStyle = PhotoPopupStyle()
    /// Moving camera; nil fits the whole route.
    var cameraFrame: CameraFrame?
    /// Size of lines and pins, for previews drawn at the exporter's scale.
    var unit: CGFloat = 1
    var homeZones: [HomeZone] = []
    /// False for an overview of unrelated trips: pins only, no line joining them.
    var showsRoute: Bool = true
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
            roads: roads,
            routePosition: routePosition,
            stride: stride,
            popup: popup,
            popupStyle: popupStyle,
            cameraFrame: cameraFrame,
            unit: unit,
            homeZones: homeZones,
            showsRoute: showsRoute,
            compact: compact
        )
    }
}

/// Lays a map out at the exporter's size and shrinks it, so labels, pins and Apple's credit
/// take up as much of the frame as they do in the exported file.
struct ExportScaleMap<Content: View>: View {
    /// Width the shorter side stands for, in export points (1080 pixels = 540 points).
    var shortSide: CGFloat = 540
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { geo in
            let factor = shortSide / max(1, min(geo.size.width, geo.size.height))
            content
                .frame(width: geo.size.width * factor, height: geo.size.height * factor)
                .scaleEffect(1 / factor)
                .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

/// The exporter's walking figure, for the live preview.
struct WalkerBadge: View {
    let stride: Double
    let facesLeft: Bool
    let color: Color
    var unit: CGFloat = 1

    var body: some View {
        let side = FrameRenderer.walkerRadius * 2 * unit
        Canvas { context, size in
            context.withCGContext { ctx in
                // The exporter's origin is bottom-left
                ctx.translateBy(x: 0, y: size.height)
                ctx.scaleBy(x: 1, y: -1)
                FrameRenderer.drawWalker(
                    stride: stride, facesLeft: facesLeft, at: CGPoint(x: size.width / 2, y: size.height / 2),
                    scale: unit, color: RGBAColor(swiftUIColor: color).cgColor, in: ctx
                )
            }
        }
        .frame(width: side, height: side)
    }
}

// MARK: - Built-in Apple MapKit Implementation

private struct AppleMapKitView: View {
    let stops: [TripStop]
    let coordinates: [CLLocationCoordinate2D]
    let theme: MapVisualTheme
    let routeColor: Color
    let routeStyle: RouteAnimationStyle
    let roads: RoadPaths
    let routePosition: Double?
    let stride: Double
    let popup: (stop: Int, image: PlatformImage)?
    let popupStyle: PhotoPopupStyle
    let cameraFrame: CameraFrame?
    let unit: CGFloat
    let homeZones: [HomeZone]
    let showsRoute: Bool
    let compact: Bool

    @State private var camera: MapCameraPosition = .automatic
    @State private var viewSize: CGSize = .zero
    @State private var memory = LegMemory()

    /// Keeps the route between redraws; with roads it has thousands of points.
    private final class LegMemory {
        var places: [Double] = []
        var styles: [RouteAnimationStyle] = []
        var roads = RoadPaths()
        var legs: [[CGPoint]] = []
    }

    private var legStyles: [RouteAnimationStyle] {
        guard showsRoute else { return [] }
        return RouteGeometry.legStyles(for: stops.map { ($0.latitude, $0.longitude) }, style: routeStyle)
    }

    /// Same leg shapes as the exporter, computed in flat map space.
    private func makeLegs(_ styles: [RouteAnimationStyle]) -> [[CGPoint]] {
        guard !styles.isEmpty else { return [] }
        let places = coordinates.flatMap { [$0.latitude, $0.longitude] }
        if memory.places != places || memory.styles != styles || memory.roads != roads {
            // Routes over the 180th meridian continue past the map's edge, which MapKit polylines allow.
            let world = MKMapSize.world.width
            memory.legs = CameraPath.worldLegs(coordinates.map { ($0.latitude, $0.longitude) }, styles: styles, roads: roads)
                .map { $0.map { CGPoint(x: $0.x * world, y: $0.y * world) } }
            (memory.places, memory.styles, memory.roads) = (places, styles, roads)
        }
        return memory.legs
    }

    private func mapPoints(_ points: [CGPoint]) -> [MKMapPoint] {
        points.map { MKMapPoint(x: $0.x, y: $0.y) }
    }

    private func coordinate(_ point: CGPoint) -> CLLocationCoordinate2D {
        let world = MKMapSize.world.width
        let x = point.x - (point.x / world).rounded(.down) * world
        return MKMapPoint(x: x, y: point.y).coordinate
    }

    var body: some View {
        let styles = legStyles
        let legs = makeLegs(styles)
        let head = routePosition.flatMap { RouteGeometry.head(along: legs, position: $0) }
        let isAnimated = routePosition != nil
        let walked = RouteGeometry.stride(
            stride, at: routePosition ?? 0, along: stops.map { ($0.latitude, $0.longitude) }
        )
        // Hundreds of slides at one spot don't need hundreds of pins
        let pins = compact
            ? RouteGeometry.pinIndices(for: coordinates.map { ($0.latitude, $0.longitude) }).evenlySampled(150)
            : Array(stops.indices)

        Map(position: $camera, interactionModes: compact ? [] : [.pan, .zoom]) {
            if !legs.isEmpty {
                MapPolyline(points: mapPoints(legs.flatMap { $0 }))
                    .stroke(
                        routeColor.opacity(isAnimated ? 0.4 : 1),
                        style: StrokeStyle(lineWidth: compact ? 4 * unit : 3, lineCap: .round, dash: compact ? [8 * unit, 6 * unit] : [6, 5])
                    )
            }
            if let head {
                MapPolyline(points: mapPoints(head.travelled))
                    .stroke(routeColor, style: StrokeStyle(
                        lineWidth: compact ? 5.5 * unit : 4, lineCap: .round, lineJoin: .round,
                        dash: styles[head.legIndex] == .dashedLine ? [12 * unit, 11 * unit] : []
                    ))
            }

            ForEach(pins, id: \.self) { index in
                Annotation(compact ? "" : stops[index].title, coordinate: coordinates[index]) {
                    pin(reached: routePosition.map { Double(index) <= $0 + 0.02 } ?? true)
                }
            }

            if let head {
                Annotation("", coordinate: coordinate(head.point)) {
                    if styles[head.legIndex] == .walk {
                        WalkerBadge(stride: walked, facesLeft: head.facesLeft, color: routeColor, unit: unit)
                    } else {
                        vehicle(styles[head.legIndex], angle: head.angle)
                    }
                }
            }

            if let popup, coordinates.indices.contains(popup.stop) {
                Annotation("", coordinate: coordinates[popup.stop], anchor: .bottom) {
                    popupCard(popup.image).padding(.bottom, 20 * unit)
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
        .background {
            GeometryReader { geo in
                Color.clear.onChange(of: geo.size, initial: true) {
                    viewSize = geo.size
                    moveCamera()
                }
            }
        }
        .onChange(of: cameraFrame) { moveCamera() }
        .onChange(of: stops.map(\.id), initial: true) { moveCamera() }
        .onChange(of: roads) { moveCamera() }
    }

    private func moveCamera() {
        guard let cameraFrame, viewSize.width > 0, viewSize.height > 0 else {
            camera = MapRegionFitter.region(
                for: MapRegionFitter.route(coordinates, styles: legStyles, roads: roads).places, followsRoute: showsRoute
            ).map { .region($0) } ?? .automatic
            return
        }
        let world = MKMapSize.world.width
        let view = cameraFrame.visibleRect(canvas: viewSize)
        let turns = view.midX.rounded(.down)   // MapKit wants the start of the area inside the world
        camera = .rect(MKMapRect(
            x: (view.minX - turns) * world, y: view.minY * world, width: view.width * world, height: view.height * world
        ))
    }

    private func popupCard(_ image: PlatformImage) -> some View {
        let layout = popupStyle.layout(imageAspect: image.size.width / max(1, image.size.height))
        return PlatformImageView(image: image)
            .frame(width: layout.photo.width * unit, height: layout.photo.height * unit)
            .clipShape(RoundedRectangle(cornerRadius: layout.photoRadius * unit))
            .padding(.top, layout.photo.minY * unit)
            .frame(width: layout.card.width * unit, height: layout.card.height * unit, alignment: .top)
            .background(.white, in: RoundedRectangle(cornerRadius: layout.cardRadius * unit))
            .shadow(radius: 8 * unit)
    }

    private func pin(reached: Bool) -> some View {
        Circle()
            .fill(reached ? routeColor : Color.gray)
            .frame(width: compact ? (reached ? 14 : 10) * unit : 12, height: compact ? (reached ? 14 : 10) * unit : 12)
            .overlay(Circle().stroke(.white, lineWidth: 2 * unit))
    }

    private func vehicle(_ style: RouteAnimationStyle, angle: CGFloat) -> some View {
        let symbol: String
        switch style {
        case .planeArc: symbol = "airplane"
        case .miniCar: symbol = "car.fill"
        case .train: symbol = "tram.fill"
        case .arrowLine, .dashedLine, .smartAuto, .walk: symbol = "arrowtriangle.right.fill"
        }
        // Side-on symbols stay upright; the arrow and plane point where they are going.
        let turns = style != .miniCar && style != .train
        return Image(systemName: symbol)
            .font(.system(size: compact ? 16 * unit : 15, weight: .bold))
            .rotationEffect(turns ? .radians(Double(angle)) : .zero)
            .foregroundStyle(.white)
            .padding(6 * unit)
            .background(routeColor, in: Circle())
            .overlay(Circle().stroke(.white, lineWidth: 2 * unit))
    }

    private var resolvedMapStyle: MapStyle {
        switch theme {
        case .standard, .dark: return .standard(elevation: .flat)
        case .minimal: return .standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll)
        case .satellite: return .hybrid(elevation: .flat)
        }
    }
}
