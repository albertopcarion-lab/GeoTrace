import SwiftUI

/// Mode 2 (Separate Function): Photo Slideshow with Draggable, Resizable, Shape-Masked PiP Mini-Map.
struct PiPSlideshowStudioView: View {
    @Environment(GeoTraceStore.self) private var store

    @State private var selectedTripId: UUID?
    @State private var featuredPhotoIds: Set<String> = []
    @State private var loadedThumbnails: [String: PlatformImage] = [:]
    @State private var pipConfig = PiPMiniMapConfig()
    @State private var outlineColor: Color = .white
    @State private var timelineColor: Color = Color(red: 0.96, green: 0.45, blue: 0.65)
    @State private var aspectRatio: VideoAspectRatio = .portrait9x16
    @State private var currentSlideIndex: Int = 0
    @State private var isPlaying: Bool = true
    @State private var dragStartCenter: CGPoint?

    @State private var isExporting: Bool = false
    @State private var exportProgress: Double = 0
    @State private var exportedURL: URL?
    @State private var exportStatus: String?

    private var activeTrip: Trip? {
        store.trips.first { $0.id == selectedTripId } ?? store.trips.first
    }

    /// Candidate photos from the chosen trip (up to 30 evenly sampled for fast on-demand thumbnail browsing).
    private var candidatePhotos: [PhotoPoint] {
        guard let trip = activeTrip else { return [] }
        let photosOnly = trip.allPoints.filter { $0.kind == .photo }
        guard photosOnly.count > 30 else { return photosOnly }
        let step = max(1, photosOnly.count / 30)
        return stride(from: 0, to: photosOnly.count, by: step).prefix(30).map { photosOnly[$0] }
    }

    private var featuredPoints: [PhotoPoint] {
        let selected = candidatePhotos.filter { featuredPhotoIds.contains($0.id) }
        return selected.isEmpty ? Array(candidatePhotos.prefix(8)) : selected
    }

