import AVFoundation

/// Music and clip sound for one export.
struct SoundPlan: Sendable {
    struct Music: Equatable, Sendable {
        var url: URL
        var start: Double
        var volume: Double
    }

    var music: Music?
    var keepsClipSound = false

    @MainActor
    init?(_ options: MusicOptions, library: MusicLibrary) {
        if let track = library.track(options.trackID) {
            music = Music(url: MusicLibrary.url(for: track.id), start: min(options.start, max(0, track.duration - 1)), volume: options.volume)
        }
        keepsClipSound = options.keepsClipSound
        if music == nil && !keepsClipSound { return nil }
    }

    init(music: Music?, keepsClipSound: Bool) {
        self.music = music
        self.keepsClipSound = keepsClipSound
    }
}

enum SoundMixer {
    /// A clip that plays at `time` in the video.
    struct Clip {
        var asset: AVAsset
        var sourceStart: Double
        var time: Double
        var length: Double
    }

    /// Adds sound to a finished silent video without touching its picture.
    static func add(_ plan: SoundPlan, clips: [Clip], to video: URL, duration: Double, output: URL) async throws {
        let mixed = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: mixed) }
        guard try await mix(plan, clips: plan.keepsClipSound ? clips : [], duration: duration, output: mixed) else {
            try FileManager.default.moveItem(at: video, to: output)
            return
        }

        let composition = AVMutableComposition()
        for (url, type) in [(video, AVMediaType.video), (mixed, .audio)] {
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: type).first,
                  let track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw TripVideoExporter.ExportError.soundFailed
            }
            let whole = try await asset.load(.duration)
            let length = CMTimeMinimum(whole, time(duration))
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: source, at: .zero)
        }
        try await export(composition, preset: AVAssetExportPresetPassthrough, type: .mp4, mix: nil, to: output)
    }

    /// Puts videos one after another without touching their picture.
    static func join(_ parts: [URL], output: URL) async throws {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw TripVideoExporter.ExportError.writerFailed("join")
        }
        var end = CMTime.zero
        for part in parts {
            let asset = AVURLAsset(url: part)
            guard let source = try await asset.loadTracks(withMediaType: .video).first else {
                throw TripVideoExporter.ExportError.writerFailed("join")
            }
            let range = try await source.load(.timeRange)
            try track.insertTimeRange(range, of: source, at: end)
            end = end + range.duration
        }
        try await export(composition, preset: AVAssetExportPresetPassthrough, type: .mp4, mix: nil, to: output)
    }

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 44_100) }

    /// - Returns: false when there turned out to be nothing to hear.
    private static func mix(_ plan: SoundPlan, clips: [Clip], duration: Double, output: URL) async throws -> Bool {
        let composition = AVMutableComposition()
        var parameters: [AVMutableAudioMixInputParameters] = []

        // Clip sound; most cameras record one, some clips have none
        var spoken: [ClosedRange<Double>] = []
        if let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            for clip in clips.sorted(by: { $0.time < $1.time }) {
                guard let source = try? await clip.asset.loadTracks(withMediaType: .audio).first,
                      let available = try? await source.load(.timeRange) else { continue }
                let wanted = CMTimeRange(start: time(clip.sourceStart), duration: time(clip.length))
                let range = wanted.intersection(available)
                guard range.duration.seconds > 0.1 else { continue }
                do { try track.insertTimeRange(range, of: source, at: time(clip.time)) } catch { continue }
                let end = clip.time + range.duration.seconds
                if let last = spoken.last, clip.time - last.upperBound < 1 {
                    spoken[spoken.count - 1] = last.lowerBound...max(last.upperBound, end)
                } else {
                    spoken.append(clip.time...end)
                }
            }
            if spoken.isEmpty { composition.removeTrack(track) }
        }

        if let music = plan.music {
            let asset = AVURLAsset(url: music.url)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first,
                  let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw TripVideoExporter.ExportError.soundFailed
            }
            let end = try await asset.load(.duration).seconds
            var at = 0.0
            while at < duration {
                let length = min(end - music.start, duration - at)
                guard length > 0.02 else { break }
                try track.insertTimeRange(CMTimeRange(start: time(music.start), duration: time(length)), of: source, at: time(at))
                at += length
            }
            let volume = Float(music.volume)
            let parameter = AVMutableAudioMixInputParameters(track: track)
            parameter.setVolume(volume, at: .zero)
            // Quieter under clips that can be heard
            let fadeOut = max(0, duration - 2)
            for range in spoken where range.lowerBound < fadeOut {
                let down = max(0, range.lowerBound - 0.3)
                parameter.setVolumeRamp(fromStartVolume: volume, toEndVolume: volume * 0.2, timeRange: span(down, down + 0.3))
                if range.upperBound + 0.4 < fadeOut {
                    parameter.setVolumeRamp(fromStartVolume: volume * 0.2, toEndVolume: volume, timeRange: span(range.upperBound, range.upperBound + 0.4))
                }
            }
            let isQuiet = spoken.contains { $0.lowerBound < fadeOut && $0.upperBound + 0.4 >= fadeOut }
            parameter.setVolumeRamp(fromStartVolume: isQuiet ? volume * 0.2 : volume, toEndVolume: 0, timeRange: span(fadeOut, duration))
            parameters.append(parameter)
        } else if spoken.isEmpty {
            return false
        }

        let mix = AVMutableAudioMix()
        mix.inputParameters = parameters
        try await export(composition, preset: AVAssetExportPresetAppleM4A, type: .m4a, mix: mix, to: output)
        return true
    }

    private static func span(_ from: Double, _ to: Double) -> CMTimeRange {
        CMTimeRange(start: time(from), end: time(max(from, to)))
    }

    private static func export(
        _ asset: AVAsset, preset: String, type: AVFileType, mix: AVAudioMix?, to output: URL
    ) async throws {
        var failure: Error?
        // iOS may restart its video system in the middle; a second try then works
        for attempt in 0..<4 {
            if attempt > 0 { try await TripVideoExporter.waitForVideoSystem() }
            try? FileManager.default.removeItem(at: output)
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { throw TripVideoExporter.ExportError.soundFailed }
            session.outputURL = output
            session.outputFileType = type
            session.audioMix = mix
            session.shouldOptimizeForNetworkUse = true
            await withTaskCancellationHandler { await session.export() } onCancel: { session.cancelExport() }
            try Task.checkCancellation()
            if session.status == .completed { return }
            failure = session.error
        }
        throw failure ?? TripVideoExporter.ExportError.soundFailed
    }
}
