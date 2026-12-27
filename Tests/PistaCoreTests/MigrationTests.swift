import XCTest
@testable import PistaCore

final class MigrationTests: XCTestCase {
    private let files = FileManager.default
    private var root: URL!
    private var defaults: UserDefaults!
    private let suite = "PistaMigrationTests"

    override func setUpWithError() throws {
        root = files.temporaryDirectory.appendingPathComponent("PistaMigration-\(UUID().uuidString)")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        try? files.removeItem(at: root)
    }

    private var folders: Migration.Folders {
        .init(support: root.appendingPathComponent("Support"), caches: root.appendingPathComponent("Caches"), documents: root.appendingPathComponent("Documentos"))
    }

    private func write(_ text: String, _ file: URL) throws {
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func read(_ file: URL) -> String? { try? String(contentsOf: file, encoding: .utf8) }

    func testCopiesEverythingAndLeavesTheOldOne() throws {
        try write("sesión", folders.oldData.appendingPathComponent("avance.json"))
        try write("herramienta", folders.oldData.appendingPathComponent("tools/ffmpeg"))
        try write("onda", folders.oldAnalysis.appendingPathComponent("a.onda"))
        try files.createDirectory(at: folders.oldHome, withIntermediateDirectories: true)
        try Migration(folders: folders, defaults: defaults, oldPreferences: ["finishFormat": "mp3"]).run()

        XCTAssertEqual(read(folders.data.appendingPathComponent("avance.json")), "sesión")
        XCTAssertEqual(read(folders.data.appendingPathComponent("tools/ffmpeg")), "herramienta")
        XCTAssertEqual(read(folders.analysis.appendingPathComponent("a.onda")), "onda")
        XCTAssertEqual(read(folders.oldData.appendingPathComponent("avance.json")), "sesión")
        XCTAssertEqual(defaults.string(forKey: "finishFormat"), "mp3")
        XCTAssertTrue(defaults.bool(forKey: Migration.keepsHomeKey))
    }

    func testRunsOnlyOnce() throws {
        try write("vieja", folders.oldData.appendingPathComponent("avance.json"))
        let migration = Migration(folders: folders, defaults: defaults, oldPreferences: [:])
        try migration.run()
        try write("nueva", folders.data.appendingPathComponent("avance.json"))
        try write("más vieja", folders.oldData.appendingPathComponent("avance.json"))
        try migration.run()
        XCTAssertEqual(read(folders.data.appendingPathComponent("avance.json")), "nueva")
    }

    func testANewUserStartsClean() throws {
        try Migration(folders: folders, defaults: defaults, oldPreferences: nil).run()
        XCTAssertFalse(files.fileExists(atPath: folders.data.path))
        XCTAssertFalse(defaults.bool(forKey: Migration.keepsHomeKey))
    }

    func testAnInterruptedCopyStartsAgain() throws {
        try write("sesión", folders.oldData.appendingPathComponent("avance.json"))
        try write("a medias", folders.support.appendingPathComponent(".Pista-copiando/avance.json"))
        try Migration(folders: folders, defaults: defaults, oldPreferences: [:]).run()
        XCTAssertEqual(read(folders.data.appendingPathComponent("avance.json")), "sesión")
        XCTAssertFalse(files.fileExists(atPath: folders.support.appendingPathComponent(".Pista-copiando").path))
    }

    func testAFailedCopyCanBeTriedAgain() throws {
        try write("sesión", folders.oldData.appendingPathComponent("avance.json"))
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folders.support.path)
        let migration = Migration(folders: folders, defaults: defaults, oldPreferences: [:])
        XCTAssertThrowsError(try migration.run())
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folders.support.path)
        try migration.run()
        XCTAssertEqual(read(folders.data.appendingPathComponent("avance.json")), "sesión")
    }

    func testTheOldHomeKeepsItsName() {
        let documents = URL(fileURLWithPath: "/d")
        XCTAssertEqual(HomeFolder(chosen: "", documents: documents, keepsOldName: true).url.path, "/d/Descarga Audio")
        XCTAssertEqual(HomeFolder(chosen: "", documents: documents).url.path, "/d/Pista")
    }
}
