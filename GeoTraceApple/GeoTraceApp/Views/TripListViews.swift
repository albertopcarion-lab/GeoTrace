import SwiftUI

/// Cover photo, name, places and dates: enough to recognize a trip at a glance.
struct TripRow: View {
    let trip: Trip

    var body: some View {
        HStack(spacing: 12) {
            TripCover(trip: trip)
                .frame(width: 84, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(trip.headline).font(.headline).lineLimit(2)
                if let places {
                    Text(places).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Text("\(trip.dateText) · \(trip.dayCount == 1 ? "1 day" : "\(trip.dayCount) days")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(trip.mediaCount.formatted()) photos & videos")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// Whatever the headline doesn't already say.
    private var places: String? {
        var parts = [trip.cityText]
        if trip.customName != nil { parts.insert(trip.countryText, at: 0) }
        let text = parts.filter { !$0.isEmpty && $0 != trip.headline }.joined(separator: " · ")
        return text.isEmpty ? nil : text
    }
}

struct TripCover: View {
    let trip: Trip

    var body: some View {
        if let cover = trip.cover {
            ThumbnailCell(point: cover)
        } else {
            ZStack {
                Color.secondary.opacity(0.15)
                Image(systemName: "map").foregroundStyle(.secondary)
            }
        }
    }
}

/// "Make a video for me" with a choice of length.
struct QuickVideoMenu: View {
    @Environment(GeoTraceStore.self) private var store
    let trip: Trip

    var body: some View {
        Menu {
            ForEach([15, 30, 60, 90], id: \.self) { seconds in
                Button("About \(seconds) seconds") { store.requestVideo(of: trip, seconds: Double(seconds)) }
            }
        } label: {
            Label("Make a Video for Me", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
        }
    }
}

struct TripYearHeader: View {
    let year: TripYear
    var onVideo: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(String(year.id)).font(.title2.bold()).foregroundStyle(.primary)
            Text(year.trips.count == 1 ? "1 trip" : "\(year.trips.count) trips").font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            if let onVideo {
                Button(action: onVideo) { Label("Year Video", systemImage: "play.rectangle.fill") }
                    .font(.subheadline)
                    .buttonStyle(.bordered)
            }
        }
        .textCase(nil)
    }
}

// MARK: - Choosing a trip in the studios

struct TripChooserRow: View {
    let trip: Trip?
    let onPick: (UUID) -> Void
    @State private var isChoosing = false

    var body: some View {
        Button { isChoosing = true } label: {
            HStack {
                if let trip { TripRow(trip: trip) } else { Text("No trips yet").foregroundStyle(.secondary) }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .disabled(trip == nil)
        .accessibilityHint("Chooses another trip")
        .accessibilityIdentifier("choose-trip")
        .sheet(isPresented: $isChoosing) { TripChooserView(current: trip?.id, onPick: onPick) }
    }
}

private struct TripChooserView: View {
    @Environment(GeoTraceStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let current: UUID?
    let onPick: (UUID) -> Void
    @State private var search = ""

    var body: some View {
        let trips = store.trips.filter { $0.matches(search) }
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    let years = store.yearTrips.filter { $0.matches(search) }
                    if !years.isEmpty {
                        Section("Year in Review") {
                            ForEach(years) { year in
                                Button {
                                    onPick(year.id)
                                    dismiss()
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(year.headline).font(.headline)
                                            Text(year.countryText).font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if year.id == current { Image(systemName: "checkmark").foregroundStyle(.tint) }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    ForEach(TripYear.groups(trips)) { year in
                        Section {
                            ForEach(year.trips) { trip in
                                Button {
                                    onPick(trip.id)
                                    dismiss()
                                } label: {
                                    HStack {
                                        TripRow(trip: trip)
                                        if trip.id == current { Image(systemName: "checkmark").foregroundStyle(.tint) }
                                    }
                                }
                                .buttonStyle(.plain)
                                .id(trip.id)
                            }
                        } header: {
                            TripYearHeader(year: year)
                        }
                    }
                }
                .listStyle(.plain)
                .overlay { if trips.isEmpty { ContentUnavailableView.search(text: search) } }
                .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Place, name, month or year")
            .navigationTitle("Choose a Trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

// MARK: - Editing trips

/// "Merge" menu items naming the trip on either side.
struct MergeButtons: View {
    @Environment(GeoTraceStore.self) private var store
    let trip: Trip
    var onMerge: () -> Void = {}

    var body: some View {
        let near = store.neighbors(of: trip)
        ForEach([near.earlier, near.later].compactMap { $0 }) { other in
            Button {
                store.merge(trip, other)
                onMerge()
            } label: {
                Label("Merge with \(other.headline), \(other.startDate.formatted(.dateTime.month(.abbreviated).day()))",
                      systemImage: "arrow.triangle.merge")
            }
        }
    }
}

private struct RenameTripModifier: ViewModifier {
    @Environment(GeoTraceStore.self) private var store
    @Binding var trip: Trip?
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: trip?.id) { text = trip?.customName ?? "" }
            .alert("Rename Trip", isPresented: Binding(get: { trip != nil }, set: { if !$0 { trip = nil } }), presenting: trip) { trip in
                TextField(trip.headline, text: $text)
                Button("Save") { store.rename(trip, to: text) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Leave it empty to use the automatic name.")
            }
    }
}

extension View {
    func renameTrip(_ trip: Binding<Trip?>) -> some View { modifier(RenameTripModifier(trip: trip)) }
}

struct CoverPickerView: View {
    @Environment(GeoTraceStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let trip: Trip

    var body: some View {
        let current = trip.cover?.id
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 4), spacing: 2, pinnedViews: .sectionHeaders) {
                    ForEach(MediaDay.days(in: trip)) { day in
                        Section {
                            ForEach(day.items) { point in
                                Button {
                                    store.setCover(point.id, of: trip)
                                    dismiss()
                                } label: {
                                    ThumbnailCell(point: point)
                                        .overlay { if point.id == current { Rectangle().strokeBorder(.tint, lineWidth: 4) } }
                                }
                                .buttonStyle(.plain)
                            }
                        } header: {
                            HStack {
                                Text(day.title).font(.subheadline.weight(.semibold))
                                if let place = day.place { Text(place).font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                            }
                            .padding(.horizontal)
                            .padding(.vertical, 8)
                            .background(.bar)
                        }
                    }
                }
            }
            .navigationTitle("Choose a Cover")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

struct SplitTripView: View {
    @Environment(GeoTraceStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let trip: Trip

    private struct Day: Identifiable {
        let id: Date
        let first: Date
        let count: Int
        let places: String
    }

    private var days: [Day] {
        var order: [Date] = [], points: [Date: [PhotoPoint]] = [:], places: [Date: [String]] = [:]
        for stop in trip.stops {
            for point in stop.photoPoints {
                let day = Calendar.current.startOfDay(for: point.timestamp)
                if points[day] == nil { order.append(day) }
                points[day, default: []].append(point)
                if stop.isNamed, places[day]?.contains(stop.title) != true { places[day, default: []].append(stop.title) }
            }
        }
        return order.sorted().map { day in
            let items = points[day] ?? []
            return Day(id: day, first: items.map(\.timestamp).min() ?? day, count: items.count,
                       places: (places[day] ?? []).prefix(3).joined(separator: ", "))
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(days.dropFirst()) { day in
                        Button {
                            store.split(at: day.first)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(day.id.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                                Text([day.places, "\(day.count) photos & videos"].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Start a new trip on")
                } footer: {
                    Text("Changed your mind? Merge the two trips again.")
                }
            }
            .navigationTitle("Split Trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
