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

    typealias TileSource = @Sendable (MapShot, CGSize, MapVisualTheme) async -> Tile?

    private let source: TileSource
    private var failuresInARow = 0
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
    /// - Throws: `ExportError.mapUnavailable` when the map servers can't be reached.
    init(
        coordinates: [CLLocationCoordinate2D], legStyles: [RouteAnimationStyle], roads: RoadPaths = RoadPaths(),
        path: CameraPath?, duration: Double, rect: CGRect, look: Look,
        source: @escaping TileSource = { await MapStage.captureTile($0, canvas: $1, theme: $2) }
    ) async throws {
        self.source = source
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
            still = try await Self.stillScene(coordinates: coordinates, legStyles: legStyles, roads: roads, pins: pins, rect: rect, look: look)
        }
    }

    deinit { pending.values.forEach { $0.cancel() } }

    /// Call before `scene(at:)`, with times that go forward, or back a little to redo a part.
    /// - Throws: after three images in a row fail, instead of exporting a video without a map.
    func prepare(_ time: Double) async throws {
        guard path != nil else { return }
        let index = shotIndex(at: time)
        guard index != current else { return }
        current = index
        let task = tiles[index] == nil ? request(index) : Task { nil }
        if tiles[index] == nil { tiles[index] = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() } }
        try Task.checkCancellation()
        failuresInARow = tiles[index] == nil ? failuresInARow + 1 : 0
        // A map that never appeared at all is just as bad at the end of a short video
        if failuresInARow >= min(3, shots.count) { throw TripVideoExporter.ExportError.mapUnavailable }
        pending[index] = nil
        for old in tiles.keys where old < index - 1 { tiles[old] = nil }
        for next in [index + 1, index + 2] where next < shots.count { _ = request(next) }
    }

    private func request(_ index: Int) -> Task<Tile?, Never> {
        if let running = pending[index] { return running }
        let shot = shots[index], canvas = rect.size, theme = look.theme, source = source
        let task = Task { () -> Tile? in
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
                if Task.isCancelled { return nil }
                if let tile = await source(shot, canvas, theme) { return tile }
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
        guard let result = await SnapshotRequest.run(options, limit: 20), let full = result.image.cgImage else {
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
        coordinates: [CLLocationCoordinate2D], legStyles: [RouteAnimationStyle], roads: RoadPaths,
        pins: [Int], rect: CGRect, look: Look
    ) async throws -> MapScene {
        // Every stop followed by the road that leaves it
        let route = MapRegionFitter.route(coordinates, styles: legStyles, roads: roads)
        var points: [CGPoint] = []
        var layers: [MapScene.Layer] = []
        if let region = MapRegionFitter.region(for: route.places) {
            var result = await snapshot(pixelSize: rect.size, theme: look.theme, configure: { $0.region = region })
            if result == nil {
                try Task.checkCancellation()
                result = await snapshot(pixelSize: rect.size, theme: look.theme, configure: { $0.region = region })
            }
            try Task.checkCancellation()
            guard let result else { throw TripVideoExporter.ExportError.mapUnavailable }
            layers = [MapScene.Layer(image: result.image, rect: rect, alpha: 1)]
            points = project(route.places, on: result.snapshot, center: region.center).map {
                CGPoint(x: rect.minX + $0.x * pixelsPerPoint, y: rect.maxY - $0.y * pixelsPerPoint)
            }
        }
        let legs = legStyles.indices.map {
            RouteGeometry.leg(
                from: points[route.stops[$0]], to: points[route.stops[$0 + 1]], style: legStyles[$0], up: 1,
                via: Array(points[(route.stops[$0] + 1)..<route.stops[$0 + 1]])
            )
        }
        return MapScene(
            layers: layers, rect: rect, points: points.isEmpty ? [] : route.stops.map { points[$0] }, pins: pins, legs: legs, legStyles: legStyles,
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

/// One map image request that always ends: with the image, at the time limit, or as soon as the task is cancelled.
/// `MKMapSnapshotter.cancel()` can't be relied on for this, because an unanswered request may then never return.
@MainActor
final class SnapshotRequest {
    private let snapshotter: MKMapSnapshotter
    private var continuation: CheckedContinuation<MKMapSnapshotter.Snapshot?, Never>?
    private var isFinished = false

    private init(_ options: MKMapSnapshotter.Options) {
        snapshotter = MKMapSnapshotter(options: options)
    }

    static func run(_ options: MKMapSnapshotter.Options, limit seconds: Double) async -> MKMapSnapshotter.Snapshot? {
        let request = SnapshotRequest(options)
        let timer = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            request.finish(nil)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { request.start($0) }
        } onCancel: {
            Task { @MainActor in request.finish(nil) }
        }
    }

    private func start(_ continuation: CheckedContinuation<MKMapSnapshotter.Snapshot?, Never>) {
        guard !isFinished else {
            continuation.resume(returning: nil)
            return
        }
        self.continuation = continuation
        snapshotter.start(with: .main) { snapshot, _ in
            MainActor.assumeIsolated { self.finish(snapshot) }
        }
    }

    private func finish(_ snapshot: MKMapSnapshotter.Snapshot?) {
        guard !isFinished else { return }
        isFinished = true
        continuation?.resume(returning: snapshot)
        continuation = nil
        if snapshot == nil { snapshotter.cancel() }
    }
}
