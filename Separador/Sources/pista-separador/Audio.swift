import AVFoundation

/// Raw audio on disk. It is mapped, not loaded.
struct RawAudio {
    let frames: Int
    private let data: Data

    init(_ file: URL) throws {
        data = try Data(contentsOf: file, options: .alwaysMapped)
        frames = data.count / 8
        guard frames > 1 else { throw CocoaError(.fileReadCorruptFile) }
    }

    func interleaved(_ range: Range<Int>) -> [Float] {
        [Float](unsafeUninitializedCapacity: range.count * 2) { buffer, count in
            data.copyBytes(to: UnsafeMutableRawBufferPointer(buffer), from: (range.lowerBound * 8)..<(range.upperBound * 8))
            count = range.count * 2
        }
    }

    /// The left channel and then the right one, as the model wants it.
    func planar(_ range: Range<Int>) -> [Float] {
        let samples = interleaved(range)
        var result = [Float](repeating: 0, count: samples.count)
        for frame in 0..<range.count {
            // A single bad sample would stop the whole song.
            result[frame] = samples[frame * 2].isFinite ? samples[frame * 2] : 0
            result[range.count + frame] = samples[frame * 2 + 1].isFinite ? samples[frame * 2 + 1] : 0
        }
        return result
    }
}

/// Writes the stems side by side, without loss and in half of the space that raw audio takes.
final class StemWriter {
    /// Stems are kept 6 dB down: a stem alone can go over full scale, and there it would be clipped.
    static let headroom: Float = 0.5

    private let stems: [String]
    private var files: [AVAudioFile]
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: true)!

    init(folder: URL, stems: [String]) throws {
        self.stems = stems
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 24,
        ]
        files = try (stems + ["original"]).map {
            try AVAudioFile(forWriting: folder.appendingPathComponent("\($0).caf"), settings: settings, commonFormat: .pcmFormatFloat32, interleaved: true)
        }
    }

    /// What the model leaves out of every stem goes into `other`, so that all of them together are the original again.
    func write(_ pieces: [[Float]], original: [Float]) throws {
        var pieces = pieces
        if let rest = stems.firstIndex(of: "other") {
            pieces[rest] = original
            for index in pieces.indices where index != rest {
                for sample in original.indices { pieces[rest][sample] -= pieces[index][sample] }
            }
        }
        for (file, piece) in zip(files, pieces + [original]) {
            guard !piece.isEmpty else { continue }
            let frames = AVAudioFrameCount(piece.count / 2)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw CocoaError(.fileWriteUnknown) }
            buffer.frameLength = frames
            let target = buffer.floatChannelData![0]
            for sample in piece.indices { target[sample] = piece[sample] * Self.headroom }
            try file.write(from: buffer)
        }
    }

    /// The files are complete only when they are closed.
    func finish() { files = [] }
}
