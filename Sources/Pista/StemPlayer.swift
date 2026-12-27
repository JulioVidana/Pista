import AVFoundation
import Observation
import PistaCore

/// Plays all the stems of a song, and the original, on the same clock. Every sample of one sounds with the same sample of the others.
@MainActor
@Observable
final class StemPlayer {
    private(set) var time = 0.0
    private(set) var isPlaying = false
    /// What comes out, for the main meter.
    private(set) var levels = [StudioPlayer.Level(), StudioPlayer.Level()]
    private(set) var duration = 0.0
    private(set) var problem: String?
    /// The original instead of the mix.
    var hearsOriginal = false { didSet { applyVolumes() } }
    var loops = false { didSet { if isPlaying, loops != oldValue { start() } } }
    /// What is repeated. Nil for the whole song.
    var region: Range<Double>? { didSet { if isPlaying, loops, region != oldValue { start() } } }
    var gains: [Stem: Float] = [:] { didSet { if gains != oldValue { applyVolumes() } } }
    /// False while the window is covered. Then it wakes up only to line up the next repetitions.
    @ObservationIgnored var isWatched = true { didSet { if isWatched, !oldValue, isPlaying { startTicking() } } }

    private struct Track {
        let node = AVAudioPlayerNode()
        let file: AVAudioFile
        let stem: Stem?
    }

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var tracks: [Track] = []
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var observer: NSObjectProtocol?
    private let meter = Locked<[StudioPlayer.Level]?>(nil)

    // The run that is playing, in samples: it starts at `origin`, goes to `end`, and then repeats `loop`.
    @ObservationIgnored private var origin: AVAudioFramePosition = 0
    @ObservationIgnored private var end: AVAudioFramePosition = 0
    @ObservationIgnored private var loop: Range<AVAudioFramePosition>?
    @ObservationIgnored private var repetitions = 0

    private static let rate = 44_100.0
    /// The inputs of a mixer only go up to 1, so the fader at +6 dB is that 1 and the master makes up for it.
    private static let faderTop: Float = 2
    private static let shortestLoop = 0.1

    /// `files` by stem, with the original under its own name.
    func load(_ files: [String: URL]) throws {
        unload()
        let engine = AVAudioEngine()
        let master = AVAudioUnitEQ(numberOfBands: 0)
        master.globalGain = 20 * log10(Self.faderTop / StemStore.headroom)
        let format = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 2)!
        let sum = AVAudioMixerNode()
        [sum, master].forEach(engine.attach)
        engine.connect(sum, to: master, format: format)
        engine.connect(master, to: engine.mainMixerNode, format: format)
        tracks = try files.map { Track(file: try AVAudioFile(forReading: $1), stem: Stem(rawValue: $0)) }
        for track in tracks {
            engine.attach(track.node)
            engine.connect(track.node, to: sum, format: track.file.processingFormat)
        }
        let meter = meter
        master.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in meter.withValue { $0 = Self.measure(buffer) } }
        self.engine = engine
        duration = Double(tracks.map(\.file.length).min() ?? 0) / Self.rate
        applyVolumes()
        // Sent when the headphones are plugged in or the output changes. The engine stops by itself.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.isPlaying { self.start() } }
        }
    }

    func unload() {
        pause()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.stop()
        engine = nil
        tracks = []
        (time, duration, region, hearsOriginal) = (0, 0, nil, false)
    }

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard engine != nil, duration > 0 else { return }
        if time >= duration - 0.01 { time = 0 }
        if loops, let region, !region.contains(time) { time = region.lowerBound }
        start()
    }

    func pause() {
        ticker?.cancel()
        tracks.forEach { $0.node.stop() }
        engine?.pause()
        if isPlaying { isPlaying = false }
        let silence = [StudioPlayer.Level(), StudioPlayer.Level()]
        if levels != silence { levels = silence }
    }

    func seek(to newTime: Double) {
        let new = min(max(0, newTime), duration)
        if new != time { time = new }
        if isPlaying { start() }
    }

    // MARK: - Playing

    private func start() {
        guard let engine else { return }
        tracks.forEach { $0.node.stop() }
        do {
            if !engine.isRunning { try engine.start() }
            problem = nil
        } catch {
            problem = "macOS no pudo abrir la salida de audio: \(error.localizedDescription)"
            return pause()
        }
        let length = AVAudioFramePosition(duration * Self.rate)
        let whole = region ?? 0..<duration
        let turn = AVAudioFramePosition(whole.lowerBound * Self.rate)..<min(length, AVAudioFramePosition(whole.upperBound * Self.rate))
        origin = min(AVAudioFramePosition(time * Self.rate), length)
        loop = loops && Double(turn.count) > Self.shortestLoop * Self.rate && origin < turn.upperBound ? turn : nil
        end = loop?.upperBound ?? length
        repetitions = 0
        schedule(origin..<end)
        lineUpRepetitions(played: 0)
        applyVolumes()
        // All of them at the same instant, a little ahead, so that no one is late.
        let when = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.06))
        tracks.forEach { $0.node.play(at: when) }
        if !isPlaying { isPlaying = true }
        startTicking()
    }

    private func schedule(_ range: Range<AVAudioFramePosition>) {
        guard !range.isEmpty else { return }
        for track in tracks { track.node.scheduleSegment(track.file, startingFrame: range.lowerBound, frameCount: AVAudioFrameCount(range.count), at: nil) }
    }

    /// Keeps a few seconds of repetitions waiting, so that the loop has no gap.
    private func lineUpRepetitions(played: AVAudioFramePosition) {
        guard let loop else { return }
        while (end - origin) + AVAudioFramePosition(repetitions * loop.count) - played < AVAudioFramePosition(5 * Self.rate) {
            schedule(loop)
            repetitions += 1
        }
    }

    private func applyVolumes() {
        for track in tracks {
            let gain: Float = if let stem = track.stem { hearsOriginal ? 0 : gains[stem] ?? 0 } else { hearsOriginal ? 1 : 0 }
            track.node.volume = gain / Self.faderTop
        }
    }

    private func startTicking() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while let isWatched = self?.isWatched {
                try? await Task.sleep(for: .seconds(isWatched ? 1.0 / 30 : 1))
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        guard let node = tracks.first?.node, let last = node.lastRenderTime, let now = node.playerTime(forNodeTime: last) else { return }
        let played = max(0, now.sampleTime)
        lineUpRepetitions(played: played)
        let first = end - origin
        if played < first {
            time = Double(origin + played) / Self.rate
        } else if let loop {
            time = Double(loop.lowerBound + (played - first) % AVAudioFramePosition(loop.count)) / Self.rate
        } else {
            pause()
            time = 0
            return
        }
        if let new = meter.withValue({ $0 }) { levels = new }
    }

    private nonisolated static func measure(_ buffer: AVAudioPCMBuffer) -> [StudioPlayer.Level] {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return [.init(), .init()] }
        return (0..<2).map { channel in
            let samples = UnsafeBufferPointer(start: data[min(channel, Int(buffer.format.channelCount) - 1)], count: Int(buffer.frameLength))
            var (peak, power): (Float, Float) = (0, 0)
            for sample in samples {
                peak = max(peak, abs(sample))
                power += sample * sample
            }
            return .init(rms: 10 * log10(max(power / Float(samples.count), 1e-6)), peak: 20 * log10(max(peak, 1e-3)))
        }
    }
}
