import CryptoKit
import Foundation

/// One of the parts that a song is separated into. The raw values are those of the model.
public enum Stem: String, Codable, CaseIterable, Sendable {
    case vocals, drums, bass, guitar, piano, other

    public var name: String {
        switch self {
        case .vocals: "Voz"
        case .drums: "Batería"
        case .bass: "Bajo"
        case .guitar: "Guitarra"
        case .piano: "Piano"
        case .other: "Otros"
        }
    }
}

/// A line of the mixer: one stem, or several that are heard as one.
public enum Lane: String, Codable, Sendable {
    case vocals, instrumental, drums, bass, guitar, piano, other

    public var stems: [Stem] { self == .instrumental ? [.drums, .bass, .other] : [Stem(rawValue: rawValue)!] }
    public var name: String { self == .instrumental ? "Instrumental" : stems[0].name }
}

/// Files that the separation needs. They are not part of the app: they are downloaded the first time.
public struct SeparationModel: Equatable, Sendable, Identifiable {
    public struct File: Equatable, Sendable {
        public let name: String
        public let size: Int64
        public let sha256: String
        /// Fixed to one revision, so that what is downloaded is what was tested.
        public var url: URL { URL(string: "https://huggingface.co/ssmall256/demucs-mlx/resolve/35ecb1a906ec420b1a28069db575ad070d35860e/\(name)")! }
    }

    public let id: String
    public let files: [File]
    public let stems: [Stem]
    public var size: Int64 { files.reduce(0) { $0 + $1.size } }

    public static let four = SeparationModel(
        id: "htdemucs",
        files: [
            File(name: "htdemucs_config.json", size: 4215, sha256: "23657b19db14771aecf366ceedbf846c1386836c10043c97f4569acf05526b78"),
            File(name: "htdemucs.safetensors", size: 168_005_865, sha256: "339d267a7a6983a11eedbdc00413c602a65e9b9103f695fb5c2b2a481cd9d297"),
        ],
        stems: [.drums, .bass, .other, .vocals])

    public static let six = SeparationModel(
        id: "htdemucs_6s",
        files: [
            File(name: "htdemucs_6s_config.json", size: 4302, sha256: "d5e18c0209be583027d6eb5ec3013a02cd7ef55bc3096e644d8d3577d92e9bd0"),
            File(name: "htdemucs_6s.safetensors", size: 109_726_583, sha256: "d298f7f746bf53c21baad44fb08e88807ef47feb551dd22f1601a546c85b8e02"),
        ],
        stems: [.drums, .bass, .other, .vocals, .guitar, .piano])

    public static let all = [four, six]
}

public enum SeparationMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case voice, four, six

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .voice: "Voz e instrumental"
        case .four: "4 pistas"
        case .six: "6 pistas"
        }
    }

    /// The first two use the same model, so going from one to the other takes no time.
    public var model: SeparationModel { self == .six ? .six : .four }

    public var lanes: [Lane] {
        switch self {
        case .voice: [.vocals, .instrumental]
        case .four: [.vocals, .drums, .bass, .other]
        case .six: [.vocals, .drums, .bass, .guitar, .piano, .other]
        }
    }
}

/// How each lane is heard.
public struct Mix: Codable, Equatable, Sendable {
    public struct Channel: Codable, Equatable, Sendable {
        /// In dB. The lowest value is silence.
        public var volume = 0.0
        public var isMuted = false
        public var isSolo = false

        public init(volume: Double = 0, isMuted: Bool = false, isSolo: Bool = false) {
            self.volume = volume
            self.isMuted = isMuted
            self.isSolo = isSolo
        }
    }

    public static let volumes = -48.0...6.0

    private var channels: [String: Channel] = [:]

    public init() {}

    public subscript(lane: Lane) -> Channel {
        get { channels[lane.rawValue] ?? Channel() }
        set { channels[lane.rawValue] = newValue == Channel() ? nil : newValue }
    }

    /// 1 leaves the lane as it is. While something is on solo, only that is heard. Mute always wins.
    public func gain(of lane: Lane, among lanes: [Lane]) -> Float {
        let channel = self[lane]
        guard !channel.isMuted, channel.volume > Self.volumes.lowerBound, channel.isSolo || !lanes.contains(where: { self[$0].isSolo }) else { return 0 }
        return Float(pow(10, channel.volume / 20))
    }

