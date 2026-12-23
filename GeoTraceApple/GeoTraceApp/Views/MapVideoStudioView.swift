import SwiftUI

/// Mode 1: Map-First Animated Journey Video & Poster Studio.
struct MapVideoStudioView: View {
    @Environment(GeoTraceStore.self) private var store

    @State private var selectedTripId: UUID?
    @State private var routeStyle: RouteAnimationStyle = .smartAuto
    @State private var mapProvider: MapProvider = .auto
    @State private var mapTheme: MapVisualTheme = .standard
    @State private var aspectRatio: VideoAspectRatio = .portrait9x16
    @State private var routeColor: Color = .blue
    @State private var showPhotoPopups: Bool = true
    @State private var progress: Double = 0.0
    @State private var isPlaying: Bool = false

    @State private var isExporting: Bool = false
    @State private var exportProgress: Double = 0
    @State private var exportedURL: URL?
    @State private var exportStatus: String?

    private var activeTrip: Trip? {
        store.trips.first { $0.id == selectedTripId } ?? store.trips.first
    }

    private var activeStopIndex: Int? {
        guard let trip = activeTrip, !trip.stops.isEmpty else { return nil }
        return min(trip.stops.count - 1, Int(progress * Double(trip.stops.count)))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Live Preview Frame
                    ZStack(alignment: .bottom) {
                        UnifiedMapView(
                            stops: activeTrip?.stops ?? [],
                            provider: mapProvider,
                            theme: mapTheme,
                            routeColor: routeColor,
                            activeStopIndex: activeStopIndex
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .frame(height: 290)

                        HStack {
                            Button {
                                isPlaying.toggle()
                            } label: {
                                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                    .padding(8)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                            Slider(value: $progress, in: 0...1)
                        }
                        .padding(12)
                    }
                    .padding(.horizontal)

                    // Export Actions Bar
                    VStack(spacing: 10) {
                        HStack(spacing: 12) {
                            Button {
                                Task { await runVideoExport() }
                            } label: {
                                Label("Export MP4 Video", systemImage: "film.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(activeTrip == nil || isExporting)

                            Button {
                                Task { await runPosterExport() }
                            } label: {
                                Label("PNG Poster", systemImage: "photo.fill")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .disabled(activeTrip == nil || isExporting)
                        }

                        if isExporting {
                            ProgressView(value: exportProgress) {
                                Text("Rendering \(Int(exportProgress * 100))%...")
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
                                Label("Share / Save Exported File", systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.horizontal)

                    // Customization Controls
                    Form {
                        Section("Trip") {
                            Picker("Select Trip", selection: $selectedTripId) {
                                ForEach(store.trips) { trip in
                                    Text(trip.title).tag(Optional(trip.id))
                                }
                            }
                        }

                        Section("Route Animation Style") {
                            Picker("Style", selection: $routeStyle) {
                                ForEach(RouteAnimationStyle.allCases) { style in
                                    Text(style.rawValue).tag(style)
                                }
                            }
                            ColorPicker("Route Color", selection: $routeColor)
                            Toggle("Show Photo/Video Popups at Stops", isOn: $showPhotoPopups)
                        }

                        Section("Map & Export Format") {
                            Picker("Map Provider", selection: $mapProvider) {
                                ForEach(MapProvider.allCases) { p in
                                    Text(p.rawValue).tag(p)
                                }
                            }
                            Picker("Map Theme", selection: $mapTheme) {
                                ForEach(MapVisualTheme.allCases) { t in
                                    Text(t.rawValue).tag(t)
                                }
                            }
                            Picker("Aspect Ratio", selection: $aspectRatio) {
                                ForEach(VideoAspectRatio.allCases) { r in
                                    Text(r.rawValue).tag(r)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                    }
                    .frame(height: 460)
                    .scrollDisabled(true)
                }
            }
            .navigationTitle("Map Video Studio")
            .task(id: isPlaying) {
                while isPlaying {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    progress = (progress + 0.008).truncatingRemainder(dividingBy: 1.0)
                }
            }
        }
    }

    private func loadStopThumbnails(for trip: Trip) async -> [UUID: CGImage] {
        guard showPhotoPopups else { return [:] }
        var map: [UUID: CGImage] = [:]
        for stop in trip.stops {
            if let first = stop.suggestedHighlights.first,
               let img = await store.indexer.loadThumbnail(for: first.id, targetSize: CGSize(width: 480, height: 480)) {
                #if canImport(UIKit)
                if let cg = img.cgImage { map[stop.id] = cg }
                #endif
            }
        }
        return map
    }

    private func runVideoExport() async {
        guard let trip = activeTrip else { return }
        isExporting = true
        exportProgress = 0
        exportedURL = nil
        exportStatus = "Preparing map & stop thumbnails..."

        do {
            let thumbs = await loadStopThumbnails(for: trip)
            let outURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("GeoTrace-Map-\(Int(Date().timeIntervalSince1970)).mp4")
            let url = try await store.videoExporter.exportMapVideo(
                trip: trip,
                routeStyle: routeStyle,
                mapTheme: mapTheme,
                routeColor: RGBAColor(swiftUIColor: routeColor),
                aspectRatio: aspectRatio,
                showPhotoPopups: showPhotoPopups,
                stopThumbnails: thumbs,
                outputURL: outURL
            ) { p in
                exportProgress = p
            }
            try? await store.videoExporter.saveVideoToPhotos(url: url)
            exportedURL = url
            exportStatus = "Saved MP4 to Photos! You can also share it below."
        } catch {
            exportStatus = "Export failed: \(error.localizedDescription)"
        }
        isExporting = false
    }

    private func runPosterExport() async {
        guard let trip = activeTrip else { return }
        isExporting = true
        exportProgress = 0.5
        exportedURL = nil
        exportStatus = "Rendering high-res PNG poster..."

        do {
            let thumbs = await loadStopThumbnails(for: trip)
            let outURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("GeoTrace-Poster-\(Int(Date().timeIntervalSince1970)).png")
            let url = try await store.videoExporter.exportMapPoster(
                trip: trip,
                routeStyle: routeStyle,
                mapTheme: mapTheme,
                routeColor: RGBAColor(swiftUIColor: routeColor),
                aspectRatio: aspectRatio,
                showPhotoPopups: showPhotoPopups,
                stopThumbnails: thumbs,
                outputURL: outURL
            )
            try? await store.videoExporter.saveImageToPhotos(url: url)
            exportedURL = url
            exportStatus = "Saved PNG poster to Photos!"
        } catch {
            exportStatus = "Poster export failed: \(error.localizedDescription)"
        }
        isExporting = false
    }
}
