import SwiftUI

/// Mode 1: Map-First Animated Journey Video & Poster Studio.
struct MapVideoStudioView: View {
    @Environment(GeoTraceStore.self) private var store

    @State private var options = JourneyPlan.Options()
    @State private var look = TripVideoExporter.MapVideoLook()
    @State private var routeColor: Color = .blue

    /// Rebuilt only when something it depends on changes, not on every preview tick.
    @State private var plan: JourneyPlan?
    @State private var days: [Date] = []

    @State private var elapsed: Double = 0
    @State private var isPlaying = false
    @State private var popupImages: [Int: UIImage] = [:]
    @State private var job = ExportJob()

    private struct PlanKey: Equatable {
        var trip: UUID?
        var stops: Int?
        var media: Int?
        var options: JourneyPlan.Options
    }

    private var activeTrip: Trip? {
        store.trip(withID: store.studioTripID) ?? store.trips.first
    }

    var body: some View {
        let trip = activeTrip
        let duration = max(0.1, plan?.timeline.duration ?? 0)
        let state = plan?.timeline.state(at: elapsed)

        NavigationStack {
            VStack(spacing: 8) {
                ExportScaleMap {
                    UnifiedMapView(
                        stops: plan?.trip.stops ?? [],
                        provider: options.provider,
                        theme: look.theme,
                        routeColor: routeColor,
                        routeStyle: options.style,
                        routePosition: state?.routePosition ?? 0,
                        stride: state?.stride ?? 0,
                        popup: state?.showcaseStop.flatMap { stop in popupImages[stop].map { (stop, $0) } },
                        popupStyle: look.popup,
                        cameraFrame: plan?.camera?.frame(at: elapsed),
                        compact: true
                    )
                }
                .aspectRatio(look.aspectRatio.pixelSize, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity)
                .frame(height: 300)
                .padding(.top, 8)

                HStack {
                    Button { isPlaying.toggle() } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill").frame(width: 32, height: 32)
                    }
                    .accessibilityLabel(isPlaying ? "Pause" : "Play")
                    Slider(value: $elapsed, in: 0...duration) { Text("Preview position") }
                    Text("\(Int(duration.rounded()))s")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)
                .disabled(trip == nil)

                controls
            }
            .navigationTitle("Map Video Studio")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: isPlaying ? duration : -1) {
                while isPlaying && !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    let next = elapsed + 0.05
                    elapsed = next >= duration ? 0 : next
                }
            }
            .onChange(of: trip?.id, initial: true) {
                days = trip?.days ?? []
                options.day = nil
            }
            .onChange(of: PlanKey(trip: trip?.id, stops: trip?.stops.count, media: trip?.mediaCount, options: options), initial: true) {
                plan = trip.map { JourneyPlan(trip: $0, options: options) }
                elapsed = 0
            }
            .task(id: plan?.showcases.mapValues(\.id)) {
                popupImages = [:]
                for (stop, point) in (plan?.showcases ?? [:]).sorted(by: { $0.key < $1.key }) {
                    let image = await ThumbnailCache.image(for: point, side: 600, indexer: store.indexer)
                    if Task.isCancelled { return }
                    popupImages[stop] = image
                }
            }
            .onDisappear { isPlaying = false }
        }
    }

    private var controls: some View {
        Form {
            Section {
                Picker("Trip", selection: Binding(get: { activeTrip?.id }, set: { store.studioTripID = $0 })) {
                    if store.trips.isEmpty { Text("No trips yet").tag(UUID?.none) }
                    ForEach(store.trips) { Text($0.title).tag(Optional($0.id)) }
                }
                if days.count > 1 {
                    Picker("Show", selection: $options.day) {
                        Text("Whole trip").tag(Date?.none)
                        ForEach(days, id: \.self) { day in
                            Text(day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())).tag(Optional(day))
                        }
                    }
                }
                Picker("Aspect Ratio", selection: $look.aspectRatio) {
                    ForEach(VideoAspectRatio.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section {
                Picker("Zoom", selection: $options.zoom) {
                    ForEach(MapZoom.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Speed", selection: $options.speed) {
                    ForEach(JourneyPlan.Speed.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Camera")
            } footer: {
                Text(options.zoom.explanation)
            }

            Section {
                if job.isRunning {
                    Button("Cancel Export", role: .destructive) { job.cancel() }
                } else {
                    Button { exportVideo() } label: { Label("Export MP4 Video", systemImage: "film.fill") }
                        .disabled(plan == nil)
                    Button { exportPoster() } label: { Label("Export PNG Poster", systemImage: "photo.fill") }
                        .disabled(plan == nil)
                }
                ExportStatusView(progress: job.progress, message: job.message, url: job.url)
            }

            Section("Route") {
                Picker("Style", selection: $options.style) {
                    ForEach(RouteAnimationStyle.allCases) { Text($0.title).tag($0) }
                }
                ColorPicker("Color", selection: $routeColor, supportsOpacity: false)
            }

            Section {
                Toggle("Show Photos at Stops", isOn: $options.showsPhotos)
                if options.showsPhotos {
                    PopupShapePicker(shape: $look.popup.shape)
                    VStack(alignment: .leading) {
                        Text("Photo Size: \(Int(look.popup.size * 100))%").font(.caption)
                        Slider(value: $look.popup.size, in: 0.6...1.6) { Text("Photo size") }
                    }
                    Stepper("Up to \(options.maxPhotoStops) stops", value: $options.maxPhotoStops, in: 1...60)
                    Toggle("Prefer Video Clips", isOn: $options.prefersClips)
                }
            } footer: {
                Text("The stops with the most photos get one. Clips play without sound.")
            }

            Section("Map") {
                Picker("Provider", selection: $options.provider) {
                    ForEach(MapProvider.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Theme", selection: $look.theme) {
                    ForEach(MapVisualTheme.allCases) { Text($0.rawValue).tag($0) }
                }
            }
        }
    }

    private var exportLook: TripVideoExporter.MapVideoLook {
        var result = look
        result.routeStyle = options.style
        result.provider = options.provider
        result.color = RGBAColor(swiftUIColor: routeColor)
        return result
    }

    private func exportVideo() {
        guard let plan else { return }
        isPlaying = false
        let indexer = store.indexer, exporter = store.videoExporter, look = exportLook

        job.run(named: "GeoTrace-Map", extension: "mp4", status: "Rendering video...", save: { try await exporter.saveVideoToPhotos(url: $0) }) { [job] output in
            var showcases: [Int: ShowcaseMedia] = [:]
            for (stop, point) in plan.showcases {
                try Task.checkCancellation()
                showcases[stop] = await indexer.loadMedia(for: point, side: 720)
            }
            try await exporter.exportMapVideo(plan: plan, look: look, showcases: showcases, outputURL: output) { job.update($0) }
            return nil
        }
    }

    private func exportPoster() {
        guard let plan else { return }
        let indexer = store.indexer, exporter = store.videoExporter, look = exportLook

        job.run(named: "GeoTrace-Poster", extension: "png", status: "Rendering poster...", save: { try await exporter.saveImageToPhotos(url: $0) }) { output in
            var popup: (stop: Int, image: CGImage)?
            if let (stop, point) = plan.showcases.max(by: { $0.key < $1.key }),
               let image = await indexer.loadCGImage(for: point.id, targetSize: CGSize(width: 900, height: 900)) {
                popup = (stop, image)
            }
            try await exporter.exportMapPoster(trip: plan.trip, look: look, popup: popup, outputURL: output)
            return nil
        }
    }
}

private struct PopupShapePicker: View {
    @Binding var shape: PhotoPopupStyle.Shape

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Photo Shape")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PhotoPopupStyle.Shape.allCases) { option in
                        ChoiceTile(title: option.rawValue, symbol: option.symbol, isSelected: option == shape) { shape = option }
                    }
                }
            }
        }
    }
}

/// Icon-and-name button for choosing a visual style.
struct ChoiceTile: View {
    let title: String
    let symbol: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title3).frame(height: 24)
                Text(title).font(.caption2).lineLimit(1)
            }
            .frame(width: 76, height: 60)
            .foregroundStyle(isSelected ? Color.white : .primary)
            .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension MapZoom {
    var explanation: String {
        switch self {
        case .wholeTrip: return "The camera stays still and shows the entire route."
        case .auto: return "Follows you: close in cities, wider between them."
        case .country: return "Follows you with about 900 km in view."
        case .region: return "Follows you with about 150 km in view."
        case .city: return "Follows you with about 14 km in view, wider on long journeys."
        case .street: return "Follows your walks street by street, wider on long journeys."
        }
    }
}
