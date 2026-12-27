import Accelerate
import Foundation

/// Loudness outline of a file: what the waveform draws and what silence detection reads.
public struct Envelope: Sendable, Equatable {
    public static let sampleRate = 8000
    /// Fine enough to place the edge of a drum hit.
    public static let peaksPerSecond = 200
    public static let levelsPerSecond = 20

    /// Highest absolute sample, 0...1, `peaksPerSecond` times a second.
    public internal(set) var peaks: [Float] = []
    /// RMS in dBFS, `levelsPerSecond` times a second.
    public internal(set) var levels: [Float] = [] { didSet { powers = levels.map { pow(10, $0 / 10) } } }
    /// `levels` as power, which is what can be averaged. Kept so that drawing does not work it out each time.
    private var powers: [Float] = []
    public internal(set) var spectrum = Spectrum()

    public init() {}

    public var duration: Double { Double(peaks.count) / Double(Self.peaksPerSecond) }

    /// Loudness and peak at `time`, in dBFS.
    public func level(at time: Double) -> (rms: Float, peak: Float) {
        let (level, peak) = (Int(time * Double(Self.levelsPerSecond)), Int(time * Double(Self.peaksPerSecond)))
        guard levels.indices.contains(level), peaks.indices.contains(peak) else { return (-100, -100) }
        return (levels[level], 20 * log10(max(peaks[max(0, peak - 3)...peak].max() ?? 0, 1e-5)))
    }

    /// Where to cut near `time`, always in whole hundredths of a second, as times are shown. It moves to a clear quiet
    /// point, much softer than what surrounds it, when there is one within `distance` seconds.
    public func cutPoint(near time: Double, within distance: Double) -> Double {
        let typed = (time * 100).rounded()
        let perHundredth = Self.peaksPerSecond / 100
        // The loudest sample in the hundredth before and after a time.
        func level(_ hundredth: Int) -> Float {
            peaks[max(0, (hundredth - 1) * perHundredth)..<min(peaks.count, (hundredth + 1) * perHundredth)].max() ?? 0
        }
        let reach = Int(distance * 100)
        let (first, last) = (max(1, Int(typed) - reach), min(Int(duration * 100) - 1, Int(typed) + reach))
        guard reach > 0, first <= last else { return typed / 100 }
        let candidates = (first...last).map { (time: $0, level: level($0)) }
        let quietest = candidates.min { ($0.level, abs($0.time - Int(typed))) < ($1.level, abs($1.time - Int(typed))) }!
        let around = (max(1, first - 10)...min(Int(duration * 100) - 1, last + 10)).map(level).max() ?? 0
        return quietest.level < 0.1 && quietest.level < around * 0.25 ? Double(quietest.time) / 100 : typed / 100
    }

    /// From the first to the last sound, without the silence at the ends of the file.
    public var audibleRange: Range<Double>? {
        guard let first = levels.firstIndex(where: { $0 >= -50 }), let last = levels.lastIndex(where: { $0 >= -50 }) else { return nil }
        let rate = Double(Self.levelsPerSecond)
        return Double(first) / rate..<Double(last + 1) / rate
    }

    /// `range` without the silence at its edges. A range that is silent throughout is returned as it came.
    public func trimmed(_ range: Range<Double>) -> Range<Double> {
        let rate = Double(Self.peaksPerSecond)
        let audible: Float = 0.00316 // -50 dBFS
        let first = max(0, Int(range.lowerBound * rate))
        let last = min(peaks.count, Int((range.upperBound * rate).rounded(.up)))
        guard first < last,
              let begin = peaks[first..<last].firstIndex(where: { $0 >= audible }),
              let end = peaks[first..<last].lastIndex(where: { $0 >= audible }) else { return range }
        // Starts right on the attack, as a pad needs, and leaves a tail for the reverb.
        let lower = max(range.lowerBound, Double(begin) / rate - 0.005)
        let upper = min(range.upperBound, Double(end + 1) / rate + 0.25)
        return lower < upper ? lower..<upper : range
    }
}

/// One column of a drawn waveform, both values 0...1.
public struct WaveColumn: Sendable, Equatable {
    /// Outline: how high the peaks reach.
    public let peak: Float
    /// Core: how loud it is on average (RMS).
    public let body: Float
}

extension Envelope {
    /// `count` columns of `step` seconds from `start`. A column that covers many peaks shows how high they usually
    /// reach and not only the highest one; otherwise a whole song looks like a solid block.
    public func columns(from start: Double, step: Double, count: Int) -> [WaveColumn] {
        guard !peaks.isEmpty, !levels.isEmpty, step > 0, count > 0 else { return [] }
        let empty = WaveColumn(peak: 0, body: 0)
        return peaks.withUnsafeBufferPointer { peaks in
            powers.withUnsafeBufferPointer { powers in
                (0..<count).map { column in
                    let from = start + Double(column) * step
                    let first = Int((from * Double(Self.peaksPerSecond)).rounded(.down))
                    guard first >= 0, first < peaks.count else { return empty }
                    let last = min(max(first, Int((from + step) * Double(Self.peaksPerSecond)) - 1), peaks.count - 1)
                    var (highest, sum) = (peaks[first], peaks[first])
                    if last > first {
                        let length = vDSP_Length(last - first + 1)
                        vDSP_maxv(peaks.baseAddress! + first, 1, &highest, length)
                        vDSP_sve(peaks.baseAddress! + first, 1, &sum, length)
                    }
                    let peak = min(0.3 * highest + 0.7 * sum / Float(last - first + 1), 1)
                    return WaveColumn(peak: peak, body: min(Self.body(powers, from: from, step: step), peak))
                }
            }
        }
    }

