import XCTest
@testable import PistaCore

final class HomeAndCacheTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")
    private let files = FileManager.default

    override func setUpWithError() throws {
        folder = files.temporaryDirectory.appendingPathComponent("PistaCoreTests-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try files.removeItem(at: folder) }

    func testDefaultHomeIsMadeWhenNeeded() throws {
        let home = HomeFolder(chosen: "", documents: folder)
        XCTAssertFalse(files.fileExists(atPath: home.url.path))
        XCTAssertEqual(try home.prepare(.projects).path, folder.path + "/Pista/Proyectos")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: home.url.path), ["Proyectos"])
    }

    func testChosenHome() throws {
        let disk = folder.appendingPathComponent("Disco")
        try files.createDirectory(at: disk, withIntermediateDirectories: true)
        let url = try HomeFolder.adopt(disk)
        XCTAssertEqual(url.lastPathComponent, "Pista")
        XCTAssertEqual(try HomeFolder.adopt(url), url)
        let home = HomeFolder(chosen: url.path, documents: folder)
        _ = try home.prepare(.exports)

        // A chosen folder that is gone, as when a disk is unplugged, is not made again.
        try files.moveItem(at: disk, to: folder.appendingPathComponent("Fuera"))
        XCTAssertThrowsError(try home.prepare(.exports)) { XCTAssertEqual($0 as? HomeFolder.Problem, .missing(url.path)) }
        XCTAssertFalse(files.fileExists(atPath: disk.path))

        try files.moveItem(at: folder.appendingPathComponent("Fuera"), to: disk)
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: url.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
        XCTAssertThrowsError(try home.prepare(.projects)) { XCTAssertEqual($0 as? HomeFolder.Problem, .notWritable(url.path)) }
    }

    func testPermissionProblem() {
        let denied = NSError(domain: NSCocoaErrorDomain, code: 513, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))])
        XCTAssertEqual(HomeFolder.problem(denied, folder) as? HomeFolder.Problem, .notAllowed(folder.path))
    }

    private func analysis(seconds: Int) -> Analysis {
        var builder = EnvelopeBuilder()
        let samples = (0..<(seconds * Envelope.sampleRate + 123)).map { Int16(12000 * sin(Double($0) * 0.3) * (1 + sin(Double($0) / 9000)) / 2) }
        let data = samples.withUnsafeBytes { Data($0) }
        // Pieces of odd sizes, as a pipe delivers them.
        var position = 0
        for size in sequence(first: 1, next: { $0 * 7 % 5003 + 1 }) {
            if position >= data.count { break }
            builder.append(data[position..<min(position + size, data.count)])
            position += size
        }
        return Analysis(envelope: builder.finish(), chapters: [TracklistEntry(time: nil, name: "ñ"), TracklistEntry(time: 1.5, name: "")],
                        cuts: [SongCut(time: 1, score: 2)])
    }

    func testPiecesDoNotMatter() {
        let samples = (0..<20_123).map { Int16(truncatingIfNeeded: $0 * 7919) }
        let data = samples.withUnsafeBytes { Data($0) }
        var whole = EnvelopeBuilder(), pieces = EnvelopeBuilder()
        whole.append(data)
        for start in stride(from: 0, to: data.count, by: 777) { pieces.append(data[start..<min(start + 777, data.count)]) }
        let result = pieces.finish()
        XCTAssertEqual(result, whole.finish())
        XCTAssertEqual(result.peaks.count, 504)
        XCTAssertEqual(result.levels.count, 51)
        XCTAssertEqual(result.peaks[1], samples[40..<80].map { abs(Float($0)) / 32768 }.max())
    }

    func testCache() throws {
        let analysis = analysis(seconds: 5)
        let data = try XCTUnwrap(AnalysisCache.encode(analysis))
        XCTAssertEqual(AnalysisCache.decode(data), analysis)
        XCTAssertNil(AnalysisCache.decode(data.dropLast()))
        XCTAssertNil(AnalysisCache.decode(data + [0]))
        XCTAssertNil(AnalysisCache.decode(Data("otra cosa".utf8)))

        let audio = folder.appendingPathComponent("a.wav")
        try Data([1]).write(to: audio)
        let cache = AnalysisCache(folder: folder.appendingPathComponent("cache"), limit: data.count * 2)
        let key = try XCTUnwrap(cache.key(for: audio))
        XCTAssertNil(cache.load(key))
        cache.save(analysis, key)
        XCTAssertEqual(cache.load(key), analysis)

        try Data([1, 2]).write(to: audio)
        XCTAssertNotEqual(cache.key(for: audio), key)
        // Only what fits stays, and the oldest goes first.
        for (index, name) in ["b", "c"].enumerated() {
            cache.save(analysis, name)
            try files.setAttributes([.modificationDate: Date().addingTimeInterval(Double(index + 1) * 10)],
                                    ofItemAtPath: cache.folder.appendingPathComponent(name + ".onda").path)
        }
        cache.save(analysis, "b")
        XCTAssertNil(cache.load(key))
        XCTAssertNotNil(cache.load("b"))
    }
}
