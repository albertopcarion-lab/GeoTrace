import CoreGraphics
import MapKit
#if canImport(UIKit)
import UIKit
#endif

/// Supplies the map for every exported frame: one still map, or a moving camera stitched from map images
/// that are fetched shortly before they are needed.
final class MapStage {
    struct Look {
        var theme: MapVisualTheme
        var color: RGBAColor
        /// Size of lines, pins and vehicle.
        var scale: CGFloat
    }

    /// A map image and the part of the flat world it covers.
    struct Tile: @unchecked Sendable {
        let image: CGImage
        let world: CGRect
    }

    private let rect: CGRect
    private let look: Look
    private let legStyles: [RouteAnimationStyle]
    private let pins: [Int]

    private let still: MapScene?
    private let path: CameraPath?
    private let shots: [MapShot]
    private var tiles: [Int: Tile] = [:]
    private var pending: [Int: Task<Tile?, Never>] = [:]
    private var current = -1

    static let fps = 30.0
    private static let fadeFrames = 6.0
    /// Images are requested at 2x so street and city names are readable in the video.
    private static let pixelsPerPoint: CGFloat = 2
    /// Bottom edge holding Apple's credit. It is cut off, because it would drift around with the camera,
    /// and drawn once in a fixed place by `FrameRenderer.drawCredit`.
    private static let creditStrip: CGFloat = 34

    /// - Parameter path: nil for a still map of the whole route.
    init(
        coordinates: [CLLocationCoordinate2D], legStyles: [RouteAnimationStyle],
        path: CameraPath?, duration: Double, rect: CGRect, look: Look
    ) async {
        self.rect = rect
        self.look = look
        self.legStyles = legStyles
        self.path = path
        pins = RouteGeometry.pinIndices(for: coordinates.map { ($0.latitude, $0.longitude) })
        if let path {
            still = nil
            let frames = Int((duration * Self.fps).rounded())
            shots = MapShot.plan(path: path, canvas: rect.size, frames: frames, fps: Self.fps)
        } else {
            shots = []
            still = await Self.stillScene(coordinates: coordinates, legStyles: legStyles, pins: pins, rect: rect, look: look)
        }
    }

    deinit { pending.values.forEach { $0.cancel() } }

    /// Call before `scene(at:)`, with times that don't go backwards.
    func prepare(_ time: Double) async {
        guard path != nil else { return }
        let index = shotIndex(at: time)
        guard index != current else { return }
        current = index
        tiles[index] = await request(index).value
        pending[index] = nil
        for old in tiles.keys where old < index - 1 { tiles[old] = nil }
        for next in [index + 1, index + 2] where next < shots.count { _ = request(next) }
    }

