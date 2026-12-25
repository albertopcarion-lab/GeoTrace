import SwiftUI

/// Full-screen grid for choosing any number of photos and clips from a trip.
struct MediaPickerView: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let days: [MediaDay]
    @Binding var selection: Set<String>

    @State private var filter: Filter = .all
    @State private var columns = 4
    @State private var lastTapped: String?

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", favorites = "Favorites", videos = "Videos", selected = "Selected"
        var id: String { rawValue }
    }

    private var visibleDays: [MediaDay] {
        guard filter != .all else { return days }
        return days.compactMap { day in
            let items = day.items.filter {
                switch filter {
                case .all: return true
                case .favorites: return $0.isFavorite
                case .videos: return $0.kind == .video
                case .selected: return selection.contains($0.id)
                }
            }
            return items.isEmpty ? nil : MediaDay(id: day.id, title: day.title, place: day.place, items: items)
        }
    }

    var body: some View {
        let shown = visibleDays
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: columns),
                        spacing: 2,
                        pinnedViews: .sectionHeaders
                    ) {
                        ForEach(shown) { day in
                            Section {
                                ForEach(day.items) { cell($0, in: shown) }
                            } header: {
                                header(day)
                            }
                            .id(day.id)
                        }
                    }
                }
                .overlay {
                    if shown.isEmpty {
                        ContentUnavailableView("Nothing Here", systemImage: "photo.on.rectangle", description: Text("Try another filter."))
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    Picker("Show", selection: $filter) {
                        ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .background(.bar)
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            ForEach(shown) { day in
                                Button("\(day.title) (\(day.items.count))") {
                                    withAnimation { proxy.scrollTo(day.id, anchor: .top) }
                                }
                            }
                        } label: {
                            Label("Jump to", systemImage: "list.bullet")
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                    ToolbarItemGroup(placement: .bottomBar) {
                        AutoPickMenu(media: days.flatMap(\.items), selection: $selection)
                        Spacer()
                        Text("\(selection.count) selected").font(.subheadline.monospacedDigit())
                        Spacer()
                        Button { columns = columns == 3 ? 5 : columns - 1 } label: {
                            Label("Change grid size", systemImage: "square.grid.3x3")
                        }
                        Button("Clear") { selection = [] }.disabled(selection.isEmpty)
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func header(_ day: MediaDay) -> some View {
        let ids = day.items.map(\.id)
        let allPicked = ids.allSatisfy(selection.contains)
        return HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(day.title).font(.subheadline.weight(.semibold))
                if let place = day.place { Text(place).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Button(allPicked ? "Deselect All" : "Select All") {
                if allPicked { selection.subtract(ids) } else { selection.formUnion(ids) }
            }
            .font(.subheadline)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func cell(_ point: PhotoPoint, in shown: [MediaDay]) -> some View {
        let isPicked = selection.contains(point.id)
        return ThumbnailCell(point: point)
            .overlay { if isPicked { Color.white.opacity(0.25) } }
            .overlay(alignment: .topTrailing) {
                Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, isPicked ? Color.pink : .clear)
                    .shadow(radius: 2)
                    .padding(5)
            }
            .overlay(alignment: .topLeading) {
                if point.isFavorite {
                    Image(systemName: "heart.fill").font(.caption2).foregroundStyle(.white).shadow(radius: 2).padding(6)
                }
            }
            .onTapGesture {
                if isPicked { selection.remove(point.id) } else { selection.insert(point.id) }
                lastTapped = point.id
            }
            .onLongPressGesture { selectRange(to: point.id, in: shown) }
            .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
    }

    /// Tap one photo, then long-press another to select everything between them.
    private func selectRange(to id: String, in shown: [MediaDay]) {
        let ids = shown.flatMap(\.items).map(\.id)
        guard let end = ids.firstIndex(of: id) else { return }
        let start = lastTapped.flatMap { ids.firstIndex(of: $0) } ?? end
        selection.formUnion(ids[min(start, end)...max(start, end)])
        lastTapped = id
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
}

struct MediaDay: Identifiable {
    let id: Date
    let title: String
    let place: String?
    let items: [PhotoPoint]

    /// One group per stop, for the map video.
    static func stops(in trip: Trip) -> [MediaDay] {
        trip.stops.enumerated().compactMap { index, stop in
            let items = stop.photoPoints.filter { $0.source == .iCloudPhotoKit }
            guard !items.isEmpty else { return nil }
            return MediaDay(
                id: stop.arrivalDate.addingTimeInterval(Double(index) * 0.001),
                title: "\(index + 1). \(stop.isNamed ? stop.title : "Stop")",
                place: stop.arrivalDate.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()),
                items: items
            )
        }
    }

    /// Groups a trip's iCloud items by calendar day. Android and Takeout imports have no pictures to show.
    static func days(in trip: Trip) -> [MediaDay] {
        var places: [String: String] = [:]
        for stop in trip.stops where stop.isNamed {
            for point in stop.photoPoints { places[point.id] = stop.title }
        }
        let items = trip.allPoints.filter { $0.source == .iCloudPhotoKit }
        let groups = Dictionary(grouping: items) { Calendar.current.startOfDay(for: $0.timestamp) }
        return groups.keys.sorted().map { day in
            let items = groups[day] ?? []
            var names: [String] = []
            for name in items.compactMap({ places[$0.id] }) where !names.contains(name) { names.append(name) }
            return MediaDay(
                id: day,
                title: day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()),
                place: names.isEmpty ? nil : names.prefix(3).joined(separator: ", "),
                items: items
            )
        }
    }
}

struct AutoPickMenu: View {
    let media: [PhotoPoint]
    @Binding var selection: Set<String>

    var body: some View {
        Menu("Pick for Me") {
            ForEach([5, 10, 20, 30, 50, 100].filter { $0 < media.count }, id: \.self) { count in
                Button("\(count) photos") { selection = SlidePicker.pick(count, from: media) }
            }
            let favorites = media.filter(\.isFavorite)
            if !favorites.isEmpty {
                Button("All favorites (\(favorites.count))") { selection = Set(favorites.map(\.id)) }
            }
            Button("Everything (\(media.count))") { selection = Set(media.map(\.id)) }
        }
        .disabled(media.isEmpty)
    }
}
