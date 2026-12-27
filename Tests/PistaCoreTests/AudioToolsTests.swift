import XCTest
@testable import PistaCore

final class AudioToolsTests: XCTestCase {
    /// Seconds of tone (true) or silence (false).
    private func envelope(_ parts: [(Bool, Int)]) -> Envelope {
        var builder = EnvelopeBuilder()
        for (loud, seconds) in parts {
            let sample: [UInt8] = loud ? [0x00, 0x40] : [0, 0]
            builder.append(Data((0..<seconds * Envelope.sampleRate).flatMap { _ in sample }))
        }
        return builder.finish()
    }

    func testEnvelopeReadsLevelAcrossOddPieces() {
        var builder = EnvelopeBuilder()
        let bytes = Data((0..<Envelope.sampleRate).flatMap { _ in [UInt8(0x00), 0x40] })
        builder.append(bytes.prefix(333))
        builder.append(bytes.dropFirst(333))
        let result = builder.finish()
        XCTAssertEqual(result.duration, 1)
        XCTAssertEqual(result.peaks.count, 200)
        XCTAssertEqual(result.peaks[5], 0.5)
        XCTAssertEqual(result.levels[5], -6.02, accuracy: 0.01)
    }

    /// A pulsing chord: enough to tell one song from another.
    private func song(_ root: Double, seconds: Int, gain: Double) -> [Double] {
        (0..<seconds * Envelope.sampleRate).map { index -> Double in
            let turn = 2 * Double.pi * Double(index) / Double(Envelope.sampleRate)
            let chord = sin(turn * root) + sin(turn * root * 1.26) + sin(turn * root * 1.5)
            let pulse = 0.6 + 0.4 * cos(turn)
            return chord / 3 * pulse * gain
        }
    }

    private func envelope(of samples: [Double]) -> Envelope {
        var builder = EnvelopeBuilder()
        builder.append(Data(samples.flatMap { sample -> [UInt8] in
            let value = UInt16(bitPattern: Int16(sample * 32000))
            return [UInt8(value & 0xFF), UInt8(value >> 8)]
        }))
        return builder.finish()
    }

    func testFindsSongsWithShortPauses() {
        let pause = [Double](repeating: 0.0005, count: Envelope.sampleRate * 2 / 5)
        let silence = [Double](repeating: 0, count: 20 * Envelope.sampleRate)
        let audio = envelope(of: song(220, seconds: 60, gain: 0.5) + pause + song(330, seconds: 70, gain: 0.3) + pause
            + song(247, seconds: 50, gain: 0.6) + silence)
        XCTAssertEqual(audio.audibleRange?.upperBound ?? 0, 180.8, accuracy: 0.1)

        let candidates = SongDetector.candidates(in: audio)
        let cuts = SongDetector.cuts(candidates, envelope: audio, minTrack: 40)
        XCTAssertEqual(cuts.count, 2)
        XCTAssertEqual(cuts.first ?? 0, 60.2, accuracy: 0.3)
        XCTAssertEqual(cuts.last ?? 0, 130.6, accuracy: 0.3)
        XCTAssertEqual(SongDetector.cuts(candidates, envelope: audio, songs: 2, minTrack: 40).count, 1)
        XCTAssertTrue(SongDetector.candidates(in: Envelope()).isEmpty)
    }

    func testTrimming() {
        let audio = envelope([(false, 2), (true, 5), (false, 3)])
        let trimmed = audio.trimmed(0..<10)
        XCTAssertEqual(trimmed.lowerBound, 1.995, accuracy: 0.001)
        XCTAssertEqual(trimmed.upperBound, 7.25, accuracy: 0.001)
        XCTAssertEqual(audio.trimmed(8..<10), 8..<10)
    }

