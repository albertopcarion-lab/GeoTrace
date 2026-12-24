import SwiftUI
import AVFoundation

/// Mode 2: Photo & clip slideshow with a draggable, resizable, shape-masked PiP mini-map.
struct PiPSlideshowStudioView: View {
    @Environment(GeoTraceStore.self) private var store

    @State private var featuredIDs: Set<String> = []
    @State private var pipConfig = PiPMiniMapConfig()
    @State private var outlineColor: Color = .white
    @State private var timelineColor: Color = PiPMiniMapConfig().timelineColor.swiftUIColor
    @State private var aspectRatio: VideoAspectRatio = .portrait9x16
    @State private var photoSeconds = 2.5
    @State private var maxClipSeconds = 5.0

    @State private var elapsed: Double = 0
    @State private var isPlaying = false
    @State private var slideImage: (id: String, image: UIImage)?
    @State private var slideClip: (id: String, asset: AVAsset)?
    @State private var dragStart: CGPoint?
    @State private var job = ExportJob()

    private var activeTrip: Trip? {
        store.trip(withID: store.studioTripID) ?? store.trips.first
    }

    /// Imported Android and Takeout points have no image bytes, so only iCloud items can be slides.
    private func media(in trip: Trip?) -> [PhotoPoint] {
        (trip?.allPoints ?? []).filter { $0.source == .iCloudPhotoKit }
    }

    private static func automaticPick(from media: [PhotoPoint]) -> Set<String> {
        let favorites = media.filter(\.isFavorite)
        return Set((favorites.count >= 4 ? favorites : media).evenlySampled(8).map(\.id))
    }

