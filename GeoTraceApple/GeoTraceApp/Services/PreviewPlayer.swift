import AVFoundation
import Observation

/// Runs a studio preview against the real clock, with the music in step.
@Observable
@MainActor
final class PreviewPlayer {
    private(set) var elapsed = 0.0
    private(set) var isPlaying = false
    var duration = 0.1 { didSet { if elapsed > duration { seek(to: 0) } } }

    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var audio: AVAudioPlayer?
    @ObservationIgnored private var audioURL: URL?
    @ObservationIgnored private var music: SoundPlan.Music?
    /// `elapsed` was this at that moment.
    @ObservationIgnored private var anchor = (elapsed: 0.0, date: Date())

    func setMusic(_ music: SoundPlan.Music?) {
        self.music = music
        if music?.url != audioURL {
            audio?.stop()
            audioURL = music?.url
            audio = music.flatMap { try? AVAudioPlayer(contentsOf: $0.url) }
            audio?.prepareToPlay()
        }
        audio?.volume = Float(music?.volume ?? 0)
        if isPlaying { alignMusic(force: true) }
    }

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard !isPlaying else { return }
        isPlaying = true
        anchor = (elapsed, Date())
        // Heard even with the ring switch on silent, like any video
        if audio != nil { try? AVAudioSession.sharedInstance().setCategory(.playback) }
        alignMusic(force: true)
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled else { return }
                self?.tick()
            }
        }
    }

    func pause() {
        isPlaying = false
        clock?.cancel()
        clock = nil
        audio?.pause()
    }

    func seek(to time: Double) {
        elapsed = min(max(0, time), duration)
        anchor = (elapsed, Date())
        if isPlaying { alignMusic(force: true) }
    }

    private func tick() {
        let next = anchor.elapsed + Date().timeIntervalSince(anchor.date)
        if next >= duration {
            seek(to: 0)
        } else {
            elapsed = next
            alignMusic(force: false)
        }
    }

    private func alignMusic(force: Bool) {
        guard let audio, let music else { return }
        let length = audio.duration - music.start
        guard length > 0.1 else { return }
        let expected = music.start + elapsed.truncatingRemainder(dividingBy: length)
        if force || !audio.isPlaying || abs(audio.currentTime - expected) > 0.25 {
            audio.currentTime = expected
            audio.play()
        }
    }
}
