import AVFoundation
import Observation

/// Plays the original and the processed version of the same clip in step, so that switching between them is instant.
@MainActor
@Observable
final class StudioPlayer {
    struct Level: Equatable {
        var rms: Float = -60
        var peak: Float = -60
    }

    private(set) var time = 0.0
    private(set) var isPlaying = false
    private(set) var levels = [Level(), Level()]
    private(set) var hasResult = false
    /// True while the processed version is the one being heard.
    var hearsResult = false {
        didSet {
            applyVolumes()
            // Outside the clip there is no result to hear, so playback goes back to its start.
            if hearsResult, isPlaying, result != nil, result?.isPlaying != true { play() }
        }
    }
    var loops = false
    /// False while the window is covered. Then it only wakes up for the end of the clip.
    @ObservationIgnored var isWatched = true {
        didSet { if isWatched, !oldValue, isPlaying { startTicking() } }
    }
    /// Selected clip, in source time. Looping and the processed version stay inside it.
    @ObservationIgnored var clip: Range<Double>?

    @ObservationIgnored private var original: AVAudioPlayer?
    @ObservationIgnored private var result: AVAudioPlayer?
    @ObservationIgnored private var resultStart = 0.0
    @ObservationIgnored private var volumes: (original: Float, result: Float) = (1, 1)
    @ObservationIgnored private var ticker: Task<Void, Never>?

    /// Returns false when macOS cannot play the file.
    @discardableResult
    func load(_ file: URL?) -> Bool {
        pause()
        clearResult()
        original = file.flatMap { try? AVAudioPlayer(contentsOf: $0) }
        original?.isMeteringEnabled = true
        original?.prepareToPlay()
        time = 0
        return original != nil
    }

    func setResult(_ file: URL, start: Double) {
        result?.stop()
        result = try? AVAudioPlayer(contentsOf: file)
        result?.isMeteringEnabled = true
        result?.prepareToPlay()
        resultStart = start
        hasResult = result != nil
        if isPlaying { startPlayers() } else { applyVolumes() }
    }

    func clearResult() {
        result?.stop()
        result = nil
        hasResult = false
        applyVolumes()
    }

    /// Lowers the louder version by the loudness difference, so that louder is not mistaken for better.
    func setMatching(difference: Double?) {
        let gain = Float(pow(10, -abs(difference ?? 0) / 20))
        volumes = (difference ?? 0) > 0 ? (1, gain) : (gain, 1)
        applyVolumes()
    }

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard original != nil else { return }
        if hearsResult || loops, let clip, !clip.contains(time) { time = clip.lowerBound }
        startPlayers()
        isPlaying = true
        startTicking()
    }

    private func startTicking() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while let wait = self?.pause(beforeNextTick: ()) {
                try? await Task.sleep(for: .seconds(wait))
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    private func pause(beforeNextTick: Void) -> Double {
        if isWatched { return 1 / 30 }
        guard hearsResult || loops, let clip, let original else { return 1 }
        return min(max(clip.upperBound - original.currentTime, 0.01), 1)
    }

    func pause() {
        ticker?.cancel()
        original?.pause()
        result?.pause()
        if isPlaying { isPlaying = false }
        if levels != Self.silence { levels = Self.silence }
    }

    private static let silence = [Level(), Level()]

    func seek(to newTime: Double) {
        let new = min(max(0, newTime), original?.duration ?? 0)
        if new != time { time = new }
        if isPlaying { startPlayers() }
    }

    /// Both start at the same instant of the audio clock.
    private func startPlayers() {
        guard let original else { return }
        original.pause()
        result?.pause()
        original.currentTime = time
        applyVolumes()
        let start = original.deviceCurrentTime + 0.04
        original.play(atTime: start)
        if let result {
            let position = time - resultStart
            if position >= 0, position < result.duration {
                result.currentTime = position
                result.play(atTime: start)
            }
        }
    }

    private func applyVolumes() {
        let useResult = hearsResult && result != nil
        original?.setVolume(useResult ? 0 : volumes.original, fadeDuration: 0.015)
        result?.setVolume(useResult ? volumes.result : 0, fadeDuration: 0.015)
    }

    private func tick() {
        guard let original else { return }
        guard original.isPlaying else {
            time = 0
            pause()
            return
        }
        let before = time
        time = original.currentTime
        if hearsResult || loops, let clip, before < clip.upperBound, time >= clip.upperBound {
            time = clip.lowerBound
            if loops { startPlayers() } else { pause() }
            return
        }
        readLevels()
    }

    private func readLevels() {
        guard let player = hearsResult && result != nil ? result : original else { return }
        player.updateMeters()
        levels = [0, 1].map { channel in
            let source = min(channel, player.numberOfChannels - 1)
            return Level(rms: player.averagePower(forChannel: source), peak: player.peakPower(forChannel: source))
        }
    }
}
