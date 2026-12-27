import XCTest
@testable import PistaCore

final class SeparationTests: XCTestCase {
    private let four = SeparationMode.four.lanes

    // MARK: - Mixer

    func testMixStartsWithEverythingAsItIs() {
        let gains = Mix().gains(four)
        XCTAssertEqual(Set(gains.keys), [.vocals, .drums, .bass, .other])
        XCTAssertTrue(gains.values.allSatisfy { $0 == 1 })
    }

    func testSoloLeavesOnlyThatAndMuteWins() {
        var mix = Mix()
        mix[.drums].isSolo = true
        XCTAssertEqual(mix.gains(four), [.drums: 1])
        mix[.bass].isSolo = true
        XCTAssertEqual(Set(mix.gains(four).keys), [.drums, .bass])
        mix[.drums].isMuted = true
        XCTAssertEqual(mix.gains(four), [.bass: 1])
    }

    func testVolumeIsInDecibelsAndTheLowestIsSilence() {
        var mix = Mix()
        mix[.vocals].volume = -6
        XCTAssertEqual(mix.gains(four)[.vocals]!, 0.501, accuracy: 0.001)
        mix[.vocals].volume = Mix.volumes.lowerBound
        XCTAssertNil(mix.gains(four)[.vocals])
    }

    func testInstrumentalIsEverythingButTheVoice() {
        var mix = Mix()
        mix.apply(.noVoice, SeparationMode.voice.lanes)
        XCTAssertEqual(mix.gains(SeparationMode.voice.lanes), [.drums: 1, .bass: 1, .other: 1])
    }

    func testQuickMixes() {
        var mix = Mix()
        mix[.bass].volume = -3
        mix.apply(.noDrums, four)
        XCTAssertEqual(Set(mix.gains(four).keys), [.vocals, .bass, .other])
        XCTAssertTrue(mix.matches(.noDrums, four))
        mix.apply(.drums, four)
        XCTAssertEqual(mix.gains(four), [.drums: 1])
        mix.apply(.all, four)
        XCTAssertTrue(mix.matches(.all, four))
        XCTAssertEqual(mix[.bass].volume, -3)
        XCTAssertFalse(Mix.Quick.noDrums.isPossible(SeparationMode.voice.lanes))
        XCTAssertTrue(Mix.Quick.voice.isPossible(SeparationMode.voice.lanes))
    }

    func testVoiceAndFourShareTheModel() {
        XCTAssertEqual(SeparationMode.voice.model, SeparationMode.four.model)
        for mode in SeparationMode.allCases { XCTAssertEqual(Set(mode.lanes.flatMap(\.stems)), Set(mode.model.stems)) }
    }

    // MARK: - Files

    func testStoreFindsOnlyWhatIsFinished() throws {
        let store = try makeStore()
        XCTAssertNil(store.files("a", .four))
        let work = try store.begin()
        for name in SeparationModel.four.stems.map(\.rawValue) + [StemStore.original] { try Data(count: 10).write(to: work.appendingPathComponent("\(name).caf")) }
        XCTAssertNil(store.files("a", .four))
        try store.finish(work, "a")
        XCTAssertEqual(store.files("a", .four)?.count, 5)
        XCTAssertNil(store.files("a", .six))
        _ = try store.begin()
        store.removeUnfinished()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.folder.path), ["a"])
    }

    func testStoreRemovesTheOldestButNotWhatIsKept() throws {
        let store = try makeStore()
        let keys = ["a", "b", "c"].map { String(repeating: $0, count: 64) }
        for (index, key) in keys.enumerated() {
            let work = try store.begin()
            try Data(count: 100).write(to: work.appendingPathComponent("x.caf"))
            try store.finish(work, key)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(index) * 1000)], ofItemAtPath: store.folder.appendingPathComponent(key).path)
        }
        XCTAssertEqual(store.size(), 300)
        store.prune(limit: 200, keeping: [keys[0]])
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: store.folder.path)), [keys[0], keys[2]])
        store.prune(limit: 1, keeping: [keys[0]])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.folder.path), [keys[0]])
        store.removeAll()
        XCTAssertEqual(store.size(), 0)
    }

    func testKeyFollowsTheContentAndNotThePlace() throws {
        let store = try makeStore()
        let (one, two) = (store.folder.appendingPathComponent("1"), store.folder.appendingPathComponent("2"))
        try Data(repeating: 7, count: 200_000).write(to: one)
        try FileManager.default.copyItem(at: one, to: two)
        let key = store.key(for: one, range: 0..<10, model: .four)
        XCTAssertNotNil(key)
        XCTAssertEqual(key, store.key(for: two, range: 0..<10, model: .four))
        XCTAssertNotEqual(key, store.key(for: one, range: 0..<10.5, model: .four))
        XCTAssertNotEqual(key, store.key(for: one, range: 0..<10, model: .six))
        try Data(repeating: 8, count: 200_000).write(to: two)
        XCTAssertNotEqual(key, store.key(for: two, range: 0..<10, model: .four))
        XCTAssertNil(store.key(for: store.folder.appendingPathComponent("no existe"), range: 0..<10, model: .four))
    }

    // MARK: - Separator and ffmpeg

    func testSeparatorEvents() {
        XCTAssertEqual(SeparatorEvent.parse(#"{"progress":0.25}"#), .progress(0.25))
        XCTAssertEqual(SeparatorEvent.parse(#"{"progress":1}"#), .progress(1))
        XCTAssertEqual(SeparatorEvent.parse(#"{"stems":["drums"],"peakMemory":3}"#), .finished)
        XCTAssertEqual(SeparatorEvent.parse(#"{"error":"No"}"#), .failed("No"))
        XCTAssertNil(SeparatorEvent.parse("otra cosa"))
    }

    func testMixArgumentsUndoTheHeadroom() {
        let arguments = StemMix.arguments([(URL(fileURLWithPath: "/a.caf"), 1), (URL(fileURLWithPath: "/b.caf"), 0.5)], to: URL(fileURLWithPath: "/c.wav"))
        let filter = arguments[arguments.firstIndex(of: "-filter_complex")! + 1]
        XCTAssertEqual(filter, "[0:a]volume=2.000000:precision=float[a0];[1:a]volume=1.000000:precision=float[a1];[a0][a1]amix=inputs=2:normalize=0:duration=longest[out]")
    }

    func testSafeGainOnlyGoesDown() {
        XCTAssertEqual(StemMix.safeGain(peaks: [-12, -3, nil]), 0)
        XCTAssertEqual(StemMix.safeGain(peaks: [-12, 1.2]), -1.5, accuracy: 1e-9)
        XCTAssertEqual(StemMix.safeGain(peaks: []), 0)
    }

    // MARK: - Project

    func testProjectKeepsTheSeparations() throws {
        var song = Separation(name: "Una", audio: AudioReference(url: URL(fileURLWithPath: "/a.m4a"), bookmark: nil), range: 3..<20, mode: .six)
        song.mix[.piano].isMuted = true
        let project = StudioProject(sources: [], settings: MasterSettings(), separations: [song])
        XCTAssertEqual(try StudioProject(data: try project.data()).separations, [song])
        song.end = 1
        XCTAssertThrowsError(try StudioProject(data: try StudioProject(sources: [], settings: MasterSettings(), separations: [song]).data()))
    }

    private func makeStore() throws -> StemStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PistaTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return StemStore(folder: folder)
    }
}