    var body: some View {
        let media = media(in: activeTrip)
        let slides = media.filter { featuredIDs.contains($0.id) }
        let timeline = SlideshowTimeline(durations: slides.map {
            SlideshowTimeline.seconds(for: $0, photoSeconds: photoSeconds, maxClipSeconds: maxClipSeconds)
        })
        let state = timeline.state(at: elapsed)
        let current = slides.indices.contains(state.slide) ? slides[state.slide] : nil

        NavigationStack {
            VStack(spacing: 8) {
                canvas(slides: slides, current: current, state: state)
                    .aspectRatio(aspectRatio.pixelSize, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .frame(maxWidth: .infinity)
                    .frame(height: 300)

                HStack {
                    Button { isPlaying.toggle() } label: {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill").frame(width: 32, height: 32)
                    }
                    .accessibilityLabel(isPlaying ? "Pause" : "Play")
                    Slider(value: $elapsed, in: 0...max(0.1, timeline.duration)) { Text("Preview position") }
                    Text("\(Int(timeline.duration.rounded()))s")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)
                .disabled(slides.isEmpty)

                controls(media: media, slides: slides)
            }
            .navigationTitle("PiP Slideshow Studio")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: activeTrip?.id) {
                featuredIDs = Self.automaticPick(from: media)
                elapsed = 0
            }
            .task(id: isPlaying ? timeline.duration : -1) {
                guard isPlaying else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    let next = elapsed + 0.05
                    elapsed = next >= timeline.duration ? 0 : next
                }
            }
            .task(id: current?.id) { await loadSlide(current) }
            .onDisappear { isPlaying = false }
        }
    }

    // MARK: Preview

    private func canvas(slides: [PhotoPoint], current: PhotoPoint?, state: SlideshowTimeline.State) -> some View {
        GeometryReader { geo in
            let pip = pipConfig.pixelSize(in: geo.size)
            let mask = PiPMaskShape(shape: pipConfig.shape, cornerRadiusRatio: pipConfig.cornerRadiusRatio)

            ZStack {
                Color.black
                if let current, let slideClip, slideClip.id == current.id {
                    SlideClipView(
                        asset: slideClip.asset,
                        startSeconds: ClipWindow.start(
                            clipLength: current.durationSeconds ?? 0,
                            slot: SlideshowTimeline.seconds(for: current, photoSeconds: photoSeconds, maxClipSeconds: maxClipSeconds)
                        ),
                        isPlaying: isPlaying
                    )
                    .id(current.id)
                } else if let slideImage, let current {
                    // Keeps the previous photo up while the next one streams in
                    PlatformImageView(image: slideImage.image)
                        .scaleEffect(slideImage.id == current.id && current.kind == .photo ? 1 + 0.08 * state.slideProgress : 1)
                } else if current != nil {
                    ProgressView().tint(.white)
                } else {
                    Text(activeTrip == nil ? "Sync your photos to begin" : "Pick photos below")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                }

                if !slides.isEmpty {
                    UnifiedMapView(
                        stops: slides.map(TripStop.init(slide:)),
                        provider: pipConfig.mapProvider,
                        theme: pipConfig.mapTheme,
                        routeColor: timelineColor,
                        routeStyle: pipConfig.routeStyle,
                        routePosition: state.routePosition,
                        compact: true
                    )
                    .allowsHitTesting(false)
                    .frame(width: pip.width, height: pip.height)
                    .clipShape(mask)
                    .overlay {
                        if pipConfig.outlineEnabled {
                            mask.stroke(outlineColor, lineWidth: pipConfig.outlineWidth(in: geo.size))
                        }
                    }
                    .opacity(pipConfig.opacity)
                    .contentShape(Rectangle())
                    .position(
                        x: geo.size.width * pipConfig.normalizedCenterX,
                        y: geo.size.height * pipConfig.normalizedCenterY
                    )
                    .gesture(drag(in: geo.size))
                    .accessibilityLabel("Mini-map")
                    .accessibilityHint("Drag to move it in the frame")
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }

    private func drag(in size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                let start = dragStart ?? CGPoint(x: pipConfig.normalizedCenterX, y: pipConfig.normalizedCenterY)
                dragStart = start
                pipConfig.normalizedCenterX = min(0.92, max(0.08, start.x + value.translation.width / max(1, size.width)))
                pipConfig.normalizedCenterY = min(0.92, max(0.08, start.y + value.translation.height / max(1, size.height)))
            }
            .onEnded { _ in dragStart = nil }
    }

    private func loadSlide(_ point: PhotoPoint?) async {
        guard let point else {
            slideImage = nil
            slideClip = nil
            return
        }
        if let image = await ThumbnailCache.image(for: point, side: 1000, indexer: store.indexer), !Task.isCancelled {
            slideImage = (point.id, image)
        }
        if point.kind == .video, let asset = await store.indexer.loadVideoAsset(for: point.id), !Task.isCancelled {
            slideClip = (point.id, asset)
        }
    }

    // MARK: Controls

    private func controls(media: [PhotoPoint], slides: [PhotoPoint]) -> some View {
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

            if !media.isEmpty {
                Section {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 6) {
                            ForEach(media) { picker(for: $0) }
                        }
                        .frame(height: 76)
                    }
                    HStack {
                        Button("Pick for Me") { featuredIDs = Self.automaticPick(from: media) }
                        Spacer()
                        Button("Clear") { featuredIDs = [] }
                            .disabled(slides.isEmpty)
                    }
                    .buttonStyle(.borderless)
                } header: {
                    Text("Photos & Clips (\(slides.count) of \(media.count))")
                }
            }

            Section {
                if job.isRunning {
                    Button("Cancel Export", role: .destructive) { job.cancel() }
                } else {
                    Button { export(slides) } label: { Label("Export PiP Slideshow (MP4)", systemImage: "film.stack.fill") }
                        .disabled(slides.isEmpty)
                }
                ExportStatusView(progress: job.progress, message: job.message, url: job.url)
            }

            Section {
                Stepper("Photos: \(photoSeconds.formatted()) s", value: $photoSeconds, in: 1...6, step: 0.5)
                Stepper("Clips: up to \(maxClipSeconds.formatted()) s", value: $maxClipSeconds, in: 2...15, step: 1)
            } header: {
                Text("Timing")
            } footer: {
                Text("Long clips use their middle section and play without sound.")
            }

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

            Section("Mini-Map & Timeline Style") {
                ColorPicker("Timeline Color", selection: $timelineColor)
                    .onChange(of: timelineColor) { _, newColor in
                        pipConfig.timelineColor = RGBAColor(swiftUIColor: newColor)
                    }
                Picker("Timeline Style", selection: $pipConfig.routeStyle) {
                    ForEach(RouteAnimationStyle.allCases) { style in
                        Text(style.rawValue).tag(style)
                    }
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
            }
        }
    }

    private func picker(for point: PhotoPoint) -> some View {
        let isPicked = featuredIDs.contains(point.id)
        return Button {
            if isPicked { featuredIDs.remove(point.id) } else { featuredIDs.insert(point.id) }
        } label: {
            ThumbnailCell(point: point)
                .frame(width: 72, height: 72)
                .overlay(alignment: .topTrailing) {
                    Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, isPicked ? Color.pink : .clear)
                        .shadow(radius: 2)
                        .padding(4)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(isPicked ? Color.pink : .clear, lineWidth: 2.5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    private func export(_ slides: [PhotoPoint]) {
        isPlaying = false
        let indexer = store.indexer, exporter = store.videoExporter
        let config = pipConfig, ratio = aspectRatio, photo = photoSeconds, clip = maxClipSeconds

        job.run(named: "GeoTrace-PiP", extension: "mp4", status: "Rendering slideshow...", save: { try await exporter.saveVideoToPhotos(url: $0) }) { [job] output in
            var loaded: [TripVideoExporter.Slide] = []
            for point in slides {
                try Task.checkCancellation()
                if let media = await indexer.loadMedia(for: point, side: 1920) {
                    loaded.append(.init(point: point, media: media))
                }
            }
            try await exporter.exportPiPSlideshow(
                slides: loaded, photoSeconds: photo, maxClipSeconds: clip, pipConfig: config,
                aspectRatio: ratio, outputURL: output
            ) { job.update($0) }
        }
    }
}
