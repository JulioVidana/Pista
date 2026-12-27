import Accelerate
import Foundation

/// Rough picture of the timbre and harmony, four times a second. It tells one song from the next when there is no silence between them.
public struct Spectrum: Sendable, Equatable {
    public static let framesPerSecond = 4.0
    /// Values per frame, in both arrays.
    static let width = 12
    static let frameLength = 4096
    static let hop = Int(Double(Envelope.sampleRate) / framesPerSecond)
    /// Time of the middle of the first frame.
    static let offset = Double(frameLength) / 2 / Double(Envelope.sampleRate)

    /// Power in 12 bands, from low to high.
    var bands: [Float] = []
    /// Strength of each of the 12 notes.
    var notes: [Float] = []

    var frameCount: Int { bands.count / Self.width }
}

struct SpectrumBuilder {
    private(set) var spectrum = Spectrum()
    private var samples: [Float] = []
    private let setup = FFT()

    init() { samples.reserveCapacity(Spectrum.frameLength) }

    mutating func append(_ new: [Float]) {
        samples += new
        var start = 0
        while start + Spectrum.frameLength <= samples.count {
            addFrame(samples[start..<(start + Spectrum.frameLength)])
            start += Spectrum.hop
        }
        samples.removeFirst(start)
    }

    private mutating func addFrame(_ frame: ArraySlice<Float>) {
        let power = setup.power(frame)
        var bands = [Float](repeating: 0, count: Spectrum.width)
        var notes = [Float](repeating: 0, count: Spectrum.width)
        for bin in power.indices {
            if let band = setup.bandOfBin[bin] { bands[band] += power[bin] }
            if let note = setup.noteOfBin[bin] { notes[note] += power[bin].squareRoot() }
        }
        spectrum.bands += bands
        spectrum.notes += notes
    }

    /// Fourier transform of one frame, with the band and the note of each bin worked out once.
    private final class FFT {
        let bandOfBin: [Int?]
        let noteOfBin: [Int?]
        private let window: [Float]
        private let setup: FFTSetup
        private let order = vDSP_Length(12)
        private let half = Spectrum.frameLength / 2

        init() {
            setup = vDSP_create_fftsetup(order, FFTRadix(kFFTRadix2))!
            window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: Spectrum.frameLength, isHalfWindow: false)
            let (low, high) = (60.0, 3800.0)
            let frequencies = (0..<Spectrum.frameLength / 2).map { Double($0 * Envelope.sampleRate) / Double(Spectrum.frameLength) }
            bandOfBin = frequencies.map { frequency in
                guard frequency >= low, frequency < high else { return nil }
                return min(Int(log(frequency / low) / log(high / low) * Double(Spectrum.width)), Spectrum.width - 1)
            }
            noteOfBin = frequencies.map { frequency in
                guard frequency >= 100, frequency < 2000 else { return nil }
                let semitone = Int((12 * log2(frequency / 440)).rounded())
                return ((semitone % 12) + 12) % 12
            }
        }

        deinit { vDSP_destroy_fftsetup(setup) }

        func power(_ samples: ArraySlice<Float>) -> [Float] {
            let input = vDSP.multiply(samples, window)
            var real = [Float](repeating: 0, count: half)
            var imaginary = [Float](repeating: 0, count: half)
            var result = [Float](repeating: 0, count: half)
            real.withUnsafeMutableBufferPointer { real in
                imaginary.withUnsafeMutableBufferPointer { imaginary in
                    var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                    input.withUnsafeBytes { bytes in
                        vDSP_ctoz(bytes.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(half))
                    }
                    vDSP_fft_zrip(setup, &split, 1, order, FFTDirection(kFFTDirection_Forward))
                    vDSP_zvmags(&split, 1, &result, 1, vDSP_Length(half))
                }
            }
            // This transform returns twice the usual amplitude.
            return vDSP.multiply(0.25, result)
        }
    }
}
