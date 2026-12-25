import SwiftUI

struct TimelineView: View {
    @Environment(GeoTraceStore.self) private var store
    @Binding var showFileImporter: Bool

    private var displayedTrips: [Trip] {
        guard let country = store.selectedCountryFilter else { return store.trips }
        return store.trips.filter { $0.countries.contains(country) }
    }

    private var mapStops: [TripStop] { displayedTrips.flatMap(\.stops) }

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            VStack(spacing: 0) {
                // Interactive Map Header
                UnifiedMapView(
                    stops: mapStops,
                    provider: store.preferredMapProvider,
                    theme: store.preferredMapTheme,
                    homeZones: store.homeZones,
                    showsRoute: false
                )
                .frame(height: 280)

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
                } else if displayedTrips.isEmpty {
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
                    List(displayedTrips) { trip in
                        NavigationLink(value: trip.id) {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(trip.title)
                                        .font(.headline)
                                    Text(trip.dateText)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if !trip.countries.isEmpty {
                                        Text(trip.countries.joined(separator: " · "))
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.blue)
                                    }
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 4) {
                                    Text("\(Int(trip.totalDistanceKm)) km")
                                        .font(.subheadline.monospacedDigit().weight(.semibold))
                                    Text("\(trip.stops.count) stops · \(trip.mediaCount) media")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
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
