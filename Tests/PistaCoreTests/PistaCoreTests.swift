import XCTest
@testable import PistaCore

final class PistaCoreTests: XCTestCase {
    func testFindsLinksAndIgnoresTheRest() {
        let text = "mira https://a.com/v?x=1&y=2 y https://b.com/w\nhttps://a.com/v?x=1&y=2 mailto:x@y.com file:///etc/hosts"
        XCTAssertEqual(LinkExtractor.links(in: text).map(\.absoluteString), ["https://a.com/v?x=1&y=2", "https://b.com/w"])
        XCTAssertTrue(LinkExtractor.links(in: "hola").isEmpty)
    }

    func testParsesOutput() {
        XCTAssertEqual(OutputEvent.parse(#"[[ABOUT]]{"title": "Canci\u00f3n [[x]]", "duration_string": "3:05", "thumbnail": "https://a.com/x|y.jpg"}"#),
                       .about(title: "Canción [[x]]", picture: "https://a.com/x|y.jpg", duration: "3:05"))
        XCTAssertEqual(OutputEvent.parse("[[ABOUT]]{}"), .about(title: nil, picture: nil, duration: nil))
        XCTAssertEqual(OutputEvent.parse(#"[[FILE]]"/tmp/\u00f1.m4a""#), .file(path: "/tmp/ñ.m4a"))
        XCTAssertEqual(OutputEvent.parse("[[POST]]ExtractAudio|started"), .converting)
        XCTAssertNil(OutputEvent.parse("[[POST]]ThumbnailsConvertor|started"))
        XCTAssertEqual(OutputEvent.parse("[[PROG]]1024|591513|NA|NA"), .progress(downloaded: 1024, total: 591513, speed: nil, eta: nil))
        XCTAssertEqual(OutputEvent.parse("ERROR: algo"), .error("algo"))
        XCTAssertNil(OutputEvent.parse("WARNING: algo"))
    }

    func testLineBufferKeepsSplitCharacters() {
        var buffer = LineBuffer()
        let bytes = Data("ñu\nfin".utf8)
        XCTAssertEqual(buffer.append(bytes.prefix(1)), [])
        XCTAssertEqual(buffer.append(bytes.dropFirst(1)), ["ñu"])
        XCTAssertEqual(buffer.flush(), "fin")
        XCTAssertNil(buffer.flush())
    }

    func testArguments() {
        let request = DownloadRequest(url: URL(string: "https://a.com/v")!, format: .wav, wholePlaylist: false, cookies: .none)
        let dir = URL(fileURLWithPath: "/tmp/w")
        let args = request.arguments(workDirectory: dir, ffmpegDirectory: dir, deno: dir)
        XCTAssertEqual(args.suffix(2), ["--", "https://a.com/v"])
        XCTAssertTrue(args.contains("--no-playlist"))
        XCTAssertFalse(args.contains("--embed-thumbnail"))
        XCTAssertFalse(args.contains("--cookies-from-browser"))
    }

    func testFreeDestination() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(FileNaming.freeDestination(for: "a.b.m4a", in: folder).lastPathComponent, "a.b.m4a")
        try Data().write(to: folder.appendingPathComponent("a.b.m4a"))
        XCTAssertEqual(FileNaming.freeDestination(for: "a.b.m4a", in: folder).lastPathComponent, "a.b 2.m4a")
    }

    func testChecksums() {
        let hash = String(repeating: "a", count: 64)
        XCTAssertEqual(Checksums.sha256(of: "x.zip", in: "\(hash)  other\n\(hash)  x.zip\n"), hash)
        XCTAssertNil(Checksums.sha256(of: "x", in: "\(hash)  x.zip"))
    }

    /// The title comes from the site, so it cannot be trusted.
    func testTitleCannotPassForAnotherMessage() {
        XCTAssertEqual(OutputEvent.parse(#"[[ABOUT]]{"title": "Una\n[[FILE]]\"/etc/hosts\""}"#), .about(title: "Una [[FILE]]\"/etc/hosts\"", picture: nil, duration: nil))
        XCTAssertNil(OutputEvent.parse("[[FILE]]/etc/hosts"))
    }

    func testOnlyFilesOfTheDownloadAreTaken() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PistaTests-\(UUID().uuidString)")
        let work = folder.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (inside, outside, link) = (work.appendingPathComponent("a.m4a"), folder.appendingPathComponent("b.m4a"), work.appendingPathComponent("c.m4a"))
        try Data([1]).write(to: inside)
        try Data([1]).write(to: outside)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertTrue(inside.isRegularFile(in: work))
        XCTAssertFalse(outside.isRegularFile(in: work))
        XCTAssertFalse(work.appendingPathComponent("../b.m4a").isRegularFile(in: work))
        XCTAssertFalse(link.isRegularFile(in: work))
        XCTAssertFalse(work.isRegularFile(in: folder))
    }
}
