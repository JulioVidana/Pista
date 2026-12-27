import AppKit
import PistaCore
import Observation

/// Where downloads, projects and exports go, and what the user chose about it.
@MainActor
@Observable
final class HomeSettings {
    private(set) var home: HomeFolder
    /// Another folder only for downloads. In 1.4 it was the only one that could be chosen.
    private(set) var downloads: String
    /// Why the last attempt to use the folder failed.
    var problem: String?

    @ObservationIgnored private let defaults: UserDefaults
    private static let homeKey = "homeFolder"
    private static let downloadsKey = "folder"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        home = Self.home(defaults)
        downloads = defaults.string(forKey: Self.downloadsKey) ?? ""
    }

    private static func home(_ defaults: UserDefaults) -> HomeFolder {
        HomeFolder(chosen: defaults.string(forKey: homeKey) ?? "", documents: AppFolders.documents, keepsOldName: defaults.bool(forKey: Migration.keepsHomeKey))
    }

    var downloadsFolder: URL { downloads.isEmpty ? home.path(of: .downloads) : URL(fileURLWithPath: downloads, isDirectory: true) }

    /// Readies the folder away from the main thread, because macOS may stop to ask for permission. Nil, with `problem` set, when it cannot be used.
    func folder(_ section: HomeFolder.Section) async -> URL? {
        let (home, downloads) = (home, downloads)
        do {
            let url = try await Task.detached {
                guard section == .downloads, !downloads.isEmpty else { return try home.prepare(section) }
                let folder = URL(fileURLWithPath: downloads, isDirectory: true)
                try HomeFolder.check(folder)
                return folder
            }.value
            problem = nil
            return url
        } catch {
            problem = error.localizedDescription
            return nil
        }
    }

    func chooseHome() {
        guard let folder = Self.choose("Ahí se creará la carpeta «\(HomeFolder.name)». Lo que ya tienes se queda donde está.", at: home.url.deletingLastPathComponent()) else { return }
        do {
            let url = try HomeFolder.adopt(folder)
            defaults.set(url.path, forKey: Self.homeKey)
            home = Self.home(defaults)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    func useDefaultHome() {
        defaults.removeObject(forKey: Self.homeKey)
        home = Self.home(defaults)
        problem = nil
    }

    func chooseDownloads() {
        guard let folder = Self.choose("Solo para las descargas.", at: downloadsFolder) else { return }
        downloads = folder.path
        defaults.set(downloads, forKey: Self.downloadsKey)
        problem = nil
    }

    func useHomeForDownloads() {
        downloads = ""
        defaults.removeObject(forKey: Self.downloadsKey)
        problem = nil
    }

    /// The nearest folder that exists, because the home is made only when it is first needed.
    func showInFinder() {
        let url = FileManager.default.fileExists(atPath: home.url.path) ? home.url : home.url.deletingLastPathComponent()
        if !NSWorkspace.shared.open(url) { problem = HomeFolder.Problem.missing(home.url.path).localizedDescription }
    }

    private static func choose(_ message: String, at folder: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = message
        panel.directoryURL = folder
        panel.prompt = "Elegir"
        return panel.runModal() == .OK ? panel.url : nil
    }
}
