import Foundation

/// The automatic copy of the work in progress, the unnamed jobs that came before it, and earlier versions of project documents.
public struct SessionStore: Sendable {
    public enum Loaded: Equatable {
        case nothing
        case project(StudioProject)
        /// It could not be read, so it was put away under another name.
        case setAside(URL, StudioProject.ReadError)
    }

    /// A copy kept on disk, newest first in lists.
    public struct Entry: Identifiable, Equatable, Sendable {
        public let file: URL
        public let date: Date
        public let project: StudioProject
        public var id: URL { file }
    }

    public static let keptVersions = 5
    static let keptUnnamed = 20
    /// Autosave writes every second, so a version is kept only this often. Otherwise all of them would be alike.
    public static let versionInterval = 600.0

    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    private var current: URL { folder.appendingPathComponent("avance.json") }
    /// Where 1.4 kept the only previous job.
    private var oldPrevious: URL { folder.appendingPathComponent("avance-anterior.json") }
    private var unnamedFolder: URL { folder.appendingPathComponent("anteriores", isDirectory: true) }
    private func versionsFolder(_ id: UUID) -> URL {
        folder.appendingPathComponent("versiones", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    // MARK: - Session

    /// Throws when the file is there but cannot be opened or put away; it must not be overwritten then.
    public func load() throws -> Loaded {
        guard FileManager.default.fileExists(atPath: current.path) else { return .nothing }
        let data = try Data(contentsOf: current)
        do {
            return .project(try StudioProject(data: data))
        } catch let error as StudioProject.ReadError {
            let aside = folder.appendingPathComponent("avance-sin-abrir-\(UUID().uuidString.prefix(8)).json")
            try FileManager.default.moveItem(at: current, to: aside)
            return .setAside(aside, error)
        }
    }

    public func save(_ project: StudioProject) throws { try write(project.data(), to: current) }

    public func removeCurrent() throws {
        if FileManager.default.fileExists(atPath: current.path) { try FileManager.default.removeItem(at: current) }
    }

    // MARK: - Unnamed jobs

    /// Keeps a job that is about to leave the screen and has no document of its own.
    public func keepUnnamed(_ project: StudioProject) throws {
        try write(project.data(), to: unnamedFolder.appendingPathComponent(Self.fileName()))
        prune(unnamedFolder, keeping: Self.keptUnnamed)
    }

    public func unnamed() -> [Entry] {
        (entries(in: unnamedFolder) + [entry(oldPrevious)].compactMap { $0 }).sorted { $0.date > $1.date }
    }

    public func remove(_ entry: Entry) { try? FileManager.default.removeItem(at: entry.file) }

    // MARK: - Documents

    /// Writes a project document. What was in it is kept as a version when it is due, or when `alwaysKeeps`,
    /// or when somebody else changed the file since `lastWritten`.
    public func write(_ project: StudioProject, toDocument file: URL, lastWritten: Data?, alwaysKeeps: Bool = false) throws -> (data: Data, keptVersion: Bool) {
        let data = try project.data()
        var keeps = false
        // A document that cannot be read, or that a newer app wrote, is never overwritten.
        if let id = project.id, let before = try? Data(contentsOf: file), before != data,
           !(try StudioProject(data: before)).hasSameWork(as: project) {
            let isDue = versions(of: id).first.map { Date().timeIntervalSince($0.date) >= Self.versionInterval } ?? true
            keeps = alwaysKeeps || isDue || before != lastWritten
            if keeps { try keepVersion(before, of: id) }
        }
        try data.write(to: file, options: .atomic)
        return (data, keeps)
    }

    public func keepVersion(_ project: StudioProject) throws {
        if let id = project.id { try keepVersion(project.data(), of: id) }
    }

    private func keepVersion(_ data: Data, of id: UUID) throws {
        try write(data, to: versionsFolder(id).appendingPathComponent(Self.fileName()))
        prune(versionsFolder(id), keeping: Self.keptVersions)
    }

    public func versions(of id: UUID) -> [Entry] { entries(in: versionsFolder(id)) }

    // MARK: - Files

    private func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    /// Names sort by date, to the millisecond.
    private static func fileName() -> String {
        "\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(4)).json"
    }

    private func files(in folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.sorted(by: >).map { folder.appendingPathComponent($0) }
    }

    private func entries(in folder: URL) -> [Entry] { files(in: folder).compactMap(entry) }

    private func entry(_ file: URL) -> Entry? {
        guard let data = try? Data(contentsOf: file), let project = try? StudioProject(data: data) else { return nil }
        let stamp = Double(file.lastPathComponent.prefix { $0 != "-" }).map { Date(timeIntervalSince1970: $0 / 1000) }
        let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        return Entry(file: file, date: stamp ?? modified ?? .distantPast, project: project)
    }

    private func prune(_ folder: URL, keeping count: Int) {
        for file in files(in: folder).dropFirst(count) { try? FileManager.default.removeItem(at: file) }
    }
}
