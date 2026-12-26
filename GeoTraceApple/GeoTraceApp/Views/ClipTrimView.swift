import SwiftUI
import AVFoundation

struct ClipToTrim: Identifiable { let id: String }

/// Button and explanation shown in both studios, under the strip of chosen photos.
struct TrimClipsButton: View {
    let clips: [PhotoPoint]
    /// The clip in the preview right now, if any.
    let current: String?
    @Binding var trimming: ClipToTrim?

    var body: some View {
        if let first = clips.first {
            Button { trimming = ClipToTrim(id: clips.contains { $0.id == current } ? current ?? first.id : first.id) } label: {
                Label("Trim Video Clips", systemImage: "scissors")
            }
        }
    }
}

/// Choose which part of each clip is played.
struct ClipTrimView: View {
    @Environment(GeoTraceStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let clips: [PhotoPoint]
    /// How long a clip plays while the app decides.
    let automaticLength: (PhotoPoint) -> Double
    @State var current: String

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let clip = clips.first(where: { $0.id == current }) {
                    TrimPane(clip: clip, automaticLength: automaticLength(clip)).id(clip.id)
                }
                if clips.count > 1 {
                    ScrollViewReader { scroller in
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 6) {
                                ForEach(clips) { clip in
                                    Button { current = clip.id } label: { thumbnail(clip) }
                                        .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal)
                            .frame(height: 62)
                        }
                        .onAppear { scroller.scrollTo(current, anchor: .center) }
                    }
                }
            }
            .padding(.bottom, 8)
            .navigationTitle("Trim Clip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func thumbnail(_ clip: PhotoPoint) -> some View {
        ThumbnailCell(point: clip)
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                if clip.id == current { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3) }
            }
            .overlay(alignment: .topTrailing) {
                if store.clipTrims[clip.id] != nil {
                    Image(systemName: "scissors").font(.caption2.bold()).padding(3).background(.regularMaterial, in: Circle()).padding(3)
                }
            }
    }
}

/// One clip: the chosen part playing in a loop, above a filmstrip with a window to drag.
private struct TrimPane: View {
    @Environment(GeoTraceStore.self) private var store
    let clip: PhotoPoint
    let automaticLength: Double

    @State private var player = AVPlayer()
    @State private var length = 0.0
    @State private var trim = ClipTrim(start: 0, length: 0, clipLength: 0)
    /// The window when a drag began.
    @State private var dragStart: ClipTrim?
    @State private var now = 0.0
    @State private var isPlaying = true
    @State private var didFail = false
    @State private var frames: [CGImage] = []
    @State private var frameCount = 1

    private static let handle: CGFloat = 18
    private static let stripHeight: CGFloat = 56
    /// Longer clips scroll, so the window stays big enough to grab.
    private static let visibleSeconds = 30.0

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Color.black
                if didFail {
                    ContentUnavailableView("Clip Not Available", systemImage: "exclamationmark.icloud", description: Text("It couldn't be loaded from iCloud. Check your connection and try again."))
                        .environment(\.colorScheme, .dark)
                } else {
                    PlayerSurface(player: player)
                    if length == 0 { ProgressView().tint(.white) }
                    if length > 0 && !isPlaying {
                        Image(systemName: "play.fill").font(.largeTitle).foregroundStyle(.white).shadow(radius: 4)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
            .onTapGesture { setPlaying(!isPlaying) }
            .accessibilityElement()
            .accessibilityLabel(isPlaying ? "Pause clip" : "Play clip")
            .accessibilityAddTraits(.isButton)
            .padding(.horizontal)

            if length > 0 {
                Text("\(Self.seconds(trim.length)) s chosen, from \(Self.clock(trim.start)) to \(Self.clock(trim.end)) of \(Self.clock(length))")
                    .font(.subheadline.monospacedDigit())
                    .accessibilityIdentifier("trim-summary")
                strip.frame(height: Self.stripHeight + 8)
                Text("Drag the middle to move the part, or the ends to make it longer or shorter.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                Button("Let the App Choose") {
                    store.clipTrims[clip.id] = nil
                    trim = automatic
                    seek(to: trim.start)
                }
                .disabled(store.clipTrims[clip.id] == nil)
            }
        }
        .task { await load() }
        .task { await loop() }
        .onDisappear { player.replaceCurrentItem(with: nil) }
    }

    private var automatic: ClipTrim {
        ClipTrim(start: ClipWindow.start(clipLength: length, slot: automaticLength), length: automaticLength, clipLength: length)
    }

    // MARK: Filmstrip

    private var strip: some View {
        GeometryReader { geo in
            let inset = Self.handle + 8
            let scale = max(1, geo.size.width - inset * 2) / max(0.1, min(length, Self.visibleSeconds))   // Points per second
            let width = length * scale
            ScrollViewReader { scroller in
                ScrollView(.horizontal, showsIndicators: false) {
                    ZStack(alignment: .leading) {
                        film(width: width)
                        window(scale: scale, width: width)
                        // Where to scroll to at first
                        Color.clear.frame(width: 1, height: 1).id("start").offset(x: 0)
                            .padding(.leading, max(0, (trim.start + trim.length / 2) * scale))
                            .allowsHitTesting(false)
                    }
                    .frame(width: width, height: Self.stripHeight, alignment: .leading)
                    .padding(.horizontal, inset)
                    .padding(.vertical, 4)
                }
                .scrollDisabled(length <= Self.visibleSeconds)
                .onAppear {
                    if length > Self.visibleSeconds { scroller.scrollTo("start", anchor: .center) }
                }
            }
            .task { await loadFrames(count: Int((width / 44).rounded(.up))) }
        }
    }

