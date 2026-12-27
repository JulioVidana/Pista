import PistaCore
import Foundation

/// Loudness of a piece of audio before and after processing.
struct RenderResult: Sendable {
    let before: Loudness
    let after: Loudness
    /// True when more gain would have asked too much of the limiter, so the target was not reached.
    let isCapped: Bool
}

/// Runs ffmpeg and ffprobe. Cancelling the task stops the process.
struct FFmpeg: Sendable {
    let directory: URL
    /// Work that nobody is waiting for gives way to playback and to the interface.
    var priority = QualityOfService.userInitiated

    func inBackground() -> FFmpeg { FFmpeg(directory: directory, priority: .utility) }

    /// Loudness already measured. Turning a knob would otherwise measure the same original again.
    private static let measured = Locked<[[String]: Loudness]>([:])

    // MARK: - Reading

    /// Everything about a file that is about to be opened. A file seen before comes from the cache.
    func analysis(of file: URL) async throws -> Analysis {
        let cache = AnalysisCache(folder: AppFolders.cache)
        let (key, known) = await Task.detached(priority: .userInitiated) {
            let key = cache.key(for: file)
            return (key, key.flatMap(cache.load))
        }.value
        if let known { return known }
        // A file whose chapters cannot be read is simply opened whole.
        let about = try? await description(of: file)
        let found = about?.chapters ?? []
        let envelope = try await envelope(of: file, duration: about?.duration)
        return await Task.detached(priority: .userInitiated) {
            let analysis = Analysis(envelope: envelope, chapters: found, cuts: SongDetector.candidates(in: envelope))
            if let key { cache.save(analysis, key) }
            return analysis
        }.value
    }

    /// Containers with an exact index: ffmpeg can start in the middle and land on the right sample.
    private static let divisible: Set<String> = ["m4a", "mp4", "wav"]
    private static let shortestPart = 120

    /// Long files are read in several parts at once, which gives the same result.
    func envelope(of file: URL, duration: Double? = nil) async throws -> Envelope {
        let most = max(1, min(ProcessInfo.processInfo.activeProcessorCount / 2, 6))
        let count = Self.divisible.contains(file.pathExtension.lowercased()) ? min(most, Int(duration ?? 0) / Self.shortestPart) : 1
        let envelope: Envelope
        if count > 1, let duration {
            let seconds = Int(duration) / count
            let parts = try await withThrowingTaskGroup(of: (Int, Envelope).self) { group in
                for index in 0..<count {
                    group.addTask { (index, try await read(file, from: index * seconds, seconds: index == count - 1 ? nil : seconds + Envelope.overlap)) }
                }
                var parts = [Envelope?](repeating: nil, count: count)
                for try await (index, part) in group { parts[index] = part }
                return parts.compactMap { $0 }
            }
            envelope = await Task.detached { Envelope.joining(parts, seconds: seconds) }.value
        } else {
            envelope = try await read(file, from: 0, seconds: nil)
        }
        guard envelope.duration > 0 else { throw ToolError("Este archivo no tiene audio.") }
        return envelope
    }

    /// Outline of several stems heard as one.
    func envelope(ofMix files: [URL]) async throws -> Envelope {
        let builder = Locked(EnvelopeBuilder())
        _ = try await run("ffmpeg", StemMix.outlineArguments(files)) { data in builder.withValue { $0.append(data) } }
        return builder.withValue { $0.finish() }
    }

    private func read(_ file: URL, from start: Int, seconds: Int?) async throws -> Envelope {
        let builder = Locked(EnvelopeBuilder())
        // The filters need some audio before the part to settle; it is read and dropped.
        let warmUp = min(start, 1)
        let skipped = Locked(warmUp * Envelope.sampleRate * 2)
        _ = try await run("ffmpeg", ["-v", "error", "-nostdin"]
            + (start > 0 ? ["-ss", String(start - warmUp)] : []) + (seconds.map { ["-t", String($0 + warmUp)] } ?? [])
            + ["-i", file.path, "-map", "0:a:0", "-ac", "1", "-ar", String(Envelope.sampleRate), "-f", "s16le", "-"]) { data in
            let rest = skipped.withValue { left in
                let dropped = min(left, data.count)
                left -= dropped
                return data.dropFirst(dropped)
            }
            if !rest.isEmpty { builder.withValue { $0.append(rest) } }
        }
        return builder.withValue { $0.finish() }
    }