    /// Every stem that sounds, and how much.
    public func gains(_ lanes: [Lane]) -> [Stem: Float] {
        var gains: [Stem: Float] = [:]
        for lane in lanes {
            let gain = gain(of: lane, among: lanes)
            if gain > 0 { lane.stems.forEach { gains[$0] = gain } }
        }
        return gains
    }

    /// Mixes that are one click away.
    public enum Quick: String, CaseIterable, Identifiable, Sendable {
        case all = "Todo", noVoice = "Sin voz", noDrums = "Sin batería", drums = "Solo batería", voice = "Solo voz"

        public var id: String { rawValue }

        /// In two lanes the drums are inside the instrumental, so they cannot be taken apart.
        public func isPossible(_ lanes: [Lane]) -> Bool { self == .all || lanes.contains(lane) }

        fileprivate var lane: Lane { self == .noVoice || self == .voice ? .vocals : .drums }
    }

    /// The volumes stay as they are.
    public mutating func apply(_ quick: Quick, _ lanes: [Lane]) {
        for lane in lanes {
            self[lane].isMuted = (quick == .noVoice || quick == .noDrums) && lane == quick.lane
            self[lane].isSolo = (quick == .drums || quick == .voice) && lane == quick.lane
        }
    }

    public func matches(_ quick: Quick, _ lanes: [Lane]) -> Bool {
        var other = self
        other.apply(quick, lanes)
        return other == self
    }
}

/// A song that was separated, as it is saved in the project. The audio of the stems is kept apart, in `StemStore`.
public struct Separation: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    /// The file that the song comes from.
    public var audio: AudioReference
    public var start: Double
    public var end: Double
    public var mode: SeparationMode
    public var mix = Mix()

    public init(id: UUID = UUID(), name: String, audio: AudioReference, range: Range<Double>, mode: SeparationMode) {
        self.id = id
        self.name = name
        self.audio = audio
        start = range.lowerBound
        end = range.upperBound
        self.mode = mode
    }

    public var range: Range<Double> { start..<end }
    public var length: Double { end - start }

    var isValid: Bool { start.isFinite && end.isFinite && 0 <= start && start < end }
}

/// Points to an audio file and finds it again after it is moved or renamed.
public struct AudioReference: Codable, Equatable, Sendable {
    public var path: String
    public var bookmark: Data?

    public init(url: URL, bookmark: Data?) {
        path = url.path
        self.bookmark = bookmark
    }

    public var fileName: String { URL(fileURLWithPath: path).lastPathComponent }

    /// Where the audio is now, or nil when it cannot be found.
    public func locate() -> URL? {
        if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        var isStale = false
        guard let bookmark,
              let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &isStale),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}

/// The audio of the stems. They can be made again from the original, so the ones used longest ago go first when they take too much.
public struct StemStore: Sendable {
    /// Stems are kept 6 dB down, because one alone can go over full scale.
    public static let headroom: Float = 0.5
    /// The whole song, next to its stems.
    public static let original = "original"
    /// Raise it when the separation changes, so that old results are not used.
    static let algorithm = 1

    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    /// The same stretch of the same file, with the same model, has the same key. It does not depend on where the file is.
    public func key(for file: URL, range: Range<Double>, model: SeparationModel) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        var hash = SHA256()
        hash.update(data: Data("\(Self.algorithm)|\(model.id)|\(size)|\(milliseconds(range.lowerBound))|\(milliseconds(range.upperBound))".utf8))
        // Three pieces tell two files apart without reading hundreds of MB.
        for position in [0, size / 2, size > 65_536 ? size - 65_536 : 0] {
            guard (try? handle.seek(toOffset: position)) != nil, let piece = try? handle.read(upToCount: 65_536) else { return nil }
            hash.update(data: piece)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func milliseconds(_ time: Double) -> Int { Int((time * 1000).rounded()) }

    private func folder(_ key: String) -> URL { folder.appendingPathComponent(key, isDirectory: true) }

    /// The files of a finished separation, by name, or nil when it has to be made. It counts as used now.
    public func files(_ key: String, _ model: SeparationModel) -> [String: URL]? {
        let folder = folder(key)
        let names = model.stems.map(\.rawValue) + [Self.original]
        let files = Dictionary(uniqueKeysWithValues: names.map { ($0, folder.appendingPathComponent("\($0).caf")) })
        guard files.values.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.path)
        return files
    }

