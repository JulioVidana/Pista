import Accelerate
import Foundation

/// A place where one song may end and another begin.
public struct SongCut: Equatable, Sendable {
    public let time: Double
    /// How much it looks like a change of song.
    public let score: Double

    public init(time: Double, score: Double) {
        self.time = time
        self.score = score
    }
}

/// Finds changes of song. Many mixes have no real silence, so it weighs how much the sound drops
/// against how different timbre, harmony and volume are on each side.
public enum SongDetector {
    /// Generous on purpose: a cut too many is quicker to remove than a missing one is to find.
    /// Scores from here up are taken as a change of song when nobody says how many songs there are.
    public static let automaticScore = 3.5

    private static let rate = Double(Envelope.levelsPerSecond)
    private static let silence: Float = -45

    /// Every candidate, best first.
    public static func candidates(in envelope: Envelope) -> [SongCut] {
        let levels = envelope.levels
        guard let first = levels.firstIndex(where: { $0 >= -50 }), let last = levels.lastIndex(where: { $0 >= -50 }) else { return [] }
        let smooth = smoothed(levels)
        var dips: [Int] = []
        let reach = 60 // 3 s to each side
        for index in stride(from: first + 20, to: last - 20, by: 1) {
            if smooth[index] <= vDSP.minimum(smooth[max(0, index - reach)...min(smooth.count - 1, index + reach)]), dips.last.map({ index - $0 > reach }) ?? true { dips.append(index) }
        }
        return dips.compactMap { score(at: $0, levels: levels, smooth: smooth, spectrum: envelope.spectrum) }
            .sorted { $0.score > $1.score }
    }

    /// The best cuts that keep every song at least `minTrack` seconds long.
    /// With `songs` it returns as many as needed for that number; without it, only the clear ones.
    public static func cuts(_ candidates: [SongCut], envelope: Envelope, songs: Int? = nil, minTrack: Double) -> [Double] {
        guard let sound = envelope.audibleRange else { return [] }
        var edges = [sound.lowerBound, sound.upperBound]
        for cut in candidates {
            if let songs { if edges.count - 1 >= songs { break } } else if cut.score < automaticScore { break }
            if edges.allSatisfy({ abs($0 - cut.time) >= minTrack }) { edges.append(cut.time) }
        }
        return edges.dropFirst(2).sorted()
    }

    /// Average power over 0.3 s, in dB.
    private static func smoothed(_ levels: [Float]) -> [Float] {
        let power = levels.map { pow(10, $0 / 10) }
        return power.indices.map { index in
            let window = power[max(0, index - 3)..<min(power.count, index + 3)]
            return 10 * log10(max(window.reduce(0, +) / Float(window.count), 1e-10))
        }
    }

    private static func score(at index: Int, levels: [Float], smooth: [Float], spectrum: Spectrum) -> SongCut? {
        let time = Double(index) / rate
        let frame = Int(((time - Spectrum.offset) * Spectrum.framesPerSecond).rounded())
        // 12 s to each side, without the second closest to the cut.
        let left = max(0, frame - 48)..<max(1, frame - 3)
        let right = min(frame + 3, spectrum.frameCount)..<min(frame + 48, spectrum.frameCount)
        guard left.count >= 8, right.count >= 8 else { return nil }

        let usual = min(median(levels[max(0, index - 400)..<index]), median(levels[index..<min(levels.count, index + 400)]))
        let dip = min(max(Double(usual - smooth[index]), 0), 35)

        let before = average(spectrum.bands, left).map { 10 * log10($0 + 1e-6) }
        let after = average(spectrum.bands, right).map { 10 * log10($0 + 1e-6) }
        let change = zip(before, after).map { $0 - $1 }
        let volume = change.reduce(0, +) / Double(change.count)
        let timbre = (change.map { ($0 - volume) * ($0 - volume) }.reduce(0, +) / Double(change.count)).squareRoot()
        let harmony = 1 - correlation(average(spectrum.notes, left), average(spectrum.notes, right))

        var (start, end) = (index, index)
        while start > 0, levels[start - 1] < silence { start -= 1 }
        while end < levels.count, levels[end] < silence { end += 1 }
        let quiet = min(Double(end - start) / rate, 2)

        let score = dip / 10 + min(timbre, 8) / 3 + min(abs(volume), 12) / 6 + harmony + 1.5 * quiet
        return SongCut(time: Double(start + end) / 2 / rate, score: score)
    }

    private static func median(_ values: ArraySlice<Float>) -> Float { values.sorted()[values.count / 2] }

    private static func average(_ values: [Float], _ frames: Range<Int>) -> [Double] {
        var sums = [Double](repeating: 0, count: Spectrum.width)
        for frame in frames {
            for index in 0..<Spectrum.width { sums[index] += Double(values[frame * Spectrum.width + index]) }
        }
        return sums.map { $0 / Double(frames.count) }
    }

    private static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let (meanA, meanB) = (a.reduce(0, +) / Double(a.count), b.reduce(0, +) / Double(b.count))
        var (product, powerA, powerB) = (0.0, 0.0, 0.0)
        for (x, y) in zip(a, b) {
            product += (x - meanA) * (y - meanB)
            powerA += (x - meanA) * (x - meanA)
            powerB += (y - meanB) * (y - meanB)
        }
        return product / ((powerA * powerB).squareRoot() + 1e-9)
    }
}
