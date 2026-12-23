import SwiftUI

/// Mode 2 (Separate Function): Photo Slideshow with Draggable, Resizable, Shape-Masked PiP Mini-Map.
///
/// Users pick a trip -> pick featured photos/clips -> customize the PiP mini-map:
/// - Free drag position
/// - Shapes: Circle, Rounded Square (proportional + free WxH resize), Star, Sakura
/// - Outline toggle, color picker, thickness
/// - PiP transparency
/// - Timeline color, route style, and map provider (Google / Apple / AMap)
struct PiPSlideshowStudioView: View {
    @Environment(GeoTraceStore.self) private var store

    @State private var selectedTripId: UUID?
    @State private var featuredPhotoIds: Set<String> = []
    @State private var pipConfig = PiPMiniMapConfig()
    @State private var outlineColor: Color = .white
    @State private var timelineColor: Color = Color(red: 0.96, green: 0.45, blue: 0.65)
    @State private var aspectRatio: VideoAspectRatio = .portrait9x16
    @State private var currentSlideIndex: Int = 0
    @State private var dragStartCenter: CGPoint?

    private var activeTrip: Trip? {
        store.trips.first { $0.id == selectedTripId } ?? store.trips.first
    }

    private var featuredPoints: [PhotoPoint] {
        guard let trip = activeTrip else { return [] }
        let selected = trip.allPoints.filter { featuredPhotoIds.contains($0.id) }
        return selected.isEmpty ? Array(trip.allPoints.prefix(8)) : selected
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
                            // Main Photo Slideshow backdrop
                            LinearGradient(
                                colors: [.indigo.opacity(0.7), .purple.opacity(0.5), .pink.opacity(0.4)],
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
                                        .foregroundStyle(.secondary)
                                }
                                .foregroundStyle(.white)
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

                    // PiP Customization Panel
                    Form {
                        Section("1. Trip & Featured Photos") {
                            Picker("Trip", selection: $selectedTripId) {
                                ForEach(store.trips) { trip in
                                    Text(trip.title).tag(Optional(trip.id))
                                }
                            }
                            Text("\(featuredPoints.count) photos/clips selected for slideshow")
                                .font(.caption)
                                .foregroundStyle(.secondary)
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
                    .frame(height: 680)
                    .scrollDisabled(true)
                }
            }
            .navigationTitle("PiP Slideshow Studio")
        }
    }
}
