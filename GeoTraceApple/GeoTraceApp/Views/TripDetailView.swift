import SwiftUI
import AVKit

/// One trip: route map, every stop, and its photos and videos loaded on demand.
struct TripDetailView: View {
    @Environment(GeoTraceStore.self) private var store
    let tripID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var viewing: PhotoPoint?
    @State private var renaming: Trip?
    @State private var sheet: EditSheet?

    private enum EditSheet: String, Identifiable {
        case cover, split
        var id: String { rawValue }
    }

    private func roadLegs(of trip: Trip) -> [RoadPaths.Leg] {
        guard store.followsRoads, trip.year == nil else { return [] }
        let places = ChinaCoordinateConverter.routeCoordinates(for: trip.stops, provider: store.preferredMapProvider)
            .map { (lat: $0.latitude, lon: $0.longitude) }
        return RoadPaths.legs(along: places, styles: RouteGeometry.legStyles(for: places, style: .dashedLine))
    }

    var body: some View {
        if let trip = store.trip(withID: tripID) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    UnifiedMapView(
                        stops: trip.stops,
                        provider: store.preferredMapProvider,
                        theme: store.preferredMapTheme,
                        roads: store.shownRoads
                    )
                    .task(id: roadLegs(of: trip)) { await store.roads.find(roadLegs(of: trip)) }
                    .frame(height: 260)

                    VStack(alignment: .leading, spacing: 12) {
                        if !trip.cityNames.isEmpty {
                            Text(trip.cityNames.prefix(8).joined(separator: ", ")).font(.headline)
                        }
                        Text("\(trip.dateText) · \(trip.dayCount == 1 ? "1 day" : "\(trip.dayCount) days") · \(Int(trip.totalDistanceKm).formatted()) km · \(trip.mediaCount.formatted()) items")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        QuickVideoMenu(trip: trip).buttonStyle(.borderedProminent)
                        HStack {
                            Button { open(.mapVideo) } label: {
                                Label("Map Video", systemImage: "film").frame(maxWidth: .infinity)
                            }
                            Button { open(.slideshow) } label: {
                                Label("Slideshow", systemImage: "pip").frame(maxWidth: .infinity)
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.horizontal)

                    ForEach(Array(trip.stops.enumerated()), id: \.element.id) { index, stop in
                        StopSection(number: index + 1, stop: stop) { viewing = $0 }
                    }
                }
                .padding(.bottom, 24)
            }
            .navigationTitle(trip.headline)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { renaming = trip } label: { Label("Rename", systemImage: "pencil") }
                        Button { sheet = .cover } label: { Label("Change Cover Photo", systemImage: "photo") }
                        Button { sheet = .split } label: { Label("Split Trip", systemImage: "scissors") }
                            .disabled(trip.days.count < 2)
                        MergeButtons(trip: trip) { dismiss() }
                        Button {
                            store.setHidden(!trip.isHidden, trip)
                            dismiss()
                        } label: {
                            Label(trip.isHidden ? "Unhide Trip" : "Hide Trip", systemImage: trip.isHidden ? "eye" : "eye.slash")
                        }
                    } label: {
                        Label("Edit Trip", systemImage: "ellipsis.circle")
                    }
                }
            }
            .renameTrip($renaming)
            .sheet(item: $sheet) { item in
                switch item {
                case .cover: CoverPickerView(trip: trip)
                case .split: SplitTripView(trip: trip)
                }
            }
            .fullScreenCover(item: $viewing) { point in
                MediaViewer(items: trip.allPoints.filter { $0.source == .iCloudPhotoKit }, selection: point.id)
            }
        } else {
            ContentUnavailableView(
                "Trip No Longer Listed", systemImage: "map",
                description: Text("Your home zones or date filter changed.")
            )
        }
    }

    private func open(_ tab: AppTab) {
        store.studioTripID = tripID
        store.selectedTab = tab
    }
}

private struct StopSection: View {
    let number: Int
    let stop: TripStop
    let onOpen: (PhotoPoint) -> Void
    @State private var showsAll = false

    private static let collapsedCount = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("\(number)")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(minWidth: 24, minHeight: 24)
                    .background(.blue, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(stop.displayTitle).font(.headline)
                    Text(stop.arrivalDate.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if stop.photoPoints.count > Self.collapsedCount {
                    Button(showsAll ? "Show Less" : "All \(stop.photoPoints.count)") { showsAll.toggle() }
                        .font(.subheadline)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 3)], spacing: 3) {
                ForEach(showsAll ? stop.photoPoints : stop.photoPoints.evenlySampled(Self.collapsedCount)) { point in
                    Button { onOpen(point) } label: { ThumbnailCell(point: point) }
                        .buttonStyle(.plain)
                        .disabled(point.source != .iCloudPhotoKit)
                }
            }
        }
        .padding(.horizontal)
    }
}

/// Full-screen swipeable photos and videos.
struct MediaViewer: View {
    @Environment(\.dismiss) private var dismiss
    let items: [PhotoPoint]
    @State var selection: String

    var body: some View {
        NavigationStack {
            TabView(selection: $selection) {
                ForEach(items) { point in
                    MediaPage(point: point, isCurrent: selection == point.id).tag(point.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .background(.black)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    if let point = items.first(where: { $0.id == selection }) {
                        Text(point.timestamp.formatted(date: .abbreviated, time: .shortened)).font(.subheadline)
                    }
                }
            }
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
    }
}

private struct MediaPage: View {
    @Environment(GeoTraceStore.self) private var store
    let point: PhotoPoint
    let isCurrent: Bool
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.black
            if let player {
                VideoPlayer(player: player)
            } else if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if failed {
                ContentUnavailableView("Couldn't Load From iCloud", systemImage: "exclamationmark.icloud")
            } else {
                ProgressView().tint(.white)
            }
        }
        // Only the visible page streams from iCloud.
        .task(id: isCurrent) {
            guard isCurrent else {
                player?.pause()
                return
            }
            if point.kind == .video {
                if player == nil, let asset = await store.indexer.loadVideoAsset(for: point.id) {
                    player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                }
                failed = player == nil
                if !Task.isCancelled { player?.play() }
            } else if image == nil {
                image = await store.indexer.loadThumbnail(for: point.id, targetSize: CGSize(width: 2000, height: 2000))
                failed = image == nil
            }
        }
        .onDisappear { player?.pause() }
    }
}