    func testEditingClips() {
        let source = UUID()
        var list = ClipList()
        list.addSource(source, duration: 100, name: "Todo")
        list.divide(source, at: [70, 40])
        XCTAssertEqual(list.clips.map(\.range), [0..<40, 40..<70, 70..<100])
        let middle = list.clips[1].id

        list.setStart(middle, to: 45, rolling: true)
        XCTAssertEqual(list.clips.map(\.range), [0..<45, 45..<70, 70..<100])
        list.setStart(middle, to: 50)
        XCTAssertEqual(list.clips.map(\.range), [0..<45, 50..<70, 70..<100])
        list.setStart(middle, to: 10)
        XCTAssertEqual(list.clips[1].start, 45)
        list.setEnd(middle, to: 500, rolling: true)
        XCTAssertEqual(list.clips[1].end, 99.95, accuracy: 0.001)

        list.setFades(middle, fadeIn: 40, fadeOut: 40)
        XCTAssertEqual(list.clips[1].fadeIn + list.clips[1].fadeOut, list.clips[1].length, accuracy: 0.001)
        list.setEnd(middle, to: 55)
        XCTAssertEqual(list.clips[1].fadeIn, 10, accuracy: 0.001)
        XCTAssertEqual(list.clips[1].fadeOut, 0, accuracy: 0.001)

        XCTAssertNotNil(list.split(source, at: 50))
        XCTAssertNil(list.split(source, at: 50))
        XCTAssertEqual(list.clips.count, 4)
        XCTAssertEqual(list.joinPrevious(middle), list.clips[0].id)
        XCTAssertEqual(list.clips[0].range, 0..<50)
        XCTAssertNil(list.joinPrevious(list.clips[0].id))
    }

    func testMakingWhole() {
        let (a, b) = (UUID(), UUID())
        var list = ClipList()
        list.addSource(a, duration: 100, name: "A")
        list.addSource(b, duration: 20, name: "B")
        XCTAssertTrue(list.isWhole(a))
        list.divide(a, at: [40, 70])
        list.divide(b, at: [5])
        XCTAssertFalse(list.isWhole(a))
        list.remove(list.clips[0].id)
        list.setStart(list.clips[0].id, to: 45)
        list.setEnd(list.clips[1].id, to: 90)
        list.setFades(list.clips[1].id, fadeOut: 3)
        list.makeWhole(a, name: "A")
        XCTAssertTrue(list.isWhole(a))
        XCTAssertEqual(list.clips.map(\.range), [0..<100, 0..<5, 5..<20])
        XCTAssertEqual(list.clips[0].name, "A")
        XCTAssertEqual(list.clips[0].fadeOut, 0)

        // One piece that does not cover everything is not whole, and neither is a file without pieces.
        list.setStart(list.clips[0].id, to: 1)
        XCTAssertFalse(list.isWhole(a))
        list.remove(list.clips[0].id)
        XCTAssertFalse(list.isWhole(a))
        list.makeWhole(a, name: "A")
        XCTAssertEqual(list.clips(of: a).map(\.range), [0..<100])
    }

    func testWhereItCanBeCut() {
        let source = UUID()
        var list = ClipList()
        list.addSource(source, duration: 100, name: "")
        list.divide(source, at: [40])
        list.setStart(list.clips[1].id, to: 50)
        XCTAssertTrue(list.canSplit(source, at: 20))
        for time in [0, 0.04, 39.97, 40, 45, 50, 50.04, 99.97, 100, 120, -1] {
            XCTAssertFalse(list.canSplit(source, at: time), "\(time)")
            XCTAssertNil(list.split(source, at: time))
        }
        XCTAssertNotNil(list.split(source, at: 50.06))
    }

    func testCutPoint() {
        // Loud, with two hundredths of silence from 5.00 to 5.02.
        let audio = envelope(of: [Double](repeating: 0.5, count: 5 * Envelope.sampleRate)
            + [Double](repeating: 0, count: Envelope.sampleRate / 50) + [Double](repeating: 0.5, count: 5 * Envelope.sampleRate))
        XCTAssertEqual(audio.cutPoint(near: 4.983, within: 0.04), 5.01, accuracy: 0.0001)
        XCTAssertEqual(audio.cutPoint(near: 4.983, within: 0), 4.98, accuracy: 0.0001)
        XCTAssertEqual(audio.cutPoint(near: 4.90, within: 0.04), 4.90, accuracy: 0.0001)
        // Without a clear quiet point it stays where it was asked, and always in whole hundredths.
        XCTAssertEqual(audio.cutPoint(near: 2.3456, within: 0.04), 2.35, accuracy: 0.0001)
        XCTAssertEqual(envelope([(false, 10)]).cutPoint(near: 3.337, within: 0.04), 3.34, accuracy: 0.0001)
        for time in [0, 0.001, 9.999, 10.02, 12] { _ = audio.cutPoint(near: time, within: 0.04) }
        XCTAssertEqual(Envelope().cutPoint(near: 1, within: 0.04), 1)
    }

