import SwiftUI

struct TimelineView: View {
    @Environment(GeoTraceStore.self) private var store
    @Binding var showFileImporter: Bool

    @AppStorage("GeoTrace.timeline.showsMap") private var showsMap = true
    @State private var search = ""
    @State private var showsHidden = false
    @State private var renaming: Trip?

    private var displayedTrips: [Trip] {
        store.trips.filter { trip in
            (store.selectedCountryFilter.map(trip.countries.contains) ?? true) && trip.matches(search)
        }
    }

    private var hiddenTrips: [Trip] { store.allTrips.filter { $0.isHidden && $0.matches(search) } }

    private var mapStops: [TripStop] { displayedTrips.flatMap(\.stops) }

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            VStack(spacing: 0) {
                if showsMap && search.isEmpty {
                    UnifiedMapView(
                        stops: mapStops,
                        provider: store.preferredMapProvider,
                        theme: store.preferredMapTheme,
                        homeZones: store.homeZones,
                        showsRoute: false
                    )
                    .frame(height: 200)
                }

                // Live reverse-geocoding banner
                if store.isGeocoding {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Finding place names (\(store.geocodedStopsCount)/\(store.totalStopsToGeocode) stops)...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)
                }

                // Country Filter Strip
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        FilterPill(title: "All Countries", isSelected: store.selectedCountryFilter == nil) {
                            store.selectedCountryFilter = nil
                        }
                        ForEach(store.availableCountries, id: \.self) { country in
                            FilterPill(title: country, isSelected: store.selectedCountryFilter == country) {
                                store.selectedCountryFilter = country
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                }

                // Detected Trips List
                if store.isRestoring {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if store.allTrips.isEmpty {
                    ContentUnavailableView {
                        Label("No Trips Yet", systemImage: "airplane.departure")
                    } description: {
                        Text("Sync your iCloud Photo Library metadata (0 photo downloads) or import an S23 Ultra .geotrace.json file.")
                    } actions: {
                        Button("Sync iCloud Now") {
                            Task { await store.syncICloudLibrary() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.isIndexing)
                        Button("Import Files") { showFileImporter = true }
                    }
                } else {
                    tripList
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Place, name, month or year")
            .renameTrip($renaming)
            .navigationTitle("GeoTrace Timeline")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { TripDetailView(tripID: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Place Names", selection: $store.placeLanguage) {
                            ForEach(PlaceLanguage.allCases) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Label("Place name language", systemImage: "character.bubble")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { withAnimation { showsMap.toggle() } } label: {
                        Label(showsMap ? "Hide Map" : "Show Map", systemImage: showsMap ? "map.fill" : "map")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await store.syncICloudLibrary() }
                    } label: {
                        if store.isIndexing {
                            ProgressView()
                        } else {
                            Label("Sync iCloud", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .disabled(store.isIndexing)
                }
            }
        }
    }
}

private extension TimelineView {
    var tripList: some View {
        List {
            ForEach(TripYear.groups(displayedTrips)) { year in
                Section {
                    ForEach(year.trips) { trip in
                        NavigationLink(value: trip.id) { TripRow(trip: trip) }
                            .swipeActions(edge: .trailing) {
                                Button { store.setHidden(true, trip) } label: { Label("Hide", systemImage: "eye.slash") }
                                Button { renaming = trip } label: { Label("Rename", systemImage: "pencil") }.tint(.blue)
                            }
                            .contextMenu {
                                Button { renaming = trip } label: { Label("Rename", systemImage: "pencil") }
                                MergeButtons(trip: trip)
                                Button { store.setHidden(true, trip) } label: { Label("Hide Trip", systemImage: "eye.slash") }
                            }
                    }
                } header: {
                    TripYearHeader(year: year) {
                        // Every trip of the year, even while a filter or search is on
                        store.studioTripID = store.yearTrips.first { $0.year?.number == year.id }?.id
                        store.selectedTab = .mapVideo
                    }
                }
            }
            if !hiddenTrips.isEmpty {
                Section {
                    Button(showsHidden ? "Hide These Again" : "Show \(hiddenTrips.count) Hidden") {
                        withAnimation { showsHidden.toggle() }
                    }
                    if showsHidden {
                        ForEach(hiddenTrips) { trip in
                            HStack {
                                TripRow(trip: trip).opacity(0.6)
                                Button("Unhide") { store.setHidden(false, trip) }.buttonStyle(.bordered)
                            }
                        }
                    }
                } header: {
                    Text("Hidden Trips")
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if displayedTrips.isEmpty && hiddenTrips.isEmpty { ContentUnavailableView.search(text: search) }
        }
    }
}

private struct FilterPill: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.15), in: Capsule())
                .foregroundStyle(isSelected ? .white : .primary)
        }
    }
}