    /// An empty folder to work in. Its stems are found only after `finish`.
    public func begin() throws -> URL {
        let work = folder.appendingPathComponent("en-curso-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        return work
    }

    public func finish(_ work: URL, _ key: String) throws {
        if FileManager.default.fileExists(atPath: folder(key).path) { try FileManager.default.removeItem(at: folder(key)) }
        try FileManager.default.moveItem(at: work, to: folder(key))
    }

    /// Takes away what an interrupted separation left. Only at launch, before any starts.
    public func removeUnfinished() {
        for name in names() where name.hasPrefix("en-curso-") { try? FileManager.default.removeItem(at: folder(name)) }
    }

    public func size() -> Int { finished().reduce(0) { $0 + $1.size } }

    /// `kept` are the ones on screen: they stay even when they alone take more than `limit`.
    public func prune(limit: Int, keeping kept: Set<String>) {
        var total = 0
        for item in finished().sorted(by: { (kept.contains($0.key) ? 1 : 0, $0.date) > (kept.contains($1.key) ? 1 : 0, $1.date) }) {
            total += item.size
            if total > limit, !kept.contains(item.key) { try? FileManager.default.removeItem(at: folder(item.key)) }
        }
    }

    public func removeAll(keeping kept: Set<String> = []) {
        for item in finished() where !kept.contains(item.key) { try? FileManager.default.removeItem(at: folder(item.key)) }
    }

    private func names() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }

    private func finished() -> [(key: String, size: Int, date: Date)] {
        names().filter { $0.count == 64 }.map { key in
            let folder = folder(key)
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            let size = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
            let date = (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date
            return (key, size, date ?? .distantPast)
        }
    }
}

/// What the separator says, one line at a time.
public enum SeparatorEvent: Equatable, Sendable {
    case progress(Double)
    case finished
    case failed(String)

    public static func parse(_ line: String) -> SeparatorEvent? {
        guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
        if let progress = message["progress"] as? Double { return .progress(min(max(progress, 0), 1)) }
        if message["stems"] != nil { return .finished }
        return (message["error"] as? String).map(SeparatorEvent.failed)
    }
}

/// ffmpeg arguments that put stems together.
public enum StemMix {
    /// Room for the raw audio and for the stems at their largest. What is really used is about half.
    public static func neededSpace(seconds: Double, stems: Int) -> Int {
        Int(seconds * 44_100) * (8 + (stems + 1) * 6)
    }

    /// The song as the separator reads it: raw, 32-bit float, stereo, 44.1 kHz.
    public static func decodeArguments(_ file: URL, _ range: Range<Double>, to output: URL) -> [String] {
        ["-v", "error", "-nostdin", "-y", "-ss", Mastering.decimal(range.lowerBound), "-t", Mastering.decimal(range.upperBound - range.lowerBound),
         "-i", file.path, "-map", "0:a:0", "-ac", "2", "-ar", "44100", "-f", "f32le", output.path]
    }

    /// The sum as signed 16-bit mono at the rate of an envelope, on standard output. It stays 6 dB down, as the stems are.
    public static func outlineArguments(_ files: [URL]) -> [String] {
        ["-v", "error", "-nostdin"] + files.flatMap { ["-i", $0.path] }
            + ["-filter_complex", files.indices.map { "[\($0):a]" }.joined() + "amix=inputs=\(files.count):normalize=0:duration=longest[out]",
               "-map", "[out]", "-ac", "1", "-ar", String(Envelope.sampleRate), "-f", "s16le", "-"]
    }

    /// In 32-bit float, where nothing can be clipped.
    public static func arguments(_ inputs: [(file: URL, gain: Float)], to output: URL) -> [String] {
        let volumes = inputs.enumerated().map { index, input in
            "[\(index):a]volume=\(String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), input.gain / StemStore.headroom)):precision=float[a\(index)]"
        }
        let mix = inputs.indices.map { "[a\($0)]" }.joined() + "amix=inputs=\(inputs.count):normalize=0:duration=longest[out]"
        return ["-v", "error", "-nostdin", "-y"] + inputs.flatMap { ["-i", $0.file.path] }
            + ["-filter_complex", (volumes + [mix]).joined(separator: ";"), "-map", "[out]", "-c:a", "pcm_f32le", output.path]
    }

    /// Change of volume, in dB and never up, that keeps every file under full scale. All of them get the same one, so that they still add up.
    public static func safeGain(peaks: [Double?]) -> Double {
        min(0, -0.3 - (peaks.compactMap { $0 }.max() ?? -60))
    }
}
