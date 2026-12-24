import SwiftUI

/// Mode 1: Map-First Animated Journey Video & Poster Studio.
struct MapVideoStudioView: View {
    @Environment(GeoTraceStore.self) private var store

    @State private var routeStyle: RouteAnimationStyle = .smartAuto
    @State private var mapProvider: MapProvider = .auto
    @State private var mapTheme: MapVisualTheme = .standard
    @State private var aspectRatio: VideoAspectRatio = .portrait9x16
    @State private var routeColor: Color = .blue
    @State private var showPopups = true
    @State private var preferClips = true

    @State private var elapsed: Double = 0
    @State private var isPlaying = false
    @State private var popupImages: [Int: UIImage] = [:]
    @State private var job = ExportJob()

    private var activeTrip: Trip? {
        store.trip(withID: store.studioTripID) ?? store.trips.first
    }

    var body: some View {
        let trip = activeTrip
        let plan = showPopups ? trip.map { ShowcasePlan.items(for: $0, preferClips: preferClips) } ?? [:] : [:]
        let timeline = JourneyTimeline(
            stopCount: trip?.stops.count ?? 0, dwellSeconds: plan.mapValues(ShowcasePlan.seconds(for:))
        )
        let state = timeline.state(at: elapsed)

        NavigationStack {
            VStack(spacing: 8) {
                UnifiedMapView(
                    stops: trip?.stops ?? [],
                    provider: mapProvider,
                    theme: mapTheme,
                    routeColor: routeColor,
                    routeStyle: routeStyle,
                    routePosition: state.routePosition,
                    popup: state.showcaseStop.flatMap { stop in popupImages[stop].map { (stop, $0) } },
                    compact: true
                )
                .aspectRatio(aspectRatio.pixelSize, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity)
                .frame(height: 300)

                HStack {
                    Button { isPlaying.toggle() } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill").frame(width: 32, height: 32)
                    }
                    .accessibilityLabel(isPlaying ? "Pause" : "Play")
                    Slider(value: $elapsed, in: 0...timeline.duration) { Text("Preview position") }
                    Text("\(Int(timeline.duration.rounded()))s")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)
                .disabled(trip == nil)

                controls(plan: plan)
            }
            .navigationTitle("Map Video Studio")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: isPlaying ? timeline.duration : -1) {
                while isPlaying && !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    let next = elapsed + 0.05
                    elapsed = next >= timeline.duration ? 0 : next
                }
            }
            .task(id: plan.mapValues(\.id)) {
                popupImages = [:]
                elapsed = 0
                for (stop, point) in plan.sorted(by: { $0.key < $1.key }) {
                    let image = await ThumbnailCache.image(for: point, side: 300, indexer: store.indexer)
                    if Task.isCancelled { return }
                    popupImages[stop] = image
                }
            }
            .onDisappear { isPlaying = false }
        }
    }

    private func controls(plan: [Int: PhotoPoint]) -> some View {
        Form {
            Section {
                Picker("Trip", selection: Binding(get: { activeTrip?.id }, set: { store.studioTripID = $0 })) {
                    if store.trips.isEmpty { Text("No trips yet").tag(UUID?.none) }
                    ForEach(store.trips) { Text($0.title).tag(Optional($0.id)) }
                }
                Picker("Aspect Ratio", selection: $aspectRatio) {
                    ForEach(VideoAspectRatio.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section {
                if job.isRunning {
                    Button("Cancel Export", role: .destructive) { job.cancel() }
                } else {
                    Button { exportVideo(plan: plan) } label: { Label("Export MP4 Video", systemImage: "film.fill") }
                        .disabled(activeTrip == nil)
                    Button { exportPoster(plan: plan) } label: { Label("Export PNG Poster", systemImage: "photo.fill") }
                        .disabled(activeTrip == nil)
                }
                ExportStatusView(progress: job.progress, message: job.message, url: job.url)
            }

            Section("Route") {
                Picker("Style", selection: $routeStyle) {
                    ForEach(RouteAnimationStyle.allCases) { Text($0.rawValue).tag($0) }
                }
                ColorPicker("Color", selection: $routeColor, supportsOpacity: false)
            }

            Section {
                Toggle("Show Photos at Stops", isOn: $showPopups)
                if showPopups {
                    Toggle("Prefer Video Clips", isOn: $preferClips)
                }
            } footer: {
                Text("Up to \(ShowcasePlan.maxStops) stops with the most photos get a popup. Clips play without sound.")
            }

            Section("Map") {
                Picker("Provider", selection: $mapProvider) {
                    ForEach(MapProvider.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Theme", selection: $mapTheme) {
                    ForEach(MapVisualTheme.allCases) { Text($0.rawValue).tag($0) }
                }
            }
        }
    }

    private func exportVideo(plan: [Int: PhotoPoint]) {
        guard let trip = activeTrip else { return }
        isPlaying = false
        let indexer = store.indexer, exporter = store.videoExporter
        let style = routeStyle, provider = mapProvider, theme = mapTheme, ratio = aspectRatio
        let color = RGBAColor(swiftUIColor: routeColor)

        job.run(named: "GeoTrace-Map", extension: "mp4", status: "Rendering video...", save: { try await exporter.saveVideoToPhotos(url: $0) }) { [job] output in
            var showcases: [Int: (media: ShowcaseMedia, seconds: Double)] = [:]
            for (stop, point) in plan {
                try Task.checkCancellation()
                if let media = await indexer.loadMedia(for: point, side: 720) {
                    showcases[stop] = (media, ShowcasePlan.seconds(for: point))
                }
            }
            try await exporter.exportMapVideo(
                trip: trip, routeStyle: style, mapProvider: provider, mapTheme: theme, routeColor: color,
                aspectRatio: ratio, showcases: showcases, outputURL: output
            ) { job.update($0) }
        }
    }

    private func exportPoster(plan: [Int: PhotoPoint]) {
        guard let trip = activeTrip else { return }
        let indexer = store.indexer, exporter = store.videoExporter
        let style = routeStyle, provider = mapProvider, theme = mapTheme, ratio = aspectRatio
        let color = RGBAColor(swiftUIColor: routeColor)

        job.run(named: "GeoTrace-Poster", extension: "png", status: "Rendering poster...", save: { try await exporter.saveImageToPhotos(url: $0) }) { output in
            var popup: (stop: Int, image: CGImage)?
            if let (stop, point) = plan.max(by: { $0.key < $1.key }),
               let image = await indexer.loadCGImage(for: point.id, targetSize: CGSize(width: 900, height: 900)) {
                popup = (stop, image)
            }
            try await exporter.exportMapPoster(
                trip: trip, routeStyle: style, mapProvider: provider, mapTheme: theme, routeColor: color,
                aspectRatio: ratio, popup: popup, outputURL: output
            )
        }
    }
}
