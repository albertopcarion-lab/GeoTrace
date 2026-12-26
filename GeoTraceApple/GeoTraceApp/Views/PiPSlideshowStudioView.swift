import SwiftUI
import MapKit

/// Mode 2: Photo & clip slideshow with a draggable, resizable, shape-masked PiP mini-map.
struct PiPSlideshowStudioView: View {
    @Environment(GeoTraceStore.self) private var store

    @State private var pipConfig = PiPMiniMapConfig()
    @State private var outlineColor: Color = .white
    @State private var timelineColor: Color = PiPMiniMapConfig().timelineColor.swiftUIColor
    @State private var aspectRatio: VideoAspectRatio = .portrait9x16
    @State private var settings = TripVideoExporter.SlideshowSettings()

    /// Rebuilt only when something it depends on changes, not on every preview tick.
    @State private var show = Show()
    @State private var player = PreviewPlayer()
    @State private var pickProgress: Double?
    @State private var isPicking = false
    @State private var trimming: ClipToTrim?
    @State private var loader = SlidePreviewLoader()
    @State private var dragStart: CGPoint?
    @State private var job = ExportJob()

    private struct Show {
        var days: [MediaDay] = []
        var media: [PhotoPoint] = []
        var slides: [PhotoPoint] = []
        var stops: [TripStop] = []
        var timeline = SlideshowTimeline(durations: [])
        var camera: CameraPath?
        var roads = RoadPaths()
        var roadLegs: [RoadPaths.Leg] = []
        var overlays: VideoOverlays?
        var script: VideoScript { overlays?.script ?? VideoScript(main: timeline.duration, intro: 0, outro: 0) }
    }

    private struct ShowKey: Equatable {
        var trip: UUID?
        var title: String?
        var media: Int?
        var picks: Set<String>?
        var settings: TripVideoExporter.SlideshowSettings
        var zoom: MapZoom
        var provider: MapProvider
        var routeStyle: RouteAnimationStyle
        var extras: VideoExtras
        var cardTitle: String?
        var color: RGBAColor
        var beats: BeatGrid?
        var trims: [String: ClipTrim]
        var followsRoads: Bool
        var roads: RoadPaths
    }

    private var activeTrip: Trip? {
        store.trip(withID: store.studioTripID) ?? store.trips.first
    }

    private var picks: Binding<Set<String>> {
        Binding(
            get: { activeTrip.flatMap { store.slidePicks[$0.id.uuidString] } ?? [] },
            set: { newValue in
                if let id = activeTrip?.id.uuidString { store.slidePicks[id] = newValue }
            }
        )
    }

    private func rebuild() {
        guard let trip = activeTrip?.trimmed(by: store.clipTrims) else {
            show = Show()
            return
        }
        var new = Show()
        new.days = MediaDay.days(in: trip)
        new.media = new.days.flatMap(\.items)
        let picked = store.slidePicks[trip.id.uuidString] ?? SlidePicker.pick(10, from: new.media)
        if store.slidePicks[trip.id.uuidString] == nil && !new.media.isEmpty { store.slidePicks[trip.id.uuidString] = picked }
        new.slides = new.media.filter { picked.contains($0.id) }
        new.stops = new.slides.map(TripStop.init(slide:))
        let beats = store.beatGrid
        new.timeline = settings.timeline(
            for: new.slides, beats: beats, offset: store.extras.showsTitle ? VideoOverlays.intro(beats) : 0
        )
        if !new.slides.isEmpty {
            new.overlays = VideoOverlays(
                trip: trip, main: new.timeline.duration, extras: store.extras,
                title: store.cardTitles[trip.id.uuidString] ?? "",
                captions: CaptionTrack.slideshow(new.slides, in: trip, timeline: new.timeline, style: store.extras.captions),
                color: pipConfig.timelineColor, beats: beats
            )
        }
        new.roads = store.shownRoads
        let route = TripVideoExporter.pipCamera(slides: new.slides, config: pipConfig, timeline: new.timeline, roads: new.roads)
        new.camera = route.path
        if store.followsRoads {
            new.roadLegs = RoadPaths.legs(along: route.coordinates.map { ($0.latitude, $0.longitude) }, styles: route.legStyles)
        }
        show = new
        player.duration = new.script.duration
    }

    /// The current slide, the next one, and the previous while it is still fading out.
    private func needed(_ state: SlideshowTimeline.State) -> [PhotoPoint] {
        var order = [state.slide, state.slide + 1]
        if let from = state.transition?.from, from < state.slide { order.append(from) }
        return order.filter(show.slides.indices.contains).map { show.slides[$0] }
    }

