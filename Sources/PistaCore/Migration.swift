import Foundation

/// Brings the work and the preferences of «Descarga Audio», the name of the app until 1.5.
/// Everything is copied, never moved, so the earlier app still finds its own.
public struct Migration {
    public static let oldDomain = "local.descarga-audio"
    public static let oldProjectExtension = "descargaaudio"
    /// Set once the copy is complete, so that it is made only once.
    static let doneKey = "migrated"
    /// The home folder of the earlier app is still in use.
    public static let keepsHomeKey = "keepsOldHome"

    public struct Folders {
        let support: URL
        let caches: URL
        public let documents: URL

        public init(support: URL, caches: URL, documents: URL) {
            self.support = support
            self.caches = caches
            self.documents = documents
        }

        public var data: URL { support.appendingPathComponent("Pista", isDirectory: true) }
        public var analysis: URL { caches.appendingPathComponent("io.github.juliovidana.pista/analisis", isDirectory: true) }
        var oldData: URL { support.appendingPathComponent("DescargaAudio", isDirectory: true) }
        var oldAnalysis: URL { caches.appendingPathComponent("\(Migration.oldDomain)/analisis", isDirectory: true) }
        var oldHome: URL { documents.appendingPathComponent(HomeFolder.oldName, isDirectory: true) }
    }

    let folders: Folders
    let defaults: UserDefaults
    let oldPreferences: [String: Any]

    public init(folders: Folders, defaults: UserDefaults, oldPreferences: [String: Any]?) {
        self.folders = folders
        self.defaults = defaults
        self.oldPreferences = oldPreferences ?? [:]
    }

    /// Does nothing when it was done before or there is nothing to bring. After an error it can be tried again.
    public func run() throws {
        guard !defaults.bool(forKey: Self.doneKey) else { return }
        let hasOldData = FileManager.default.fileExists(atPath: folders.oldData.path)
        if hasOldData || !oldPreferences.isEmpty {
            try copy(folders.oldData, to: folders.data)
            // The analysis can be worked out again, so it is not worth stopping for.
            try? copy(folders.oldAnalysis, to: folders.analysis)
            for (key, value) in oldPreferences where defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
            if !Self.isMissing(folders.oldHome) { defaults.set(true, forKey: Self.keepsHomeKey) }
        }
        defaults.set(true, forKey: Self.doneKey)
    }

    /// Goes on without the earlier work, when the user prefers that to trying again.
    public func skip() { defaults.set(true, forKey: Self.doneKey) }

    /// The folder appears under its name only when it is complete. What is already there is left alone.
    private func copy(_ old: URL, to new: URL) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: old.path), !files.fileExists(atPath: new.path) else { return }
        let parent = new.deletingLastPathComponent()
        let partial = parent.appendingPathComponent(".\(new.lastPathComponent)-copiando", isDirectory: true)
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        if files.fileExists(atPath: partial.path) { try files.removeItem(at: partial) }
        try files.copyItem(at: old, to: partial)
        try files.moveItem(at: partial, to: new)
    }

    /// True only when it is certain. Without permission to look, the folder may well be there.
    private static func isMissing(_ folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.path, &info) != 0 && errno == ENOENT
    }
}
