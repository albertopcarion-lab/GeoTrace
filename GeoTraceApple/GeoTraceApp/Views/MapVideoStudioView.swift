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
    @State private var progress: Double = 0.35
    @State private var isPlaying: Bool = false

    private var activeTrip: Trip? {
        store.trips.first { $0.id == selectedTripId } ?? store.trips.first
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
                            routeColor: routeColor
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .frame(height: 300)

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
        }
    }
}