    func testSourcesStaySeparate() {
        let (a, b) = (UUID(), UUID())
        var list = ClipList()
        list.addSource(a, duration: 10, name: "A")
        list.addSource(b, duration: 20, name: "B")
        list.divide(a, at: [5])
        XCTAssertEqual(list.clips.map(\.source), [a, a, b])
        XCTAssertNil(list.previous(of: list.clips[2].id))
        XCTAssertNil(list.next(of: list.clips[1].id))
        list.rename(b, ["Nueva", "Sobra"])
        XCTAssertEqual(list.clips.map(\.name), ["", "", "Nueva"])
    }

    func testTracklistWithTimes() {
        let entries = TracklistParser.parse("""
        Lista de canciones:
        1. 0:15 Uno (en vivo)
        [03:45] 99 Problemas
        03 - Artista - Tres - 1:02:03
        """)
        XCTAssertEqual(entries, [
            TracklistEntry(time: 15, name: "Uno (en vivo)"),
            TracklistEntry(time: 225, name: "99 Problemas"),
            TracklistEntry(time: 3723, name: "Artista - Tres"),
        ])
        let source = UUID()
        var list = ClipList()
        list.addSource(source, duration: 4000, name: "Mezcla")
        list.divide(source, by: entries)
        XCTAssertEqual(list.clips.map(\.range), [15..<225, 225..<3723, 3723..<4000])
        XCTAssertEqual(list.clips[0].name, "Uno (en vivo)")
    }

    func testTracklistWithoutTimes() {
        XCTAssertEqual(TracklistParser.parse("1) Uno\n\n2) Dos").map(\.name), ["Uno", "Dos"])
    }

    func testLoudnessSummary() {
        let log = "I: -9.0 LUFS\nSummary:\n\n  Integrated loudness:\n    I:         -23.6 LUFS\n  True peak:\n    Peak:      -12.2 dBFS\n"
        XCTAssertEqual(Loudness.parse(log), Loudness(integrated: -23.6, peak: -12.2))
        let silent = "Summary:\n    I:         -70.0 LUFS\n    Peak:       -inf dBFS"
        XCTAssertEqual(Loudness.parse(silent), Loudness(integrated: nil, peak: nil))
        XCTAssertNil(Loudness.parse("nada"))
    }

    func testGainStopsBeforeCrushingPeaks() {
        let normal = Loudness(integrated: -20, peak: -8)
        XCTAssertEqual(Mastering.gain(for: normal, target: -14), 6)
        XCTAssertFalse(Mastering.needsLimiter(6, measured: normal))
        let peaky = Loudness(integrated: -19, peak: -4)
        XCTAssertEqual(Mastering.gain(for: peaky, target: -9), 8.8, accuracy: 0.001)
        XCTAssertTrue(Mastering.needsLimiter(8.8, measured: peaky))
        let blip = Loudness(integrated: nil, peak: -21.2)
        XCTAssertEqual(Mastering.gain(for: blip, target: -14), 20, accuracy: 0.001)
    }

    func testToneFilterOnlyWhenNeeded() {
        let source = Loudness(integrated: -20, peak: -8)
        XCTAssertNil(Mastering.toneFilter(MasterSettings(), source: source))
        let filter = Mastering.toneFilter(MasterPreset.body.apply(to: MasterSettings()), source: source)
        XCTAssertEqual(filter?.contains("volume=2.000dB"), true)
        XCTAssertEqual(filter?.contains("ratio=2.000"), true)
        XCTAssertEqual(MasterPreset.pads.apply(to: MasterSettings(target: -9)).target, -9)
    }

    func testFileNames() {
        XCTAssertEqual(FileNaming.fileName(" AC/DC: Uno ", fallback: "x"), "AC-DC- Uno")
        XCTAssertEqual(FileNaming.fileName("..", fallback: "Pista 1"), "Pista 1")
    }
}
