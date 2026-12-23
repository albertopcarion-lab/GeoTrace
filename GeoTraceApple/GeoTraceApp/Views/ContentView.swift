import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(GeoTraceStore.self) private var store
    @State private var showFileImporter = false

    var body: some View {
        TabView {
            TimelineView(showFileImporter: $showFileImporter)
                .tabItem {
                    Label("Timeline", systemImage: "map.fill")
                }

            MapVideoStudioView()
                .tabItem {
                    Label("Map Video", systemImage: "point.topleft.down.to.point.bottomright.curvepath.fill")
                }

            PiPSlideshowStudioView()
                .tabItem {
                    Label("PiP Slideshow", systemImage: "pip.fill")
                }

            HomeZonesSettingsView(showFileImporter: $showFileImporter)
                .tabItem {
                    Label("Home & Sync", systemImage: "house.circle.fill")
                }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let first = urls.first {
                _ = first.startAccessingSecurityScopedResource()
                store.importExternalBundle(from: first)
                first.stopAccessingSecurityScopedResource()
            }
        }
    }
}

struct HomeZonesSettingsView: View {
    @Environment(GeoTraceStore.self) private var store
    @Binding var showFileImporter: Bool

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                Section("Photo Sources") {
                    Button {
                        Task { await store.syncICloudLibrary() }
                    } label: {
                        Label("Sync iCloud Geotags (0 Downloads)", systemImage: "icloud.and.arrow.down")
                    }
                    .disabled(store.isIndexing)

                    if store.isIndexing {
                        ProgressView(value: Double(store.indexedCount), total: Double(max(1, store.totalLibraryCount)))
                        Text("\(store.indexedCount.formatted()) / \(store.totalLibraryCount.formatted()) assets scanned")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(store.statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Import S23 Ultra / Takeout (.geotrace.json)", systemImage: "square.and.arrow.down")
                    }
                }

                Section("Home Zones (Ignored in Timeline)") {
                    ForEach($store.homeZones) { $zone in
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(zone.name, isOn: $zone.isEnabled)
                            HStack {
                                Text("Exclude Radius: \(Int(zone.radiusKm)) km")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Slider(value: $zone.radiusKm, in: 5...100, step: 5)
                            }
                        }
                        .onChange(of: zone.radiusKm) { _, _ in store.recomputeTrips() }
                        .onChange(of: zone.isEnabled) { _, _ in store.recomputeTrips() }
                    }
                }

                Section("Date Range Filter") {
                    Toggle("Filter by Custom Dates", isOn: $store.useCustomDateRange)
                        .onChange(of: store.useCustomDateRange) { _, _ in store.recomputeTrips() }
                    if store.useCustomDateRange {
                        DatePicker("From", selection: $store.dateRangeStart, displayedComponents: .date)
                            .onChange(of: store.dateRangeStart) { _, _ in store.recomputeTrips() }
                        DatePicker("To", selection: $store.dateRangeEnd, displayedComponents: .date)
                            .onChange(of: store.dateRangeEnd) { _, _ in store.recomputeTrips() }
                    } else {
                        Text("Showing all trips from your entire photo history.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Default Map Engine") {
                    Picker("Provider", selection: $store.preferredMapProvider) {
                        ForEach(MapProvider.allCases) { p in
                            Text(p.rawValue).tag(p)
                        }
                    }
                    Picker("Theme", selection: $store.preferredMapTheme) {
                        ForEach(MapVisualTheme.allCases) { t in
                            Text(t.rawValue).tag(t)
                        }
                    }
                    Text("Auto mode uses Google Maps globally and switches to AMap (高德地图) with WGS-84 → GCJ-02 correction in Mainland China.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Home & Sync")
        }
    }
}
