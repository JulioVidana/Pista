import Demucs
import Foundation

/// Separates in blocks, so that an hour takes no more memory than a song. Neighbours share a second, where one fades into the other.
struct BlockSeparation {
    let audio: RawAudio
    let separator: Separator

    private static let rate = 44_100
    /// New audio in each block.
    private static let step = 60 * rate
    /// Audio around the block that the model hears and is then dropped, because it is less sure near the edges.
    private static let context = 4 * rate
    private static let fade = rate

    func run(to output: StemWriter, progress: @escaping @Sendable (Double) -> Void) async throws {
        let count = max(1, Int((Double(audio.frames) / Double(Self.step)).rounded()))
        /// The end of the previous block, already fading out: stem by stem, left and right one after the other.
        var tail: [[Float]] = []
        for block in 0..<count {
            let start = block * Self.step
            let end = block == count - 1 ? audio.frames : start + Self.step
            // What is written goes from half a fade before the start to half a fade after the end.
            let first = block == 0 ? 0 : start - Self.fade / 2
            let last = block == count - 1 ? end : end + Self.fade / 2
            let heard = max(0, first - Self.context)..<min(audio.frames, last + Self.context)

            let input = audio.planar(heard)
            let result = try await separator.separate(samples: input, channels: 2) { step in
                progress((Double(block) + step.fractionCompleted) / Double(count))
            }
            let samples = result.samples()
            var next: [[Float]] = []
            var stems: [[Float]] = []
            let length = last - first
            let keeps = block == count - 1 ? length : length - Self.fade
            for stem in result.sources.indices {
                var piece = [Float](repeating: 0, count: length * 2)
                for channel in 0..<2 {
                    let from = (stem * 2 + channel) * heard.count + first - heard.lowerBound
                    for frame in 0..<length { piece[frame * 2 + channel] = samples[from + frame] }
                }
                if !tail.isEmpty {
                    for frame in 0..<Self.fade {
                        let gain = (Float(frame) + 0.5) / Float(Self.fade)
                        for channel in 0..<2 { piece[frame * 2 + channel] = piece[frame * 2 + channel] * gain + tail[stem][frame * 2 + channel] * (1 - gain) }
                    }
                }
                next.append(Array(piece[(keeps * 2)...]))
                stems.append(Array(piece[..<(keeps * 2)]))
            }
            tail = next
            try output.write(stems, original: audio.interleaved(first..<(first + keeps)))
        }
    }
}