    var body: some View {
        let trip = activeTrip
        let slides = show.slides
        let elapsed = show.script.mainTime(player.elapsed)
        let state = show.timeline.state(at: elapsed)
        let needed = needed(state)
        let isMoving = player.isPlaying && show.script.card(at: player.elapsed)?.card != .ending
        let onScreen: Set<String> = isMoving
            ? Set([state.slide, state.transition?.to ?? state.slide].filter(slides.indices.contains).map { slides[$0].id }) : []

        NavigationStack {
            VStack(spacing: 8) {
                canvas(state: state, elapsed: elapsed)
                    .aspectRatio(aspectRatio.pixelSize, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .frame(maxWidth: .infinity)
                    .frame(height: 300)
                    .padding(.top, 8)

                PreviewControls(player: player)
                .disabled(slides.isEmpty)

                controls
            }
            .navigationTitle("PiP Slideshow Studio")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: ShowKey(
                trip: trip?.id, title: trip?.title, media: trip?.mediaCount,
                picks: trip.flatMap { store.slidePicks[$0.id.uuidString] },
                settings: settings, zoom: pipConfig.zoom, provider: pipConfig.mapProvider, routeStyle: pipConfig.routeStyle,
                extras: store.extras, cardTitle: trip.flatMap { store.cardTitles[$0.id.uuidString] },
                color: pipConfig.timelineColor, beats: store.beatGrid, trims: store.clipTrims,
                followsRoads: store.followsRoads, roads: store.shownRoads
            ), initial: true) { rebuild() }
            .task(id: show.roadLegs) { await store.roads.find(show.roadLegs) }
            .onChange(of: trip?.id) { player.seek(to: 0) }
            .onChange(of: SoundPlan(store.musicOptions, library: store.music)?.music, initial: true) { _, music in player.setMusic(music) }
            .onChange(of: store.musicOptions.keepsClipSound, initial: true) { loader.playsSound = store.musicOptions.keepsClipSound }
            .task(id: store.quickVideo) { await makeQuickVideo() }
            .onChange(of: onScreen) { loader.setPlaying(clipTimes(onScreen, at: elapsed)) }
            .onChange(of: elapsed) {
                if !player.isPlaying, slides.indices.contains(state.slide) { loader.hold(slides[state.slide].id, at: state.slideTime) }
            }
            .sheet(item: $trimming) { clip in
                ClipTrimView(
                    clips: show.slides.filter { $0.kind == .video },
                    automaticLength: { point in
                        var point = point
                        point.trim = nil
                        return SlideshowTimeline.seconds(for: point, photoSeconds: settings.photoSeconds, maxClipSeconds: settings.maxClipSeconds)
                    },
                    current: clip.id
                )
            }
            .sheet(isPresented: $isPicking) {
                MediaPickerView(title: trip?.title ?? "", days: show.days, selection: picks)
            }
            .task(id: needed) {
                let settings = settings
                await loader.load(needed, slot: {
                    SlideshowTimeline.seconds(for: $0, photoSeconds: settings.photoSeconds, maxClipSeconds: settings.maxClipSeconds)
                }, indexer: store.indexer)
                if player.isPlaying {
                    loader.setPlaying(clipTimes(onScreen, at: elapsed))
                } else if slides.indices.contains(state.slide) {
                    loader.hold(slides[state.slide].id, at: state.slideTime)
                }
            }
            .onDisappear {
                player.pause()
                loader.releaseClips()
            }
        }
    }

    /// Seconds since each of these slides appeared.
    private func clipTimes(_ ids: Set<String>, at time: Double) -> [String: Double] {
        var times: [String: Double] = [:]
        for index in show.slides.indices where ids.contains(show.slides[index].id) {
            times[show.slides[index].id] = time - show.timeline.start(of: index)
        }
        return times
    }

    // MARK: Preview