    private func request(_ index: Int) -> Task<Tile?, Never> {
        if let running = pending[index] { return running }
        let shot = shots[index], canvas = rect.size, theme = look.theme
        let task = Task { () -> Tile? in
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
                if Task.isCancelled { return nil }
                if let tile = await Self.captureTile(shot, canvas: canvas, theme: theme) { return tile }
            }
            return nil
        }
        pending[index] = task
        return task
    }

    private func shotIndex(at time: Double) -> Int {
        let frame = Int((time * Self.fps).rounded())
        return max(0, (shots.firstIndex { $0.firstFrame > frame } ?? shots.count) - 1)
    }

    func scene(at time: Double) -> MapScene {
        guard let path else { return still ?? emptyScene }
        let view = path.frame(at: time).visibleRect(canvas: rect.size)
        let zoom = rect.width / view.width
        let area = rect
        func place(_ p: CGPoint) -> CGPoint {
            CGPoint(x: area.minX + (p.x - view.minX) * zoom, y: area.maxY - (p.y - view.minY) * zoom)
        }
        func layer(_ tile: Tile, alpha: CGFloat) -> MapScene.Layer {
            let corner = place(CGPoint(x: tile.world.minX, y: tile.world.maxY))
            let size = CGSize(width: tile.world.width * zoom, height: tile.world.height * zoom)
            return MapScene.Layer(image: tile.image, rect: CGRect(origin: corner, size: size), alpha: alpha)
        }

        // Fade between map images so changing labels don't pop
        var layers: [MapScene.Layer] = []
        let index = shotIndex(at: time)
        let previous = tiles[index - 1]
        if let tile = tiles[index] {
            layers.append(layer(tile, alpha: 1))
            let age = (time * Self.fps - Double(shots[index].firstFrame) + 1) / Self.fadeFrames
            if let previous, age < 1 { layers.append(layer(previous, alpha: CGFloat(1 - age))) }
        } else if let previous {
            layers.append(layer(previous, alpha: 1))
        }
        return MapScene(
            layers: layers, rect: rect, points: path.points.map(place), pins: pins,
            legs: path.legs.map { $0.map(place) }, legStyles: legStyles,
            theme: look.theme, color: look.color, scale: look.scale
        )
    }

    private var emptyScene: MapScene {
        MapScene(layers: [], rect: rect, points: [], pins: [], legs: [], legStyles: [],
                 theme: look.theme, color: look.color, scale: look.scale)
    }

    // MARK: Map images

    @MainActor
    private static func snapshot(
        pixelSize: CGSize, theme: MapVisualTheme, configure: (MKMapSnapshotter.Options) -> Void
    ) async -> (image: CGImage, snapshot: MKMapSnapshotter.Snapshot)? {
        let options = MKMapSnapshotter.Options()
        options.size = CGSize(
            width: pixelSize.width / pixelsPerPoint, height: pixelSize.height / pixelsPerPoint + creditStrip
        )
        configure(options)
        switch theme {
        case .satellite:
            options.preferredConfiguration = MKHybridMapConfiguration()
        case .standard, .dark:
            options.preferredConfiguration = MKStandardMapConfiguration()
        case .minimal:
            let config = MKStandardMapConfiguration(emphasisStyle: .muted)
            config.pointOfInterestFilter = .excludingAll
            options.preferredConfiguration = config
        }
        #if canImport(UIKit)
        options.traitCollection = UITraitCollection { traits in
            traits.userInterfaceStyle = theme == .dark ? .dark : .light
            traits.displayScale = pixelsPerPoint
        }
        let snapshotter = MKMapSnapshotter(options: options)
        // A request that never answers must not freeze the export
        let limit = Task { @MainActor in
            try await Task.sleep(nanoseconds: 20_000_000_000)
            snapshotter.cancel()
        }
        defer { limit.cancel() }
        guard let result = try? await snapshotter.start(), let full = result.image.cgImage else {
            return nil
        }
        let kept = CGFloat(full.height) * (1 - creditStrip / options.size.height)
        let crop = CGRect(x: 0, y: 0, width: CGFloat(full.width), height: kept.rounded(.down))
        return (full.cropping(to: crop) ?? full, result)
        #else
        return nil
        #endif
    }

    @MainActor
    private static func captureTile(_ shot: MapShot, canvas: CGSize, theme: MapVisualTheme) async -> Tile? {
        let world = Double(MKMapSize.world.width)
        let pixelSize = CGSize(width: (canvas.width * shot.scale).rounded(), height: (canvas.height * shot.scale).rounded())
        // Routes over the 180th meridian leave 0...1; MapKit wants the start of the area back inside
        let turns = Double(shot.rect.midX).rounded(.down)
        let unitsPerPoint = Double(shot.rect.width) / Double(pixelSize.width / pixelsPerPoint)
        let mapRect = MKMapRect(
            x: (Double(shot.rect.minX) - turns) * world,
            y: Double(shot.rect.minY) * world,
            width: Double(shot.rect.width) * world,
            height: (Double(shot.rect.height) + unitsPerPoint * Double(creditStrip)) * world
        )
        guard let result = await snapshot(pixelSize: pixelSize, theme: theme, configure: { $0.mapRect = mapRect }) else {
            return nil
        }

        // MapKit may adjust the area, so measure what was really drawn
        let centerX = Double(shot.rect.midX) - turns, centerY = Double(shot.rect.midY)
        let step = Double(shot.rect.width) / 4 * (centerX > 0.5 ? -1 : 1)
        let center = result.snapshot.point(for: MKMapPoint(x: centerX * world, y: centerY * world).coordinate)
        let side = result.snapshot.point(for: MKMapPoint(x: (centerX + step) * world, y: centerY * world).coordinate)
        let pointsPerWorld = Double(side.x - center.x) / step
        guard pointsPerWorld.isFinite, pointsPerWorld > 0 else { return nil }
        let width = Double(result.image.width) / Double(pixelsPerPoint) / pointsPerWorld
        let height = Double(result.image.height) / Double(pixelsPerPoint) / pointsPerWorld
        return Tile(image: result.image, world: CGRect(
            x: Double(shot.rect.midX) - Double(center.x) / pointsPerWorld,
            y: centerY - Double(center.y) / pointsPerWorld,
            width: width, height: height
        ))
    }

    // MARK: Still map

    @MainActor
    private static func stillScene(
        coordinates: [CLLocationCoordinate2D], legStyles: [RouteAnimationStyle], pins: [Int], rect: CGRect, look: Look
    ) async -> MapScene {
        var points: [CGPoint] = []
        var layers: [MapScene.Layer] = []
        if let region = MapRegionFitter.region(for: coordinates) {
            if let result = await snapshot(pixelSize: rect.size, theme: look.theme, configure: { $0.region = region }) {
                layers = [MapScene.Layer(image: result.image, rect: rect, alpha: 1)]
                points = project(coordinates, on: result.snapshot, center: region.center).map {
                    CGPoint(x: rect.minX + $0.x * pixelsPerPoint, y: rect.maxY - $0.y * pixelsPerPoint)
                }
            } else {
                // Offline: the route still renders, on a plain background
                points = zip(coordinates, offsets(of: coordinates, from: region.center.longitude)).map { c, offset in
                    CGPoint(
                        x: rect.midX + CGFloat(offset / region.span.longitudeDelta) * rect.width,
                        y: rect.midY + CGFloat((c.latitude - region.center.latitude) / region.span.latitudeDelta) * rect.height
                    )
                }
            }
        }
        let legs = legStyles.indices.map {
            RouteGeometry.leg(from: points[$0], to: points[$0 + 1], style: legStyles[$0], up: 1)
        }
        return MapScene(
            layers: layers, rect: rect, points: points, pins: pins, legs: legs, legStyles: legStyles,
            theme: look.theme, color: look.color, scale: look.scale
        )
    }

    /// Longitude is linear on the map, so measure from the center: `point(for:)` alone
    /// puts stops beyond the 180th meridian on the wrong side.
    @MainActor
    private static func project(
        _ coordinates: [CLLocationCoordinate2D], on snapshot: MKMapSnapshotter.Snapshot, center: CLLocationCoordinate2D
    ) -> [CGPoint] {
        let origin = snapshot.point(for: center)
        let step = center.longitude > 0 ? -1.0 : 1.0
        let neighbor = snapshot.point(for: CLLocationCoordinate2D(latitude: center.latitude, longitude: center.longitude + step))
        let perDegree = Double(neighbor.x - origin.x) / step
        return offsets(of: coordinates, from: center.longitude).enumerated().map { index, offset in
            let level = CLLocationCoordinate2D(latitude: coordinates[index].latitude, longitude: center.longitude)
            return CGPoint(x: origin.x + CGFloat(offset * perDegree), y: snapshot.point(for: level).y)
        }
    }

    /// Degrees east of `center` for each stop, along the route's short way round.
    private static func offsets(of coordinates: [CLLocationCoordinate2D], from center: Double) -> [Double] {
        let lons = RouteGeometry.unwrappedLongitudes(coordinates.map(\.longitude))
        let middle = ((lons.min() ?? 0) + (lons.max() ?? 0)) / 2
        let turns = ((middle - center) / 360).rounded() * 360
        return lons.map { $0 - turns - center }
    }
}