    private var currentSlidePhoto: PhotoPoint? {
        guard !featuredPoints.isEmpty else { return nil }
        return featuredPoints[currentSlideIndex % featuredPoints.count]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Interactive Slideshow Canvas with Draggable PiP Mini-Map
                    GeometryReader { geo in
                        let shortSide = min(geo.size.width, geo.size.height)
                        let pipW = shortSide * pipConfig.normalizedWidth
                        let pipH = (pipConfig.shape.supportsFreeResize && pipConfig.freeResizeEnabled)
                            ? shortSide * pipConfig.normalizedHeight
                            : pipW

                        ZStack {
                            // Main Photo Slideshow backdrop (real on-demand iCloud photo!)
                            if let current = currentSlidePhoto, let img = loadedThumbnails[current.id] {
                                #if canImport(UIKit)
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: geo.size.width, height: geo.size.height)
                                    .clipped()
                                #elseif canImport(AppKit)
                                Image(nsImage: img)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: geo.size.width, height: geo.size.height)
                                    .clipped()
                                #endif
                            } else {
                                LinearGradient(
                                    colors: [.indigo.opacity(0.75), .purple.opacity(0.55), .pink.opacity(0.45)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                .overlay {
                                    VStack(spacing: 6) {
                                        Image(systemName: "photo.on.rectangle.angled")
                                            .font(.largeTitle)
                                        Text(activeTrip?.title ?? "Pick a Trip & Featured Photos")
                                            .font(.headline)
                                        Text("Drag the PiP mini-map anywhere")
                                            .font(.caption)
                                            .foregroundStyle(.white.opacity(0.8))
                                    }
                                    .foregroundStyle(.white)
                                }
                            }

                            // Draggable, Masked, Outlined PiP Mini-Map
                            let mask = PiPMaskShape(
                                shape: pipConfig.shape,
                                cornerRadiusRatio: pipConfig.cornerRadiusRatio
                            )

                            UnifiedMapView(
                                stops: activeTrip?.stops ?? [],
                                provider: pipConfig.mapProvider,
                                theme: pipConfig.mapTheme,
                                routeColor: timelineColor,
                                activeStopIndex: currentSlideIndex
                            )
                            .allowsHitTesting(false)
                            .frame(width: pipW, height: pipH)
                            .clipShape(mask)
                            .overlay {
                                if pipConfig.outlineEnabled && pipConfig.outlineThickness > 0 {
                                    mask.stroke(outlineColor, lineWidth: pipConfig.outlineThickness)
                                }
                            }
                            .opacity(pipConfig.opacity)
                            .position(
                                x: geo.size.width * pipConfig.normalizedCenterX,
                                y: geo.size.height * pipConfig.normalizedCenterY
                            )
                            .gesture(
                                DragGesture()
                                    .onChanged { value in
                                        let start = dragStartCenter ?? CGPoint(
                                            x: geo.size.width * pipConfig.normalizedCenterX,
                                            y: geo.size.height * pipConfig.normalizedCenterY
                                        )
                                        if dragStartCenter == nil { dragStartCenter = start }
                                        let nx = (start.x + value.translation.width) / max(1, geo.size.width)
                                        let ny = (start.y + value.translation.height) / max(1, geo.size.height)
                                        pipConfig.normalizedCenterX = min(0.92, max(0.08, nx))
                                        pipConfig.normalizedCenterY = min(0.92, max(0.08, ny))
                                    }
                                    .onEnded { _ in
                                        dragStartCenter = nil
                                    }
                            )
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                    }
                    .frame(height: 320)
                    .padding(.horizontal)

                    // Export Button + Progress
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                isPlaying.toggle()
                            } label: {
                                Label(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill")
                            }
                            .buttonStyle(.bordered)

                            Button {
                                Task { await runPiPExport() }
                            } label: {
                                Label("Export PiP Slideshow (MP4)", systemImage: "film.stack.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(featuredPoints.isEmpty || isExporting)
                        }

                        if isExporting {
                            ProgressView(value: exportProgress) {
                                Text("Exporting MP4 \(Int(exportProgress * 100))%...")
                                    .font(.caption)
                            }
                        }

                        if let exportStatus {
                            Text(exportStatus)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if let exportedURL {
                            ShareLink(item: exportedURL) {
                                Label("Share / Save Exported MP4", systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.horizontal)

                    // Featured Photos Horizontal Picker (On-Demand Thumbnails)
                    if !candidatePhotos.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Featured Photos (\(featuredPoints.count) selected)")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Button("Select Top 8") {
                                    featuredPhotoIds = Set(candidatePhotos.prefix(8).map(\.id))
                                }
                                .font(.caption)
                            }
                            .padding(.horizontal)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(candidatePhotos) { pt in
                                        let isPicked = featuredPhotoIds.contains(pt.id)
                                        Button {
                                            if isPicked {
                                                featuredPhotoIds.remove(pt.id)
                                            } else {
                                                featuredPhotoIds.insert(pt.id)
                                            }
                                        } label: {
                                            ZStack(alignment: .topTrailing) {
                                                if let img = loadedThumbnails[pt.id] {
                                                    #if canImport(UIKit)
                                                    Image(uiImage: img)
                                                        .resizable()
                                                        .scaledToFill()
                                                        .frame(width: 68, height: 68)
                                                        .clipped()
                                                    #elseif canImport(AppKit)
                                                    Image(nsImage: img)
                                                        .resizable()
                                                        .scaledToFill()
                                                        .frame(width: 68, height: 68)
                                                        .clipped()
                                                    #endif
                                                } else {
                                                    Rectangle()
                                                        .fill(.secondary.opacity(0.2))
                                                        .frame(width: 68, height: 68)
                                                        .overlay { ProgressView().controlSize(.mini) }
                                                }
                                                Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                                                    .foregroundStyle(isPicked ? .pink : .white)
                                                    .padding(4)
                                            }
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 10)
                                                    .stroke(isPicked ? Color.pink : Color.clear, lineWidth: 2.5)
                                            )
                                        }
                                    }
                                }
                                .padding(.horizontal)
                            }
                        }
                    }

                    // PiP Customization Panel
                    Form {
                        Section("1. Trip & Aspect Ratio") {
                            Picker("Trip", selection: $selectedTripId) {
                                ForEach(store.trips) { trip in
                                    Text(trip.title).tag(Optional(trip.id))
                                }
                            }
                            Picker("Aspect Ratio", selection: $aspectRatio) {
                                ForEach(VideoAspectRatio.allCases) { r in
                                    Text(r.rawValue).tag(r)
                                }
                            }
                            .pickerStyle(.segmented)
                        }

                        Section("2. PiP Shape & Resize") {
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

                        Section("3. Outline & Transparency") {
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
                                Text("PiP Transparency: \(Int(pipConfig.opacity * 100))%")
                                    .font(.caption)
                                Slider(value: $pipConfig.opacity, in: 0.25...1.0)
                            }
                        }

                        Section("4. Mini-Map & Timeline Style") {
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
                    .frame(height: 700)
                    .scrollDisabled(true)
                }
            }
            .navigationTitle("PiP Slideshow Studio")
            .task(id: activeTrip?.id) {
                featuredPhotoIds = Set(candidatePhotos.prefix(8).map(\.id))
                await preloadCandidateThumbnails()
            }
            .task(id: isPlaying) {
                while isPlaying {
                    try? await Task.sleep(nanoseconds: 2_200_000_000)
                    if !featuredPoints.isEmpty {
                        currentSlideIndex = (currentSlideIndex + 1) % featuredPoints.count
                    }
                }
            }
        }
    }

    private func preloadCandidateThumbnails() async {
        for pt in candidatePhotos {
            if loadedThumbnails[pt.id] == nil {
                if let img = await store.indexer.loadThumbnail(for: pt.id, targetSize: CGSize(width: 400, height: 400)) {
                    loadedThumbnails[pt.id] = img
                }
            }
        }
    }

    private func runPiPExport() async {
        let points = featuredPoints
        guard !points.isEmpty else { return }
        isExporting = true
        exportProgress = 0
        exportedURL = nil
        exportStatus = "Loading high-res featured photos from iCloud..."

        var exportPairs: [(PhotoPoint, CGImage)] = []
        for pt in points {
            if let img = await store.indexer.loadThumbnail(for: pt.id, targetSize: CGSize(width: 1440, height: 1440)) {
                #if canImport(UIKit)
                if let cg = img.cgImage { exportPairs.append((pt, cg)) }
                #endif
            }
        }

        guard !exportPairs.isEmpty else {
            exportStatus = "Could not load selected photos from iCloud."
            isExporting = false
            return
        }

        exportStatus = "Rendering PiP Slideshow MP4..."
        do {
            let outURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("GeoTrace-PiP-\(Int(Date().timeIntervalSince1970)).mp4")
            let url = try await store.videoExporter.exportPiPSlideshow(
                photos: exportPairs,
                pipConfig: pipConfig,
                aspectRatio: aspectRatio,
                outputURL: outURL
            ) { p in
                exportProgress = p
            }
            try? await store.videoExporter.saveVideoToPhotos(url: url)
            exportedURL = url
            exportStatus = "Saved PiP Slideshow MP4 to Photos! You can also share it below."
        } catch {
            exportStatus = "Export failed: \(error.localizedDescription)"
        }
        isExporting = false
    }
}
