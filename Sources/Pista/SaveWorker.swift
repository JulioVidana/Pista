import PistaCore
import Foundation

/// Writes the work in progress away from the main thread, always in the order it was asked.
final class SaveWorker: @unchecked Sendable {
    enum Reason { case automatic, command, replace }

    struct Outcome: Sendable {
        /// The recovery copy could not be written: closing now would lose work.
        var sessionError: String?
        /// The project document could not be written. The recovery copy still has everything.
        var documentError: String?
        /// Set when the document was found under another name or folder.
        var document: URL?
        var keptVersion = false
        var isSaved: Bool { sessionError == nil && documentError == nil }
    }

    struct Document: Sendable {
        let file: URL
        let bookmark: Data?
    }

    let store: SessionStore
    private let queue = DispatchQueue(label: "guardar", qos: .userInitiated)
    // Used only on `queue`.
    private var writtenTo: URL?
    private var writtenProject: StudioProject?
    private var writtenData: Data?

    init(store: SessionStore) { self.store = store }

    /// Nil `project` means that the studio is empty.
    func save(_ project: StudioProject?, to document: Document?, _ reason: Reason = .automatic) async -> Outcome {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.write(project, document, reason)) }
        }
    }

    /// For the moments that cannot go on until the work is safe, such as quitting.
    func saveNow(_ project: StudioProject?, to document: Document?, _ reason: Reason = .automatic) -> Outcome {
        queue.sync { write(project, document, reason) }
    }

    /// Tells what a document had when it was opened.
    func opened(_ file: URL, _ project: StudioProject, _ data: Data) {
        queue.async { (self.writtenTo, self.writtenProject, self.writtenData) = (file, project, data) }
    }

    private func write(_ project: StudioProject?, _ document: Document?, _ reason: Reason) -> Outcome {
        var outcome = Outcome()
        guard var project else {
            do { try store.removeCurrent() } catch { outcome.sessionError = error.localizedDescription }
            return outcome
        }
        if let document {
            do {
                let file = reason == .automatic ? try Self.find(document) : document.file
                outcome.keptVersion = try write(project, to: file, reason)
                outcome.document = file == document.file ? nil : file
                project.document = file.path
            } catch {
                outcome.documentError = error.localizedDescription
            }
        }
        do { try store.save(project) } catch { outcome.sessionError = error.localizedDescription }
        return outcome
    }

    private func write(_ project: StudioProject, to file: URL, _ reason: Reason) throws -> Bool {
        var project = project
        project.document = nil
        if writtenTo != file {
            // After a restart nobody knows what the document has, so it is read.
            let data = reason == .automatic ? try? Data(contentsOf: file) : nil
            writtenProject = data.flatMap { try? StudioProject(data: $0) }
            // Nil when it is unreadable, or older than the recovered work: then what it has is kept as a version.
            writtenData = nil
            writtenTo = file
        }
        if reason == .automatic, let writtenProject, writtenProject.hasSameWork(as: project) { return false }
        var keptVersion = false
        switch reason {
        case .automatic, .command:
            (writtenData, keptVersion) = try store.write(project, toDocument: file, lastWritten: writtenData, alwaysKeeps: reason == .command)
        case .replace:
            let data = try project.data()
            try data.write(to: file, options: .atomic)
            writtenData = data
        }
        writtenProject = project
        return keptVersion
    }

    /// Follows a document that was moved or renamed. One that was deleted is not brought back without asking.
    private static func find(_ document: Document) throws -> URL {
        if FileManager.default.fileExists(atPath: document.file.path) { return document.file }
        var isStale = false
        if let bookmark = document.bookmark,
           let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &isStale),
           FileManager.default.fileExists(atPath: url.path), !url.path.contains("/.Trash/") { return url }
        throw ToolError("No encuentro el proyecto «\(document.file.lastPathComponent)». Usa «Guardar como…» para ponerlo en otro lugar.")
    }
}