    private func film(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<frameCount, id: \.self) { i in
                Color.secondary.opacity(0.2)
                    .overlay {
                        if frames.indices.contains(i) {
                            Image(decorative: frames[i], scale: 1).resizable().scaledToFill()
                        }
                    }
                    .frame(width: width / CGFloat(frameCount), height: Self.stripHeight)
                    .clipped()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func window(scale: CGFloat, width: CGFloat) -> some View {
        let left = trim.start * scale, right = trim.end * scale
        return ZStack(alignment: .leading) {
            Color.black.opacity(0.55).frame(width: max(0, left))
            Color.black.opacity(0.55).frame(width: max(0, width - right)).offset(x: right)

            Rectangle()
                .strokeBorder(.yellow, lineWidth: 3)
                .contentShape(Rectangle())
                .frame(width: max(1, right - left))
                .offset(x: left)
                .highPriorityGesture(drag(scale) { $0.moving(to: $0.start + $1, clipLength: length) })
                .accessibilityElement()
                .accessibilityLabel("Chosen part")
                .accessibilityValue(Self.clock(trim.start))
                .accessibilityAdjustableAction { nudge($0) { $0.moving(to: $0.start + $1, clipLength: length) } }

            RoundedRectangle(cornerRadius: 1).fill(.white).frame(width: 2)
                .offset(x: min(max(now, trim.start), trim.end) * scale - 1)
                .allowsHitTesting(false)

            grip("chevron.compact.left", "Start of the clip", at: left - Self.handle, value: trim.start, scale) {
                $0.movingStart(to: $0.start + $1, clipLength: length)
            }
            grip("chevron.compact.right", "End of the clip", at: right, value: trim.end, scale) {
                $0.movingEnd(to: $0.end + $1, clipLength: length)
            }
        }
        .frame(height: Self.stripHeight)
    }

    private func grip(
        _ symbol: String, _ name: LocalizedStringKey, at x: CGFloat, value: Double, _ scale: CGFloat,
        change: @escaping (ClipTrim, Double) -> ClipTrim
    ) -> some View {
        Image(systemName: symbol)
            .font(.body.bold())
            .foregroundStyle(.black)
            .frame(width: Self.handle, height: Self.stripHeight)
            .background(.yellow, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle().inset(by: -8))
            .offset(x: x)
            .highPriorityGesture(drag(scale, change))
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityValue(Self.clock(value))
            .accessibilityAdjustableAction { nudge($0, change) }
    }

    // MARK: Changing the part

    private func drag(_ scale: CGFloat, _ change: @escaping (ClipTrim, Double) -> ClipTrim) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                let base = dragStart ?? trim
                if dragStart == nil {
                    dragStart = base
                    player.pause()
                }
                let old = trim
                trim = change(base, Double(value.translation.width / scale))
                // Show the edge that moves
                seek(to: trim.start == old.start ? max(trim.start, trim.end - 0.05) : trim.start, exact: false)
            }
            .onEnded { _ in commit() }
    }

    private func nudge(_ direction: AccessibilityAdjustmentDirection, _ change: (ClipTrim, Double) -> ClipTrim) {
        trim = change(trim, direction == .increment ? 0.5 : -0.5)
        commit()
    }

    private func commit() {
        dragStart = nil
        store.clipTrims[clip.id] = trim
        seek(to: trim.start)
        if isPlaying { player.play() }
    }

    // MARK: Playing

    private func setPlaying(_ playing: Bool) {
        isPlaying = playing
        playing ? player.play() : player.pause()
    }

    private func seek(to time: Double, exact: Bool = true) {
        now = time
        let slack = exact ? CMTime.zero : CMTime(seconds: 0.08, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: slack, toleranceAfter: slack)
    }

    private func load() async {
        guard let asset = await store.indexer.loadVideoAsset(for: clip.id),
              let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 else {
            if !Task.isCancelled { didFail = true }
            return
        }
        guard !Task.isCancelled else { return }
        length = seconds
        trim = store.clipTrims[clip.id].map { ClipTrim(start: $0.start, length: $0.length, clipLength: seconds) } ?? automatic
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        seek(to: trim.start)
        if isPlaying { player.play() }
    }

    /// Repeats the chosen part.
    private func loop() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard length > 0, dragStart == nil, isPlaying, player.currentItem != nil else { continue }
            now = player.currentTime().seconds
            if now >= trim.end - 0.02 || now < trim.start - 0.3 {
                seek(to: trim.start)
                player.play()
            }
        }
    }

    private func loadFrames(count: Int) async {
        guard let asset = player.currentItem?.asset else { return }
        frameCount = max(1, min(60, count))
        frames = []
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        // Without a limit it returns the nearest key frame, which can be seconds away
        let slack = CMTime(seconds: length / Double(frameCount) / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = slack
        generator.requestedTimeToleranceAfter = slack
        let times = (0..<frameCount).map { CMTime(seconds: length * (Double($0) + 0.5) / Double(frameCount), preferredTimescale: 600) }
        for await result in generator.images(for: times) {
            if Task.isCancelled { return }
            // A frame that can't be read repeats its neighbor
            if let image = (try? result.image) ?? frames.last { frames.append(image) }
        }
    }

    private static func seconds(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(1))) }
    private static func clock(_ value: Double) -> String {
        let tenths = Int((value * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
    }
}

private struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        (view.layer as? AVPlayerLayer)?.player = player
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        (view.layer as? AVPlayerLayer)?.player = player
    }
}
