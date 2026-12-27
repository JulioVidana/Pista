import XCTest
@testable import PistaCore

final class StudioProjectTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("PistaCoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func project(_ file: URL) -> StudioProject {
        let source = UUID()
        var list = ClipList()
        list.addSource(source, duration: 100, name: "Todo")
        list.divide(source, at: [40, 70.123456789])
        list.setFades(list.clips[1].id, fadeIn: 1.5, fadeOut: 2)
        list.update(list.clips[2].id) {
            $0.name = "Canción ñ"
            $0.included = false
            $0.trim = -1.5
        }
        let saved = StudioProject.Source(id: source, url: file, bookmark: try? file.bookmarkData(), duration: 100, clips: list.clips)
        return StudioProject(
            sources: [saved], settings: MasterSettings(body: 0.3, target: -9), currentSource: source,
            selection: list.clips[1].id, playhead: 51.2, viewStart: 30, viewLength: 20, document: "/a/b.pista")
    }

    func testRoundTrip() throws {
        let original = project(folder.appendingPathComponent("a.wav"))
        let store = SessionStore(folder: folder.appendingPathComponent("nueva"))
        XCTAssertEqual(try store.load(), .nothing)
        try store.save(original)
        XCTAssertEqual(try store.load(), .project(original))

        var list = ClipList()
        list.addSource(original.sources[0].id, duration: 100, clips: original.sources[0].clips)
        XCTAssertEqual(list.clips, original.sources[0].clips)
        list.setEnd(list.clips[2].id, to: 500)
        XCTAssertEqual(list.clips[2].end, 100)

        try store.removeCurrent()
        XCTAssertEqual(try store.load(), .nothing)
    }

    /// The previous job that 1.4 kept has to be found too.
    func testUnnamedJobs() throws {
        let store = SessionStore(folder: folder)
        let old = project(folder.appendingPathComponent("a.wav"))
        try old.data().write(to: folder.appendingPathComponent("avance-anterior.json"))
        XCTAssertEqual(store.unnamed().map(\.project), [old])
        for _ in 0..<25 { try store.keepUnnamed(project(folder)) }
        XCTAssertEqual(store.unnamed().count, 21)
        XCTAssertGreaterThanOrEqual(store.unnamed()[0].date, store.unnamed()[5].date)
        store.remove(store.unnamed().first { $0.project == old }!)
        XCTAssertEqual(store.unnamed().count, 20)
    }

    func testDocumentVersions() throws {
        let store = SessionStore(folder: folder.appendingPathComponent("datos"))
        let file = folder.appendingPathComponent("b.pista")
        var work = project(folder.appendingPathComponent("a.wav"))
        work.id = UUID()
        func change(_ target: Double) -> StudioProject {
            work.settings.target = target
            return work
        }
        var last = try store.write(change(-10), toDocument: file, lastWritten: nil).data
        XCTAssertTrue(store.versions(of: work.id!).isEmpty)
        // The first change keeps what was there; the next ones, a second later, do not.
        last = try store.write(change(-11), toDocument: file, lastWritten: last).data
        last = try store.write(change(-12), toDocument: file, lastWritten: last).data
        XCTAssertEqual(store.versions(of: work.id!).map(\.project.settings.target), [-10])
        // Moving around is not a change of the work.
        work.playhead = 3
        last = try store.write(work, toDocument: file, lastWritten: last, alwaysKeeps: true).data
        XCTAssertEqual(store.versions(of: work.id!).count, 1)
        // Somebody else wrote the file: what they left is kept.
        var other = work
        other.settings.target = -20
        try other.data().write(to: file)
        last = try store.write(change(-13), toDocument: file, lastWritten: last).data
        XCTAssertEqual(store.versions(of: work.id!)[0].project.settings.target, -20)
        for target in stride(from: -14.0, to: -20, by: -1) {
            last = try store.write(change(target), toDocument: file, lastWritten: last, alwaysKeeps: true).data
        }
        XCTAssertEqual(store.versions(of: work.id!).map(\.project.settings.target), [-18, -17, -16, -15, -14])
        XCTAssertEqual(try StudioProject(data: Data(contentsOf: file)).settings.target, -19)
        // A file that this app cannot read is left alone.
        try Data("{\"version\": 99}".utf8).write(to: file)
        XCTAssertThrowsError(try store.write(change(-9), toDocument: file, lastWritten: last))
        XCTAssertEqual(try Data(contentsOf: file), Data("{\"version\": 99}".utf8))
    }

    func testMovedAndMissingAudio() throws {
        let file = folder.appendingPathComponent("a.wav")
        try Data([1, 2, 3]).write(to: file)
        let source = project(file).sources[0]
        XCTAssertEqual(source.locate()?.lastPathComponent, "a.wav")

        let moved = folder.appendingPathComponent("otro nombre.wav")
        try FileManager.default.moveItem(at: file, to: moved)
        XCTAssertEqual(source.locate()?.lastPathComponent, "otro nombre.wav")

        try FileManager.default.removeItem(at: moved)
        XCTAssertNil(source.locate())
        XCTAssertEqual(source.clips.count, 3)
    }

    func testUnreadableFilesAreSetAside() throws {
        let store = SessionStore(folder: folder)
        let file = folder.appendingPathComponent("avance.json")
        var broken = project(folder)
        broken.sources[0].clips.swapAt(0, 1)
        let cases: [(Data, StudioProject.ReadError)] = [
            (Data("{\"version\": 1, \"sour".utf8), .damaged),
            (try broken.data(), .damaged),
            (Data("{\"version\": 99, \"otro\": true}".utf8), .newerVersion(99)),
        ]
        for (data, expected) in cases {
            try data.write(to: file)
            guard case .setAside(let aside, let error) = try store.load() else { return XCTFail("Se leyó un archivo ilegible") }
            XCTAssertEqual(error, expected)
            XCTAssertEqual(try Data(contentsOf: aside), data)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
    }

    func testWaveColumns() {
        var envelope = Envelope()
        envelope.peaks = [Float](repeating: 0.5, count: 2000)
        envelope.levels = [Float](repeating: -20, count: 200)
        envelope.peaks[1000] = 1
        // One column per peak shows the exact peak.
        let near = envelope.columns(from: 5, step: 0.005, count: 2)
        XCTAssertEqual(near.map(\.peak), [1, 0.5])
        XCTAssertEqual(near[0].body, 0.1, accuracy: 0.001)
        // A wide column shows what is usual, and stays inside the file.
        let far = envelope.columns(from: 0, step: 5, count: 3)
        XCTAssertEqual(far[1].peak, 0.65, accuracy: 0.01)
        XCTAssertEqual(far[1].body, 0.1, accuracy: 0.001)
        XCTAssertEqual(far[2], WaveColumn(peak: 0, body: 0))
    }
}
