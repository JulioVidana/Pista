import PistaCore
import Foundation
import Observation

/// Projects opened lately and jobs that never got a name. The list has its own copy of what it shows,
/// so that drawing it does not touch the documents or the disks they are on.
@MainActor
@Observable
final class RecentProjects {
    struct Item: Codable, Identifiable, Equatable {
        let path: String
        var date: Date
        var songs: Int
        var wave: Data?
        var id: String { path }
        var file: URL { URL(fileURLWithPath: path) }
        var name: String { file.deletingPathExtension().lastPathComponent }
    }

    private(set) var items: [Item] = []
    private(set) var unnamed: [SessionStore.Entry] = []
    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored private var isRead = false
    private static let limit = 12
    private static let queue = DispatchQueue(label: "recientes", qos: .utility)

    init(store: SessionStore) { self.store = store }

    private nonisolated static func index(_ store: SessionStore) -> URL { store.folder.appendingPathComponent("recientes.json") }

    func refresh() {
        let store = store
        Task {
            let (saved, unnamed) = await Task.detached {
                let data = try? Data(contentsOf: Self.index(store))
                return (data.flatMap { try? JSONDecoder().decode([Item].self, from: $0) } ?? [], store.unnamed())
            }.value
            if !isRead {
                isRead = true
                // Something may have been added while the list was being read.
                items = Array((items + saved.filter { item in !items.contains { $0.path == item.path } }).prefix(Self.limit))
            }
            self.unnamed = unnamed
            if items != saved { write() }
        }
    }

    func add(_ file: URL, _ project: StudioProject) {
        items.removeAll { $0.path == file.path }
        items.insert(Item(path: file.path, date: Date(), songs: project.songCount, wave: project.wave), at: 0)
        items = Array(items.prefix(Self.limit))
        write()
    }

    /// Takes a project off the list. Its file is not touched.
    func forget(_ item: Item) {
        items.removeAll { $0.path == item.path }
        write()
    }

    private func write() {
        guard isRead, let data = try? JSONEncoder().encode(items) else { return }
        let store = store
        Self.queue.async {
            try? FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
            try? data.write(to: Self.index(store), options: .atomic)
        }
    }
}
