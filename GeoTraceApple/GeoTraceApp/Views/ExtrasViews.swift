import SwiftUI
import UniformTypeIdentifiers

/// Cards, captions and countries over a preview, drawn by the exporter's own code.
struct OverlaysPreview: View {
    let overlays: VideoOverlays
    let time: Double

    var body: some View {
        Canvas { context, size in
            context.withCGContext { ctx in
                ctx.translateBy(x: 0, y: size.height)
                ctx.scaleBy(x: 1, y: -1)
                FrameRenderer.drawOverlays(overlays, at: time, in: ctx, size: size)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Play button and position slider under a preview.
struct PreviewControls: View {
    let player: PreviewPlayer

    var body: some View {
        HStack {
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").frame(width: 32, height: 32)
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Slider(value: Binding(get: { player.elapsed }, set: { player.seek(to: $0) }), in: 0...max(0.1, player.duration)) {
                Text("Preview position")
            }
            Text(Self.length(player.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
    }

    static func length(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return total < 60 ? "\(total)s" : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Switch between real roads and straight lines, for the route settings of both studios.
struct RoadsToggle: View {
    @Environment(GeoTraceStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Toggle("Follow Roads & Paths", isOn: $store.followsRoads)
        if store.followsRoads, let progress = store.roads.progress {
            HStack {
                ProgressView()
                Text("Finding roads: \(progress.done) of \(progress.total)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    static let explanation = "An estimate by Apple Maps, since photos only show where you stopped. Flights, and places no road leads to, stay as lines."
}

struct TitlesSection: View {
    @Environment(GeoTraceStore.self) private var store
    let trip: Trip?

    var body: some View {
        @Bindable var store = store
        Section {
            Toggle("Title Card", isOn: $store.extras.showsTitle)
            if store.extras.showsTitle, let trip {
                TextField(trip.headline, text: Binding(
                    get: { store.cardTitles[trip.id.uuidString] ?? "" },
                    set: { store.cardTitles[trip.id.uuidString] = $0.isEmpty ? nil : $0 }
                ))
                .submitLabel(.done)
                .accessibilityLabel("Title text")
            }
            Toggle("Ending Card with Trip Stats", isOn: $store.extras.showsEnding)
            Picker("Captions", selection: $store.extras.captions) {
                ForEach(VideoExtras.Captions.allCases) { Text($0.rawValue).tag($0) }
            }
            if store.extras.captions != .off {
                Picker("Caption Position", selection: $store.extras.captionPosition) {
                    ForEach(VideoExtras.CaptionPosition.allCases) { Text($0.rawValue).tag($0) }
                }
            }
        } header: {
            Text("Titles & Captions")
        } footer: {
            Text("Place names use the language chosen in Home & Sync.")
        }
    }
}

struct MusicSection: View {
    @Environment(GeoTraceStore.self) private var store
    /// The slideshow can cut on the beat; the map video can't.
    var followsBeat = true
    @State private var isPicking = false

    var body: some View {
        @Bindable var store = store
        let track = store.music.track(store.musicOptions.trackID)
        Section {
            Picker("Song", selection: $store.musicOptions.trackID) {
                Text("None").tag(UUID?.none)
                ForEach(store.music.tracks) { Text($0.title).tag(Optional($0.id)) }
            }
            .onChange(of: store.musicOptions.trackID) { store.musicOptions.start = 0 }
            Button { isPicking = true } label: { Label("Add a Song from Files", systemImage: "music.note") }
                .disabled(store.music.isImporting)
            if store.music.isImporting {
                HStack { ProgressView(); Text(store.music.message ?? "").font(.caption) }
            } else if let message = store.music.message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            if let track {
                VStack(alignment: .leading) {
                    Text("Volume: \(Int(store.musicOptions.volume * 100))%").font(.caption)
                    Slider(value: $store.musicOptions.volume, in: 0.05...1) { Text("Music volume") }
                }
                if track.duration > 10 {
                    VStack(alignment: .leading) {
                        Text("Start at \(PreviewControls.length(store.musicOptions.start))").font(.caption)
                        Slider(value: $store.musicOptions.start, in: 0...(track.duration - 8), step: 1) { Text("Start of the song") }
                    }
                }
                if followsBeat {
                    Toggle("Change Slides on the Beat", isOn: $store.musicOptions.matchesBeat).disabled(track.beats.isEmpty)
                }
                Button("Remove \"\(track.title)\"", role: .destructive) {
                    store.musicOptions.trackID = nil
                    store.music.remove(track)
                }
            }
            Toggle("Sound from Video Clips", isOn: $store.musicOptions.keepsClipSound)
        } header: {
            Text("Music & Sound")
        } footer: {
            Text("Use an MP3, M4A or WAV file, or a video for its sound. Apple Music and Spotify downloads are locked and can't be used. Music gets quieter while a clip is heard.")
        }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.audio, .movie]) { result in
            guard case .success(let url) = result else { return }
            Task { if let added = await store.music.add(from: url) { store.musicOptions.trackID = added.id } }
        }
    }
}
