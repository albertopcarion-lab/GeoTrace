import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(GeoTraceStore.self) private var store
    @State private var showFileImporter = false

    var body: some View {
        @Bindable var store = store
        TabView(selection: $store.selectedTab) {
            TimelineView(showFileImporter: $showFileImporter)
                .tabItem {
                    Label("Timeline", systemImage: "map.fill")
                }
                .tag(AppTab.timeline)

            MapVideoStudioView()
                .tabItem {
                    Label("Map Video", systemImage: "point.topleft.down.to.point.bottomright.curvepath.fill")
                }
                .tag(AppTab.mapVideo)

            PiPSlideshowStudioView()
                .tabItem {
                    Label("PiP Slideshow", systemImage: "pip.fill")
                }
                .tag(AppTab.slideshow)

            HomeZonesSettingsView(showFileImporter: $showFileImporter)
                .tabItem {
                    Label("Home & Sync", systemImage: "house.circle.fill")
                }
                .tag(AppTab.settings)
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.json, .folder],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                Task { await store.importExternal(from: urls) }
            }
        }
    }
}

struct HomeZonesSettingsView: View {
    @Environment(GeoTraceStore.self) private var store
    @Binding var showFileImporter: Bool
    @State private var editor: ZoneEditor?

    private enum ZoneEditor: Identifiable {
        case add
        case edit(HomeZone)
        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let zone): return zone.id.uuidString
            }
        }
    }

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
                        if let lastSync = store.lastSync {
                            Text("Last synced \(lastSync.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Import S23 Ultra or Takeout Files", systemImage: "square.and.arrow.down")
                    }
                    .disabled(store.isImporting)
                    Text("Pick a .geotrace.json file, Google Takeout .json files, or an unzipped Takeout folder.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    ForEach($store.homeZones) { $zone in
                        HStack {
                            Button { editor = .edit(zone) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(zone.name)
                                    Text("Within \(Int(zone.radiusKm)) km")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Edits this home zone")
                            Toggle("Ignore photos near \(zone.name)", isOn: $zone.isEnabled)
                                .labelsHidden()
                        }
                    }
                    .onDelete { store.homeZones.remove(atOffsets: $0) }
                    Button { editor = .add } label: { Label("Add Home", systemImage: "plus") }
                } header: {
                    Text("Home Zones")
                } footer: {
                    Text("Photos inside these areas are left out of your trips. Tap a home to move or resize it; swipe to delete.")
                }

                Section {
                    Picker("Language", selection: $store.placeLanguage) {
                        ForEach(PlaceLanguage.allCases) { Text($0.title).tag($0) }
                    }
                } header: {
                    Text("Place Names")
                } footer: {
                    Text("A new language takes a few minutes the first time, then it is remembered.")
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
                    Text("Maps are drawn by Apple Maps until Google Maps and AMap API keys are added. Auto and AMap already correct for the map offset in Mainland China.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Home & Sync")
            .onChange(of: store.homeZones) { _, _ in store.recomputeTrips() }
            .sheet(item: $editor) { item in
                switch item {
                case .add:
                    HomeZoneEditorView(existing: nil, near: store.homeZones.first) { store.homeZones.append($0) }
                case .edit(let zone):
                    HomeZoneEditorView(existing: zone, near: nil) { updated in
                        if let index = store.homeZones.firstIndex(where: { $0.id == updated.id }) {
                            store.homeZones[index] = updated
                        }
                    }
                }
            }
        }
    }
}
