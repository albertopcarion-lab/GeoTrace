import SwiftUI
import MapKit

/// Add or edit a home zone by searching for a place or tapping the map.
struct HomeZoneEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var zone: HomeZone
    @State private var camera: MapCameraPosition
    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var searchMessage: String?
    private let isNew: Bool
    private let onSave: (HomeZone) -> Void

    /// - Parameter existing: nil adds a new zone, starting near `fallback`.
    init(existing: HomeZone?, near fallback: HomeZone?, onSave: @escaping (HomeZone) -> Void) {
        let zone = existing ?? HomeZone(
            name: "",
            latitude: fallback?.latitude ?? 22.1987,
            longitude: fallback?.longitude ?? 113.5439
        )
        _zone = State(initialValue: zone)
        _camera = State(initialValue: .region(Self.region(for: zone)))
        isNew = existing == nil
        self.onSave = onSave
    }

    private static func region(for zone: HomeZone) -> MKCoordinateRegion {
        MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: zone.latitude, longitude: zone.longitude),
            latitudinalMeters: zone.radiusKm * 3000, longitudinalMeters: zone.radiusKm * 3000
        )
    }

    private var center: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: zone.latitude, longitude: zone.longitude)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                MapReader { proxy in
                    Map(position: $camera) {
                        MapCircle(center: center, radius: zone.radiusKm * 1000)
                            .foregroundStyle(.orange.opacity(0.18))
                            .stroke(.orange, lineWidth: 2)
                        Marker(zone.name.isEmpty ? "Home" : zone.name, systemImage: "house.fill", coordinate: center)
                            .tint(.orange)
                    }
                    .onTapGesture { location in
                        guard let c = proxy.convert(location, from: .local) else { return }
                        zone.latitude = c.latitude
                        zone.longitude = c.longitude
                    }
                }
                .overlay(alignment: .top) {
                    Text("Tap the map to move the pin")
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .padding(8)
                }
                .frame(minHeight: 220)

                Form {
                    Section {
                        TextField("Name", text: $zone.name)
                        VStack(alignment: .leading) {
                            Text("Ignore photos within \(Int(zone.radiusKm)) km")
                            Slider(value: $zone.radiusKm, in: 1...100, step: 1) { Text("Radius in kilometers") }
                        }
                    }
                    if let searchMessage {
                        Text(searchMessage).foregroundStyle(.secondary)
                    }
                    if !results.isEmpty {
                        Section("Search Results") {
                            ForEach(results, id: \.self) { item in
                                Button { choose(item) } label: {
                                    VStack(alignment: .leading) {
                                        Text(item.name ?? "Unnamed place")
                                        if let address = item.placemark.title {
                                            Text(address).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .tint(.primary)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "City or address")
            .onSubmit(of: .search) { Task { await search() } }
            .navigationTitle(isNew ? "Add Home" : "Edit Home")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        zone.name = zone.name.trimmingCharacters(in: .whitespaces)
                        if zone.name.isEmpty { zone.name = "Home" }
                        onSave(zone)
                        dismiss()
                    }
                }
            }
        }
    }

    private func search() async {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        do {
            results = Array(try await MKLocalSearch(request: request).start().mapItems.prefix(8))
            searchMessage = results.isEmpty ? "No places found." : nil
        } catch {
            results = []
            searchMessage = "No places found. Check the spelling or your connection."
        }
    }

    private func choose(_ item: MKMapItem) {
        zone.latitude = item.placemark.coordinate.latitude
        zone.longitude = item.placemark.coordinate.longitude
        if zone.name.isEmpty { zone.name = item.name ?? "" }
        results = []
        withAnimation { camera = .region(Self.region(for: zone)) }
    }
}
