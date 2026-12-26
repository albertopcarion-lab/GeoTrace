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
    /// Photos and clips around the current moment.
    @State private var loader = SlidePreviewLoader()
    @State private var trimming: ClipToTrim?
    @State private var isPicking = false
    @State private var job = ExportJob()

    private struct PlanKey: Equatable {
        var trip: UUID?
        var stops: Int?
        var media: Int?
        var title: String?
        var options: JourneyPlan.Options
        var picks: Set<String>?
        var followsRoads: Bool
    }

    /// Changes that keep the preview where it is.
    private struct DetailsKey: Equatable {
        var roads: RoadPaths
        var trims: [String: ClipTrim]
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
        let popup = plan.flatMap { plan in plan.popupIndex(at: elapsed).map { plan.popups[$0] } }
        let picks = trip.flatMap { store.mapPicks[$0.id.uuidString] }
        let onScreen = player.isPlaying ? popup?.point.id : nil
        let popupTime = popup.map { elapsed - $0.start } ?? 0

        NavigationStack {
            VStack(spacing: 8) {
                ExportScaleMap {
                    UnifiedMapView(
                        stops: plan?.trip.stops ?? [],
                        provider: options.provider,
                        theme: look.theme,
                        routeColor: routeColor,
                        routeStyle: options.style,
                        roads: plan?.roads ?? RoadPaths(),
                        routePosition: state?.routePosition ?? 0,
                        stride: state?.stride ?? 0,
                        popup: popup.flatMap { popup in loader.picture(for: popup.point).map { (popup.stop, UIImage(cgImage: $0)) } },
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
            .onChange(of: PlanKey(trip: trip?.id, stops: trip?.stops.count, media: trip?.mediaCount, title: trip?.title, options: options, picks: picks, followsRoads: store.followsRoads), initial: true) {
                rebuild()
                player.seek(to: 0)
            }
            .onChange(of: DetailsKey(roads: store.shownRoads, trims: store.clipTrims)) { rebuild() }
            .task(id: plan?.roadLegs) { if let legs = plan?.roadLegs { await store.roads.find(legs) } }
            .onChange(of: OverlaysKey(
                extras: store.extras, title: trip.flatMap { store.cardTitles[$0.id.uuidString] }, color: RGBAColor(swiftUIColor: routeColor)
            )) { overlays = plan.map(overlays(for:)) }
            .task(id: nearby(elapsed)) {
                let photoSeconds = options.photoSeconds
                await loader.load(nearby(elapsed), clipLimit: 2, slot: { ShowcasePlan.seconds(for: $0, photoSeconds: photoSeconds) }, indexer: store.indexer)
                if player.isPlaying {
                    loader.setPlaying(onScreen.map { [$0: popupTime] } ?? [:])
                } else if let popup {
                    loader.hold(popup.point.id, at: popupTime)
                }
            }
            .onChange(of: onScreen) { loader.setPlaying(onScreen.map { [$0: popupTime] } ?? [:]) }
            .onChange(of: elapsed) { if !player.isPlaying, let popup { loader.hold(popup.point.id, at: popupTime) } }
            .onChange(of: store.musicOptions.keepsClipSound, initial: true) { loader.playsSound = store.musicOptions.keepsClipSound }
            .sheet(item: $trimming) { clip in
                ClipTrimView(
                    clips: plan?.popups.map(\.point).filter { $0.kind == .video } ?? [],
                    automaticLength: { point in
                        var point = point
                        point.trim = nil
                        return ShowcasePlan.seconds(for: point, photoSeconds: options.photoSeconds)
                    },
                    current: clip.id
                )
            }
            .sheet(isPresented: $isPicking) {
                MediaPickerView(title: "Photos at Each Stop", days: plan.map { MediaDay.stops(in: $0.trip) } ?? [], selection: pickedPhotos)
            }
            .onDisappear {
                player.pause()
                loader.releaseClips()
            }
        }
    }

    private func makePlan() -> JourneyPlan? {
        guard let trip = activeTrip else { return nil }
        var options = options
        options.picks = store.mapPicks[trip.id.uuidString]
        options.followsRoads = store.followsRoads
        return JourneyPlan(trip: trip.trimmed(by: store.clipTrims), options: options, roads: store.roads.paths)
    }

    private func rebuild() {
        plan = makePlan()
        overlays = plan.map(overlays(for:))
    }

    /// The photo on screen and the next few.
    private func nearby(_ time: Double) -> [PhotoPoint] {
        guard let plan, !plan.popups.isEmpty else { return [] }
        let first = plan.lastPopup(startingBy: time) ?? 0
        return plan.popups[first..<min(plan.popups.count, first + 5)].map(\.point)
    }

    /// Starts from the automatic choice; the first change makes it the user's own.
    private var pickedPhotos: Binding<Set<String>> {
        Binding(
            get: {
                activeTrip.flatMap { store.mapPicks[$0.id.uuidString] } ?? Set((plan?.popups ?? []).map(\.point.id))
            },
            set: { if let id = activeTrip?.id.uuidString { store.mapPicks[id] = $0 } }
        )
    }

    /// The photo in the preview right now.
    private var shownClip: String? {
        let time = (overlays?.script ?? VideoScript(main: 0.1, intro: 0, outro: 0)).mainTime(player.elapsed)
        return plan.flatMap { plan in plan.popupIndex(at: time).map { plan.popups[$0].point.id } }
    }

    private func show(_ popup: JourneyPlan.Popup) {
        player.pause()
        player.seek(to: (overlays?.script.intro ?? 0) + popup.start + popup.length / 2)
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

            Section {
                Picker("Style", selection: $options.style) {
                    ForEach(RouteAnimationStyle.allCases) { Text($0.title).tag($0) }
                }
                ColorPicker("Color", selection: $routeColor, supportsOpacity: false)
                RoadsToggle()
            } header: {
                Text("Route")
            } footer: {
                if store.followsRoads { Text(RoadsToggle.explanation) }
            }

            if options.showsPhotos, let trip {
                let isOwn = store.mapPicks[trip.id.uuidString] != nil
                Section {
                    Button { isPicking = true } label: { Label("Choose Photos for Each Stop", systemImage: "photo.stack") }
                    if let popups = plan?.popups, !popups.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 6) {
                                ForEach(popups, id: \.point.id) { popup in
                                    ThumbnailCell(point: popup.point)
                                        .frame(width: 64, height: 64)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                        .overlay(alignment: .topLeading) {
                                            Text("\(popup.stop + 1)")
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 5)
                                                .background(.regularMaterial, in: Capsule())
                                                .padding(3)
                                        }
                                        .onTapGesture { show(popup) }
                                        .contextMenu {
                                            if popup.point.kind == .video {
                                                Button { trimming = ClipToTrim(id: popup.point.id) } label: { Label("Trim Clip", systemImage: "scissors") }
                                            }
                                        }
                                        .accessibilityAddTraits(.isButton)
                                }
                            }
                            .frame(height: 64)
                        }
                    }
                    TrimClipsButton(clips: plan?.popups.map(\.point).filter { $0.kind == .video } ?? [], current: shownClip, trimming: $trimming)
                    if isOwn {
                        Button("Go Back to Automatic", role: .destructive) { store.mapPicks[trip.id.uuidString] = nil }
                    } else {
                        Stepper(options.photosPerStop == 1 ? "1 photo per stop" : "Up to \(options.photosPerStop) photos per stop", value: $options.photosPerStop, in: 1...10)
                        Stepper("Up to \(options.maxPhotoStops) stops", value: $options.maxPhotoStops, in: 1...60)
                        Toggle("Prefer Video Clips", isOn: $options.prefersClips)
                    }
                } header: {
                    Text("Photos on the Map")
                } footer: {
                    Text(isOwn
                        ? "Showing the photos you chose. Tap one to see it in the preview; its number is the stop."
                        : "Chosen automatically: favorites first, at the stops with the most photos. Tap one to see it in the preview; its number is the stop.")
                }
            }

            Section {
                Toggle("Show Photos at Stops", isOn: $options.showsPhotos)
                if options.showsPhotos {
                    PopupShapePicker(shape: $look.popup.shape)
                    VStack(alignment: .leading) {
                        Text("Photo Size: \(Int(look.popup.size * 100))%").font(.caption)
                        Slider(value: $look.popup.size, in: 0.6...1.6) { Text("Photo size") }
                    }
                    VStack(alignment: .leading) {
                        Text("Each Photo: \(options.photoSeconds, specifier: "%.1f") s").font(.caption)
                        Slider(value: $options.photoSeconds, in: 0.6...5, step: 0.2) { Text("Seconds per photo") }
                    }
                }
            } footer: {
                if options.showsPhotos, let popups = plan?.popups {
                    Text("\(popups.count) photos and clips at \(Set(popups.map(\.stop)).count) stops.")
                }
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
        guard let shown = plan else { return }
        player.pause()
        loader.releaseClips()
        let indexer = store.indexer, exporter = store.videoExporter, look = exportLook
        let overlays = overlays(for: shown), sound = SoundPlan(store.musicOptions, library: store.music)
        // As it is now, whatever is changed while the roads are looked up
        let trip = activeTrip?.trimmed(by: store.clipTrims), roads = store.roads
        var options = options
        options.picks = activeTrip.flatMap { store.mapPicks[$0.id.uuidString] }
        options.followsRoads = store.followsRoads
        let chosen = options

        job.run(named: "GeoTrace-Map", extension: "mp4", status: "Rendering video...", save: { try await exporter.saveVideoToPhotos(url: $0) }) { [job] output in
            var plan = shown
            if !shown.roadLegs.isEmpty, let trip {
                job.say("Finding roads...")
                await roads.find(shown.roadLegs, within: 90)
                try Task.checkCancellation()
                plan = JourneyPlan(trip: trip, options: chosen, roads: roads.paths)
                job.say("Rendering video...")
            }
            let result = try await exporter.exportMapVideo(
                plan: plan, look: look, overlays: overlays, sound: sound, outputURL: output,
                load: { await indexer.loadMedia(for: $0, side: 1080) },
                poster: { await indexer.loadCGImage(for: $0.id, targetSize: CGSize(width: 1080, height: 1080)) }
            ) { job.update($0) }
            var notes: [String] = []
            if result.missing > 0 { notes.append("\(result.missing) of \(plan.popups.count) photos couldn't be loaded from iCloud.") }
            if result.stills > 0 { notes.append("Clips shown as photos: \(result.stills).") }
            return notes.isEmpty ? nil : notes.joined(separator: " ")
        }
    }

    private func exportPoster() {
        guard let plan else { return }
        let indexer = store.indexer, exporter = store.videoExporter, look = exportLook

        job.run(named: "GeoTrace-Poster", extension: "png", status: "Rendering poster...", save: { try await exporter.saveImageToPhotos(url: $0) }) { output in
            var popup: (stop: Int, image: CGImage)?
            // First photo of the last stop that has any
            if let last = plan.popups.last(where: { !$0.hasPrevious }),
               let image = await indexer.loadCGImage(for: last.point.id, targetSize: CGSize(width: 900, height: 900)) {
                popup = (last.stop, image)
            }
            try await exporter.exportMapPoster(trip: plan.trip, look: look, roads: plan.roads, popup: popup, outputURL: output)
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
