import AVFoundation
import Observation

/// Songs the user added, copied into the app so exports don't depend on where the file came from.
@Observable
@MainActor
final class MusicLibrary {
    private(set) var tracks: [Soundtrack] = []
    private(set) var isImporting = false
    var message: String?

    private static let key = "GeoTrace.music.v1"

    init() {
        guard let data = UserDefaults.standard.data(forKey: Self.key),
              let saved = try? JSONDecoder().decode([Soundtrack].self, from: data) else { return }
        tracks = saved.filter { FileManager.default.fileExists(atPath: Self.url(for: $0.id).path) }
    }

    nonisolated static func url(for id: UUID) -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("Music/\(id.uuidString).m4a")
    }

    func track(_ id: UUID?) -> Soundtrack? { tracks.first { $0.id == id } }

    /// Accepts audio files, and videos for their sound.
    func add(from source: URL) async -> Soundtrack? {
        guard !isImporting else { return nil }
        isImporting = true
        message = "Listening for the beat..."
        defer { isImporting = false }
        do {
            let track = try await Task.detached(priority: .userInitiated) { try await Self.importTrack(from: source) }.value
            tracks.insert(track, at: 0)
            save()
            message = track.beats.isEmpty ? "Added. No steady beat was found, so cuts won't follow this song." : nil
            return track
        } catch {
            message = "This file can't be used. Songs downloaded from Apple Music or Spotify are locked; use an MP3, M4A or WAV, or a video with sound."
            return nil
        }
    }

    func remove(_ track: Soundtrack) {
        tracks.removeAll { $0.id == track.id }
        try? FileManager.default.removeItem(at: Self.url(for: track.id))
        save()
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(tracks), forKey: Self.key) }

    nonisolated static func importTrack(from source: URL) async throws -> Soundtrack {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        let id = UUID(), target = url(for: id)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { throw CocoaError(.fileReadUnknown) }
        session.outputURL = target
        session.outputFileType = .m4a
        await session.export()
        guard session.status == .completed else { throw session.error ?? CocoaError(.fileReadUnknown) }

        let copy = AVURLAsset(url: target)
        let duration = try await copy.load(.duration).seconds
        let samples = try await samples(of: copy, rate: 11_025)
        return Soundtrack(
            id: id, title: source.deletingPathExtension().lastPathComponent, duration: duration,
            beats: BeatTracker.beats(in: samples, rate: 11_025)
        )
    }

    /// The whole file as mono samples.
    private nonisolated static func samples(of asset: AVAsset, rate: Double) async throws -> [Float] {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw CocoaError(.fileReadCorruptFile) }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            var chunk = [Float](repeating: 0, count: count)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: &chunk)
            samples += chunk
        }
        return samples
    }
}
