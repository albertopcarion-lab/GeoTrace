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
    /// Cards and captions for `plan`.
    @State private var overlays: VideoOverlays?

    @State private var player = PreviewPlayer()
    @State private var popupImages: [Int: UIImage] = [:]
    @State private var job = ExportJob()

    private struct PlanKey: Equatable {
        var trip: UUID?
        var stops: Int?
        var media: Int?
        var title: String?
        var options: JourneyPlan.Options
    }

    private struct OverlaysKey: Equatable {
        var extras: VideoExtras
        var title: String?
        var color: RGBAColor
    }

    private var activeTrip: Trip? {
        store.trip(withID: store.studioTripID) ?? store.trips.first
    }

    var body: some View {
        let trip = activeTrip
        let script = overlays?.script ?? VideoScript(main: 0.1, intro: 0, outro: 0)
        let elapsed = script.mainTime(player.elapsed)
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
                .overlay { if let overlays { OverlaysPreview(overlays: overlays, time: player.elapsed) } }
                .aspectRatio(look.aspectRatio.pixelSize, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity)
                .frame(height: 300)
                .padding(.top, 8)

                PreviewControls(player: player)
                .disabled(trip == nil)

                controls
            }
            .navigationTitle("Map Video Studio")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: script.duration, initial: true) { player.duration = script.duration }
            .onChange(of: SoundPlan(store.musicOptions, library: store.music)?.music, initial: true) { _, music in player.setMusic(music) }
            .onChange(of: trip?.id, initial: true) { old, _ in
                days = trip?.year == nil ? trip?.days ?? [] : []
                options.day = nil
                // A year hops between countries; a trip is better seen close up
                if trip?.year != nil { options.zoom = .country } else if old != trip?.id, options.zoom == .country { options.zoom = .auto }
            }
            .onChange(of: PlanKey(trip: trip?.id, stops: trip?.stops.count, media: trip?.mediaCount, title: trip?.title, options: options), initial: true) {
                plan = trip.map { JourneyPlan(trip: $0, options: options) }
                overlays = plan.map(overlays(for:))
                player.seek(to: 0)
            }
            .onChange(of: OverlaysKey(
                extras: store.extras, title: trip.flatMap { store.cardTitles[$0.id.uuidString] }, color: RGBAColor(swiftUIColor: routeColor)
            )) { overlays = plan.map(overlays(for:)) }
            .task(id: plan?.showcases.mapValues(\.id)) {
                popupImages = [:]
                for (stop, point) in (plan?.showcases ?? [:]).sorted(by: { $0.key < $1.key }) {
                    let image = await ThumbnailCache.image(for: point, side: 600, indexer: store.indexer)
                    if Task.isCancelled { return }
                    popupImages[stop] = image
                }
            }
            .onDisappear { player.pause() }
        }
    }

    private func overlays(for plan: JourneyPlan) -> VideoOverlays {
        VideoOverlays(
            trip: cardTrip(plan), main: plan.timeline.duration, extras: store.extras,
            title: store.cardTitles[activeTrip?.id.uuidString ?? ""] ?? "",
            captions: CaptionTrack.journey(plan, style: store.extras.captions), color: RGBAColor(swiftUIColor: routeColor)
        )
    }

    /// Whole trip, or the chosen day with that day's own numbers.
    private func cardTrip(_ plan: JourneyPlan) -> Trip {
        guard let trip = activeTrip else { return plan.trip }
        return options.day.map { trip.limited(to: $0) } ?? trip
    }

    private var controls: some View {
        let trip = activeTrip
        return Form {
            Section {
                TripChooserRow(trip: activeTrip) { store.studioTripID = $0 }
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
                Text("The stops with the most photos get one.")
            }

            TitlesSection(trip: trip)
            MusicSection(followsBeat: false)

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
        player.pause()
        let indexer = store.indexer, exporter = store.videoExporter, look = exportLook
        let overlays = overlays(for: plan), sound = SoundPlan(store.musicOptions, library: store.music)

        job.run(named: "GeoTrace-Map", extension: "mp4", status: "Rendering video...", save: { try await exporter.saveVideoToPhotos(url: $0) }) { [job] output in
            var showcases: [Int: ShowcaseMedia] = [:]
            var posters: [Int: CGImage] = [:]
            for (stop, point) in plan.showcases {
                try Task.checkCancellation()
                showcases[stop] = await indexer.loadMedia(for: point, side: 720)
                if point.kind == .video { posters[stop] = await indexer.loadCGImage(for: point.id, targetSize: CGSize(width: 720, height: 720)) }
            }
            let stills = try await exporter.exportMapVideo(plan: plan, look: look, showcases: showcases, posters: posters, overlays: overlays, sound: sound, outputURL: output) { job.update($0) }
            return stills == 0 ? nil : "\(stills) clip\(stills == 1 ? "" : "s") couldn't be played and \(stills == 1 ? "is" : "are") shown as a photo."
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
