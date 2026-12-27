import CryptoKit
import Foundation

/// What the app learns by reading a whole file once.
public struct Analysis: Sendable, Equatable {
    public let envelope: Envelope
    public let chapters: [TracklistEntry]
    /// Possible changes of song, best first.
    public let cuts: [SongCut]

    public init(envelope: Envelope, chapters: [TracklistEntry], cuts: [SongCut]) {
        self.envelope = envelope
        self.chapters = chapters
        self.cuts = cuts
    }
}

/// Keeps the analysis of each file, so that opening it again takes no time. It can be deleted at any moment.
public struct AnalysisCache: Sendable {
    /// Raise it when the analysis changes, so that old results are not used.
    static let algorithm = 1

    public let folder: URL
    /// The files used longest ago go first when the folder grows past this.
    let limit: Int

    public init(folder: URL, limit: Int = 200_000_000) {
        self.folder = folder
        self.limit = limit
    }

    /// Changes when the file is replaced or edited. Nil when it cannot be read.
    public func key(for file: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = attributes[.size] as? Int, let date = attributes[.modificationDate] as? Date else { return nil }
        let text = "\(Self.algorithm)|\(size)|\(date.timeIntervalSince1970)|\(file.path)"
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func file(_ key: String) -> URL { folder.appendingPathComponent(key + ".onda") }

    public func load(_ key: String) -> Analysis? {
        let file = file(key)
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), let analysis = Self.decode(data) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return analysis
    }

    public func save(_ analysis: Analysis, _ key: String) {
        guard let data = Self.encode(analysis) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file(key), options: .atomic)
        prune()
    }

    private func prune() {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        let known = files.filter { $0.pathExtension == "onda" }
            .compactMap { file in (try? file.resourceValues(forKeys: keys)).map { (file, $0.fileSize ?? 0, $0.contentModificationDate ?? .distantPast) } }
            .sorted { $0.2 > $1.2 }
        var total = 0
        for (file, size, _) in known {
            total += size
            if total > limit { try? FileManager.default.removeItem(at: file) }
        }
    }

    // MARK: - Format: a magic number, six counts, the numbers as they are in memory, and the chapters as JSON.

    private static let magic: UInt32 = 0x3141_4144

    private struct Chapter: Codable {
        let time: Double?
        let name: String
    }

    static func encode(_ analysis: Analysis) -> Data? {
        guard let chapters = try? JSONEncoder().encode(analysis.chapters.map { Chapter(time: $0.time, name: $0.name) }) else { return nil }
        let envelope = analysis.envelope
        let numbers = [envelope.peaks, envelope.levels, envelope.spectrum.bands, envelope.spectrum.notes]
        let cuts = analysis.cuts.flatMap { [$0.time, $0.score] }
        var data = Data()
        for value in [magic] + (numbers.map(\.count) + [cuts.count, chapters.count]).map({ UInt32($0) }) {
            withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
        }
        numbers.forEach { $0.withUnsafeBytes { data.append(contentsOf: $0) } }
        cuts.withUnsafeBytes { data.append(contentsOf: $0) }
        return data + chapters
    }

    /// Nil when the file is cut short or is not one of these.
    static func decode(_ data: Data) -> Analysis? {
        var position = data.startIndex
        func read<Value>(_ type: Value.Type, _ count: Int) -> [Value]? {
            let size = count * MemoryLayout<Value>.stride
            guard data.endIndex - position >= size else { return nil }
            defer { position += size }
            return [Value](unsafeUninitializedCapacity: count) { buffer, used in
                data.copyBytes(to: UnsafeMutableRawBufferPointer(buffer), from: position..<(position + size))
                used = count
            }
        }
        guard let header = read(UInt32.self, 7), header[0] == magic else { return nil }
        let counts = header.dropFirst().map(Int.init)
        guard let peaks = read(Float.self, counts[0]), let levels = read(Float.self, counts[1]),
              let bands = read(Float.self, counts[2]), let notes = read(Float.self, counts[3]),
              let cuts = read(Double.self, counts[4]), cuts.count % 2 == 0, !peaks.isEmpty,
              data.endIndex - position == counts[5],
              let chapters = try? JSONDecoder().decode([Chapter].self, from: data[position...]) else { return nil }
        var envelope = Envelope()
        envelope.peaks = peaks
        envelope.levels = levels
        envelope.spectrum.bands = bands
        envelope.spectrum.notes = notes
        return Analysis(
            envelope: envelope, chapters: chapters.map { TracklistEntry(time: $0.time, name: $0.name) },
            cuts: stride(from: 0, to: cuts.count, by: 2).map { SongCut(time: cuts[$0], score: cuts[$0 + 1]) })
    }
}
