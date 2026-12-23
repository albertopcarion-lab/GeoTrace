import SwiftUI

struct TimelineView: View {
    @Environment(GeoTraceStore.self) private var store
    @Binding var showFileImporter: Bool
    @State private var selectedTrip: Trip?

    private var displayedTrips: [Trip] {
        guard let country = store.selectedCountryFilter else { return store.trips }
        return store.trips.filter { $0.countries.contains(country) }
    }

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            VStack(spacing: 0) {
                // Interactive Map Header
                UnifiedMapView(
                    stops: selectedTrip?.stops ?? displayedTrips.flatMap(\.stops),
                    provider: store.preferredMapProvider,
                    theme: store.preferredMapTheme,
                    homeZones: store.homeZones
                )
                .frame(height: 280)

                // Live reverse-geocoding banner
                if store.isGeocoding {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Resolving city & country names (\(store.geocodedStopsCount)/\(store.totalStopsToGeocode) stops)...")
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
                if displayedTrips.isEmpty {
                    ContentUnavailableView {
                        Label("No Trips Yet", systemImage: "airplane.departure")
                    } description: {
                        Text("Sync your iCloud Photo Library metadata (0 photo downloads) or import an S23 Ultra .geotrace.json file.")
                    } actions: {
                        Button("Sync iCloud Now") {
                            Task { await store.syncICloudLibrary() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    List(displayedTrips) { trip in
                        Button {
                            selectedTrip = trip
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(trip.title)
                                        .font(.headline)
                                    HStack(spacing: 6) {
                                        Text("\(trip.startDate.formatted(date: .abbreviated, time: .omitted)) – \(trip.endDate.formatted(date: .abbreviated, time: .omitted))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if !trip.countries.isEmpty {
                                            Text("· " + trip.countries.joined(separator: ", "))
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(.blue)
                                        }
                                    }
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 4) {
                                    Text("\(Int(trip.totalDistanceKm)) km")
                                        .font(.subheadline.monospacedDigit().weight(.semibold))
                                    Text("\(trip.stops.count) stops · \(trip.allPoints.count) media")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .tint(.primary)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("GeoTrace Timeline")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await store.syncICloudLibrary() }
                    } label: {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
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