    private func canvas(state: SlideshowTimeline.State, elapsed: Double) -> some View {
        GeometryReader { geo in
            let pip = pipConfig.pixelSize(in: geo.size)
            let mask = PiPMaskShape(shape: pipConfig.shape, cornerRadiusRatio: pipConfig.cornerRadiusRatio)

            ZStack {
                Color.black
                if show.slides.isEmpty {
                    Text(activeTrip == nil ? "Sync your photos to begin" : "Choose photos below")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                } else {
                    SlidesPreview(loader: loader, slides: show.slides, state: state, transition: settings.transition)
                    if show.slides.indices.contains(state.slide), !loader.isLoaded(show.slides[state.slide]) {
                        ProgressView().tint(.white)
                    }

                    ExportScaleMap(shortSide: 540 * min(pip.width, pip.height) / max(1, min(geo.size.width, geo.size.height))) {
                        UnifiedMapView(
                            stops: show.stops,
                            provider: pipConfig.mapProvider,
                            theme: pipConfig.mapTheme,
                            routeColor: timelineColor,
                            routeStyle: pipConfig.routeStyle,
                            roads: show.roads,
                            routePosition: state.routePosition,
                            stride: state.stride,
                            cameraFrame: show.camera?.frame(at: elapsed),
                            unit: TripVideoExporter.pipScale(for: pipConfig) / 2,
                            compact: true
                        )
                    }
                    .allowsHitTesting(false)
                    .frame(width: pip.width, height: pip.height)
                    .clipShape(mask)
                    .overlay {
                        if pipConfig.outlineEnabled {
                            mask.stroke(outlineColor, lineWidth: pipConfig.outlineWidth(in: geo.size))
                        }
                    }
                    .opacity(pipConfig.opacity * (1 - (show.script.card(at: player.elapsed)?.alpha ?? 0)))
                    .contentShape(Rectangle())
                    .position(pipConfig.center(in: geo.size))
                    .gesture(drag(in: geo.size))
                    .accessibilityLabel("Mini-map")
                    .accessibilityHint("Drag to move it in the frame")

                    if let overlays = show.overlays { OverlaysPreview(overlays: overlays, time: player.elapsed) }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }

    private func drag(in size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                let start = dragStart ?? pipConfig.center(in: size)
                dragStart = start
                pipConfig.normalizedCenterX = min(1, max(0, (start.x + value.translation.width) / max(1, size.width)))
                pipConfig.normalizedCenterY = min(1, max(0, (start.y + value.translation.height) / max(1, size.height)))
            }
            .onEnded { _ in dragStart = nil }
    }

    // MARK: Controls

    private var controls: some View {
        let media = show.media, slides = show.slides
        return Form {
            Section {
                TripChooserRow(trip: activeTrip) { store.studioTripID = $0 }
                Picker("Aspect Ratio", selection: $aspectRatio) {
                    ForEach(VideoAspectRatio.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section {
                Button { isPicking = true } label: {
                    Label("Choose Photos & Clips", systemImage: "photo.on.rectangle.angled")
                }
                .disabled(media.isEmpty)
                if !slides.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 6) {
                            ForEach(Array(slides.enumerated()), id: \.element.id) { index, point in
                                thumbnail(point, index: index)
                            }
                        }
                        .frame(height: 64)
                    }
                }
                TrimClipsButton(
                    clips: slides.filter { $0.kind == .video },
                    current: slides.indices.contains(shownSlide) ? slides[shownSlide].id : nil, trimming: $trimming
                )
                HStack {
                    AutoPickMenu(media: media, selection: picks)
                    Spacer()
                    Button("Clear") { picks.wrappedValue = [] }.disabled(slides.isEmpty)
                }
                .buttonStyle(.borderless)
            } header: {
                Text("\(slides.count.formatted()) of \(media.count.formatted()) Selected")
            } footer: {
                Text(media.isEmpty && activeTrip != nil
                    ? "This trip has no iPhone photos. Imported Android and Takeout items carry only their locations."
                    : "Use as many or as few as you like. Tap one here to see it.")
            }

            Section {
                if let pickProgress {
                    ProgressView(value: pickProgress) { Text("Choosing your best photos...").font(.caption) }
                } else if let trip = activeTrip {
                    QuickVideoMenu(trip: trip)
                }
            } footer: {
                Text("Picks the best photos from the whole trip and sets everything up. You can still change anything.")
            }

            Section("Transition") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(SlideTransition.allCases) { style in
                            ChoiceTile(title: style.rawValue, symbol: style.symbol, isSelected: style == settings.transition) {
                                settings.transition = style
                                demonstrateTransition()
                            }
                        }
                    }
                }
                if settings.transition != .none {
                    Stepper("Length: \(settings.transitionSeconds.formatted(.number.precision(.fractionLength(1)))) s",
                            value: $settings.transitionSeconds, in: 0.2...1.2, step: 0.1)
                }
            }

            Section {
                if job.isRunning {
                    Button("Cancel Export", role: .destructive) { job.cancel() }
                } else {
                    Button { export() } label: { Label("Export PiP Slideshow (MP4)", systemImage: "film.stack.fill") }
                        .disabled(slides.isEmpty)
                }
                ExportStatusView(progress: job.progress, message: job.message, url: job.url)
            }

            Section {
                Stepper("Photos: \(settings.photoSeconds.formatted(.number.precision(.fractionLength(0...2)))) s",
                        value: $settings.photoSeconds, in: 0.25...10, step: 0.25)
                Stepper("Clips: up to \(settings.maxClipSeconds.formatted(.number.precision(.fractionLength(0...1)))) s",
                        value: $settings.maxClipSeconds, in: 1...30, step: 1)
                Menu("Fit Total Length To…") {
                    ForEach([15, 30, 60, 90, 180], id: \.self) { seconds in
                        Button(PreviewControls.length(Double(seconds))) { fit(to: Double(seconds)) }
                    }
                }
                .disabled(slides.isEmpty)
            } header: {
                Text("Timing")
            } footer: {
                Text("Total \(PreviewControls.length(show.script.duration)). Long clips use their middle section unless you trim them.")
            }

            TitlesSection(trip: activeTrip)
            MusicSection()

            Section("PiP Shape & Resize") {
                Picker("Shape", selection: $pipConfig.shape) {
                    ForEach(PiPShape.allCases) { shape in
                        Text(shape.rawValue).tag(shape)
                    }
                }
                .pickerStyle(.segmented)

                if pipConfig.shape.supportsFreeResize {
                    Toggle("Free Resize (Width × Height)", isOn: $pipConfig.freeResizeEnabled)
                    VStack(alignment: .leading) {
                        Text("Corner Radius: \(Int(pipConfig.cornerRadiusRatio * 100))%")
                            .font(.caption)
                        Slider(value: $pipConfig.cornerRadiusRatio, in: 0...0.45)
                    }
                }

                VStack(alignment: .leading) {
                    Text(pipConfig.shape.supportsFreeResize && pipConfig.freeResizeEnabled ? "Width" : "Size")
                        .font(.caption)
                    Slider(value: $pipConfig.normalizedWidth, in: 0.16...0.55)
                }

                if pipConfig.shape.supportsFreeResize && pipConfig.freeResizeEnabled {
                    VStack(alignment: .leading) {
                        Text("Height")
                            .font(.caption)
                        Slider(value: $pipConfig.normalizedHeight, in: 0.16...0.55)
                    }
                }
            }

            Section("Outline & Opacity") {
                Toggle("Show Outline", isOn: $pipConfig.outlineEnabled)
                if pipConfig.outlineEnabled {
                    ColorPicker("Outline Color", selection: $outlineColor)
                        .onChange(of: outlineColor) { _, newColor in
                            pipConfig.outlineColor = RGBAColor(swiftUIColor: newColor)
                        }
                    VStack(alignment: .leading) {
                        Text("Outline Thickness: \(Int(pipConfig.outlineThickness)) pt")
                            .font(.caption)
                        Slider(value: $pipConfig.outlineThickness, in: 1...12, step: 0.5)
                    }
                }
                VStack(alignment: .leading) {
                    Text("Opacity: \(Int(pipConfig.opacity * 100))%")
                        .font(.caption)
                    Slider(value: $pipConfig.opacity, in: 0.25...1.0)
                }
            }

            Section {
                ColorPicker("Timeline Color", selection: $timelineColor)
                    .onChange(of: timelineColor) { _, newColor in
                        pipConfig.timelineColor = RGBAColor(swiftUIColor: newColor)
                    }
                Picker("Timeline Style", selection: $pipConfig.routeStyle) {
                    ForEach(RouteAnimationStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                Picker("Map Zoom", selection: $pipConfig.zoom) {
                    ForEach(MapZoom.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Map Type", selection: $pipConfig.mapProvider) {
                    ForEach(MapProvider.allCases) { provider in
                        Text(provider.rawValue).tag(provider)
                    }
                }
                Picker("Map Theme", selection: $pipConfig.mapTheme) {
                    ForEach(MapVisualTheme.allCases) { theme in
                        Text(theme.rawValue).tag(theme)
                    }
                }
                RoadsToggle()
            } header: {
                Text("Mini-Map & Timeline Style")
            } footer: {
                if store.followsRoads { Text(RoadsToggle.explanation) }
            }
        }
    }

    private var shownSlide: Int { show.timeline.state(at: show.script.mainTime(player.elapsed)).slide }

    private func thumbnail(_ point: PhotoPoint, index: Int) -> some View {
        Button {
            player.pause()
            // Just past the transition, where the slide stands alone
            player.seek(to: show.script.intro + show.timeline.start(of: index) + show.timeline.durations[index] * 0.5)
        } label: {
            ThumbnailCell(point: point)
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if point.kind == .video {
                Button { trimming = ClipToTrim(id: point.id) } label: { Label("Trim Clip", systemImage: "scissors") }
            }
        }
    }

    /// Plays from shortly before a cut, to show the chosen style.
    private func demonstrateTransition() {
        guard show.slides.count > 1 else { return }
        let cut = max(1, min(show.slides.count - 1, show.timeline.state(at: show.script.mainTime(player.elapsed)).slide + 1))
        player.seek(to: show.script.intro + max(0, show.timeline.start(of: cut) - 0.8))
        player.play()
    }

    /// Shares the target length out over the photos; clips are shortened only when they alone would overrun it.
    private func fit(to total: Double) {
        let target = max(1, total - show.script.intro - show.script.outro)
        let photos = show.slides.filter { $0.kind == .photo }.count
        let clips = show.slides.filter { $0.kind == .video }
        func clipTotal(_ limit: Double) -> Double {
            clips.reduce(0) { $0 + SlideshowTimeline.seconds(for: $1, photoSeconds: 1, maxClipSeconds: limit) }
        }
        let share = target / Double(max(1, show.slides.count))
        var limit = settings.maxClipSeconds
        if clipTotal(limit) + Double(photos) * 0.5 > target { limit = min(limit, max(1, share)) }
        settings.maxClipSeconds = limit
        if photos > 0 {
            settings.photoSeconds = min(10, max(0.25, (target - clipTotal(limit)) / Double(photos)))
        }
    }

    /// Fills in the studio for a "make a video for me" request.
    private func makeQuickVideo() async {
        guard let request = store.quickVideo, let trip = store.trip(withID: request.tripID) else { return }
        player.pause()
        pickProgress = 0
        defer { pickProgress = nil }
        let pace = SmartPicker.pace(seconds: request.seconds)
        let groups = SmartPicker.groups(pace.slides, from: MediaDay.days(in: trip).flatMap(\.items))
        let picked = await PhotoScorer.best(of: groups, indexer: store.indexer) { pickProgress = $0 }
        guard !Task.isCancelled, !picked.isEmpty else {
            if !Task.isCancelled { store.quickVideo = nil }
            return
        }

        store.slidePicks[trip.id.uuidString] = picked
        settings.transition = .mix
        settings.photoSeconds = min(4, max(0.5, pace.photoSeconds))
        settings.maxClipSeconds = max(2, pace.photoSeconds.rounded(.up))
        pipConfig.routeStyle = .smartAuto
        pipConfig.zoom = trip.year == nil ? .auto : .country
        store.extras.showsTitle = true
        store.extras.showsEnding = true
        player.seek(to: 0)
        player.play()
        store.quickVideo = nil
    }

    private func export() {
        player.pause()
        loader.releaseClips()
        let roads = store.roads, legs = show.roadLegs
        let indexer = store.indexer, exporter = store.videoExporter
        let slides = show.slides, timeline = show.timeline, settings = settings, config = pipConfig, ratio = aspectRatio
        let overlays = show.overlays, sound = SoundPlan(store.musicOptions, library: store.music)

        job.run(named: "GeoTrace-PiP", extension: "mp4", status: "Rendering slideshow...", save: { try await exporter.saveVideoToPhotos(url: $0) }) { [job] output in
            if !legs.isEmpty {
                job.say("Finding roads...")
                await roads.find(legs, within: 90)
                try Task.checkCancellation()
                job.say("Rendering slideshow...")
            }
            let missing = try await exporter.exportPiPSlideshow(
                slides: slides, settings: settings, timeline: timeline, pipConfig: config,
                roads: legs.isEmpty ? RoadPaths() : roads.paths, aspectRatio: ratio,
                overlays: overlays, sound: sound, outputURL: output,
                load: { await indexer.loadMedia(for: $0, side: 1920) },
                poster: { await indexer.loadCGImage(for: $0.id, targetSize: CGSize(width: 1920, height: 1920)) }
            ) { job.update($0) }
            return missing == 0 ? nil : "\(missing) of \(slides.count) items couldn't be loaded from iCloud."
        }
    }
}
