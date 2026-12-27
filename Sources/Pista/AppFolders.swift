import AppKit
import PistaCore

/// Where the app keeps its own files. Launched with `-datos <carpeta>`, everything goes there and the work of the user is not touched.
enum AppFolders {
    private static let otherPlace = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["datos"] as? String

    private static let folders: Migration.Folders = {
        if let path = otherPlace {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            return .init(support: root, caches: root.appendingPathComponent("Caches", isDirectory: true),
                         documents: root.appendingPathComponent("Documentos", isDirectory: true))
        }
        func standard(_ folder: FileManager.SearchPathDirectory) -> URL { FileManager.default.urls(for: folder, in: .userDomainMask)[0] }
        return .init(support: standard(.applicationSupportDirectory), caches: standard(.cachesDirectory), documents: standard(.documentDirectory))
    }()

    static let data = folders.data
    static let cache = folders.analysis
    static let documents = folders.documents
    static let tools = data.appendingPathComponent("tools", isDirectory: true)
    static let models = data.appendingPathComponent("modelos", isDirectory: true)
    static let stems = data.appendingPathComponent("pistas", isDirectory: true)

    /// Has to run before anything reads the preferences or the saved session.
    @MainActor static func migrate() {
        // In another folder nothing is brought. Noting it as done would leave the user without the real one.
        guard otherPlace == nil else { return }
        let migration = Migration(folders: folders, defaults: .standard, oldPreferences: UserDefaults.standard.persistentDomain(forName: Migration.oldDomain))
        while true {
            do { return try migration.run() } catch {
                let alert = NSAlert()
                alert.messageText = "No pude traer tu trabajo de Descarga Audio"
                alert.informativeText = "\(error.localizedDescription)\n\nTus datos siguen donde estaban."
                ["Reintentar", "Salir", "Seguir sin ellos"].forEach { alert.addButton(withTitle: $0) }
                switch alert.runModal() {
                case .alertFirstButtonReturn: continue
                case .alertSecondButtonReturn: exit(0)
                default: return migration.skip()
                }
            }
        }
    }
}

extension SessionStore {
    static let standard = SessionStore(folder: AppFolders.data)
}