    /// Duration, and chapters, which many long videos already use to mark each song.
    func description(of file: URL) async throws -> (duration: Double?, chapters: [TracklistEntry]) {
        struct Output: Decodable {
            struct Chapter: Decodable {
                let start_time: String
                let tags: [String: String]?
            }
            struct Format: Decodable { let duration: String? }
            let chapters: [Chapter]
            let format: Format?
        }
        let json = Locked(Data())
        _ = try await run("ffprobe", ["-v", "error", "-print_format", "json", "-show_chapters", "-show_entries", "format=duration", file.path]) { data in
            json.withValue { $0.append(data) }
        }
        let output = try JSONDecoder().decode(Output.self, from: json.withValue { $0 })
        return (output.format?.duration.flatMap(Double.init), output.chapters.map {
            TracklistEntry(time: Double($0.start_time), name: $0.tags?["title"] ?? "")
        })
    }

    func loudness(_ request: RenderRequest, filters: [String] = []) async throws -> Loudness {
        let arguments = request.measureArguments(filters: filters)
        let modified = (try? FileManager.default.attributesOfItem(atPath: request.source.path))?[.modificationDate] as? Date
        let key = arguments + ["\(modified?.timeIntervalSince1970 ?? 0)"]
        if let known = Self.measured.withValue({ $0[key] }) { return known }
        let log = try await run("ffmpeg", arguments)
        guard let loudness = Loudness.parse(log) else { throw ToolError("No se pudo medir el volumen.") }
        Self.measured.withValue {
            if $0.count > 500 { $0 = [:] }
            $0[key] = loudness
        }
        return loudness
    }

    // MARK: - Writing

    func render(_ request: RenderRequest, to output: URL) async throws -> RenderResult {
        let before = try await loudness(request)
        var filters: [String] = []
        var isCapped = false
        if request.settings.enabled {
            var measured = before
            if let tone = Mastering.toneFilter(request.settings, source: before) {
                filters = [tone]
                measured = try await loudness(request, filters: filters)
            }
            var gain = Mastering.gain(for: measured, target: request.settings.target)
            if Mastering.needsLimiter(gain, measured: measured) {
                let limited = try await loudness(request, filters: filters + [Mastering.levelFilter(gain: gain)])
                gain = Mastering.corrected(gain, measured: measured, limited: limited, target: request.settings.target)
            }
            filters.append(Mastering.levelFilter(gain: gain))
            isCapped = Mastering.isCapped(gain, measured: measured)
        } else if request.gain != 0 {
            filters = [Mastering.gainFilter(request.gain)]
        }
        _ = try await run("ffmpeg", request.renderArguments(filters: filters, output: output))

        var result = request
        result.source = output
        result.range = 0..<(request.range.upperBound - request.range.lowerBound + 1)
        return RenderResult(before: before, after: try await loudness(result), isCapped: isCapped)
    }

    /// The song as the separator reads it.
    func decode(_ file: URL, _ range: Range<Double>, to output: URL) async throws {
        _ = try await run("ffmpeg", StemMix.decodeArguments(file, range, to: output))
    }

    func mix(_ inputs: [(file: URL, gain: Float)], to output: URL) async throws {
        _ = try await run("ffmpeg", StemMix.arguments(inputs, to: output))
    }

    // MARK: - Process

    /// Returns what the tool wrote to standard error.
    private func run(
        _ tool: String, _ arguments: [String], onOutput: @escaping @Sendable (Data) -> Void = { _ in }
    ) async throws -> String {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = directory.appendingPathComponent(tool)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.qualityOfService = priority
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors

        let log: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                // Both pipes are read at once, so neither can fill up and block the tool.
                let group = DispatchGroup()
                let text = Locked("")
                DispatchQueue.global().async(group: group) {
                    let data = errors.fileHandleForReading.readDataToEndOfFile()
                    text.withValue { $0 = String(decoding: data, as: UTF8.self) }
                }
                Thread.detachNewThread {
                    while true {
                        let finished = autoreleasepool {
                            let data = output.fileHandleForReading.availableData
                            if !data.isEmpty { onOutput(data) }
                            return data.isEmpty
                        }
                        if finished { break }
                    }
                    group.wait()
                    process.waitUntilExit()
                    let log = text.withValue { $0 }
                    if process.terminationStatus == 0 {
                        continuation.resume(returning: log)
                    } else {
                        let reason = log.split(whereSeparator: \.isNewline).last.map(String.init)
                        let isUnreadable = reason?.contains("Invalid data found") == true
                        continuation.resume(throwing: ToolError(isUnreadable ? "no es un archivo de audio o está dañado." : reason ?? "\(tool) falló."))
                    }
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        try Task.checkCancellation()
        return log
    }
}

/// A value shared between threads.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withValue<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