    private static func body(_ powers: UnsafeBufferPointer<Float>, from start: Double, step: Double) -> Float {
        func power(_ index: Int) -> Float { powers[min(max(index, 0), powers.count - 1)] }
        let position = start * Double(levelsPerSecond)
        let span = step * Double(levelsPerSecond)
        guard span >= 1 else {
            // Closer than one level per column: goes smoothly from the middle of one to the next.
            let middle = position + span / 2 - 0.5
            let part = Float(middle - middle.rounded(.down))
            let index = Int(middle.rounded(.down))
            return (power(index) * (1 - part) + power(index + 1) * part).squareRoot()
        }
        let first = min(Int(position), powers.count - 1)
        let last = min(max(first, Int(position + span) - 1), powers.count - 1)
        var mean: Float = 0
        vDSP_meanv(powers.baseAddress! + first, 1, &mean, vDSP_Length(last - first + 1))
        return mean.squareRoot()
    }

    /// The whole file in a few bars, one byte each, with the loudest one at full height.
    public var thumbnail: Data {
        let bars = 96
        let heights = columns(from: 0, step: duration / Double(bars), count: bars).map(\.peak)
        let highest = max(heights.max() ?? 0, 0.05)
        return Data(heights.map { UInt8(min($0 / highest, 1) * 255) })
    }
}

/// Builds an envelope from signed 16-bit little-endian mono audio that arrives in pieces.
public struct EnvelopeBuilder {
    private static let peakLength = Envelope.sampleRate / Envelope.peaksPerSecond
    private static let levelLength = Envelope.sampleRate / Envelope.levelsPerSecond

    private var peaks: [Float] = []
    private var levels: [Float] = []
    private var spectrum = SpectrumBuilder()
    private var oddByte: UInt8?
    /// Samples that do not fill a level yet.
    private var pending: [Float] = []

    public init() {}

    public mutating func append(_ data: Data) {
        guard !data.isEmpty else { return }
        var bytes = data
        if let oddByte { bytes.insert(oddByte, at: bytes.startIndex) }
        oddByte = bytes.count % 2 == 1 ? bytes.removeLast() : nil
        let count = bytes.count / 2
        guard count > 0 else { return }

        // Exactly what dividing each sample by 32768 gives.
        let samples = [Float](unsafeUninitializedCapacity: count) { output, used in
            withUnsafeTemporaryAllocation(of: Int16.self, capacity: count) { integers in
                bytes.copyBytes(to: UnsafeMutableRawBufferPointer(integers), count: count * 2)
                vDSP_vflt16(integers.baseAddress!, 1, output.baseAddress!, 1, vDSP_Length(count))
            }
            var scale: Float = 1 / 32768
            vDSP_vsmul(output.baseAddress!, 1, &scale, output.baseAddress!, 1, vDSP_Length(count))
            used = count
        }
        spectrum.append(samples)
        pending += samples
        let whole = pending.count / Self.levelLength * Self.levelLength
        measure(whole)
        pending.removeFirst(whole)
    }

    public mutating func finish() -> Envelope {
        measure(pending.count)
        pending = []
        var envelope = Envelope()
        envelope.peaks = peaks
        envelope.levels = levels
        envelope.spectrum = spectrum.spectrum
        return envelope
    }

    /// Reads the first `count` pending samples. Only at the end of the file may the last group be short.
    private mutating func measure(_ count: Int) {
        pending.withUnsafeBufferPointer { samples in
            for start in stride(from: 0, to: count, by: Self.peakLength) {
                var peak: Float = 0
                vDSP_maxmgv(samples.baseAddress! + start, 1, &peak, vDSP_Length(min(Self.peakLength, count - start)))
                peaks.append(peak)
            }
            for start in stride(from: 0, to: count, by: Self.levelLength) {
                var energy: Float = 0
                vDSP_measqv(samples.baseAddress! + start, 1, &energy, vDSP_Length(min(Self.levelLength, count - start)))
                levels.append(10 * log10(max(energy, 1e-10)))
            }
        }
    }
}

extension Envelope {
    /// Extra audio that every part but the last must bring, for the frames of the spectrum that start in it and end in the next.
    public static let overlap = 1

    /// Joins parts of one file that were read at the same time. Each covers `seconds`, except the last one, which goes to the end.
    public static func joining(_ parts: [Envelope], seconds: Int) -> Envelope {
        var (peaks, levels, spectrum): ([Float], [Float], Spectrum) = ([], [], Spectrum())
        let frames = seconds * Int(Spectrum.framesPerSecond) * Spectrum.width
        for (index, part) in parts.enumerated() {
            let isLast = index == parts.count - 1
            peaks += isLast ? part.peaks[...] : part.peaks.prefix(seconds * peaksPerSecond)
            levels += isLast ? part.levels[...] : part.levels.prefix(seconds * levelsPerSecond)
            spectrum.bands += isLast ? part.spectrum.bands[...] : part.spectrum.bands.prefix(frames)
            spectrum.notes += isLast ? part.spectrum.notes[...] : part.spectrum.notes.prefix(frames)
        }
        var envelope = Envelope()
        envelope.peaks = peaks
        envelope.levels = levels
        envelope.spectrum = spectrum
        return envelope
    }
}
