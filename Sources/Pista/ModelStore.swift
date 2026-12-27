import CryptoKit
import Foundation
import Observation
import PistaCore

/// Downloads the models of the separation, only when the user asks, and checks them against their SHA-256.
@MainActor
@Observable
final class ModelStore {
    private(set) var installed: Set<String> = []
    @ObservationIgnored let folder = AppFolders.models

    init() { refresh() }

    func has(_ model: SeparationModel) -> Bool { installed.contains(model.id) }

    private func file(_ file: SeparationModel.File) -> URL { folder.appendingPathComponent(file.name) }

    private func refresh() {
        // A file gets its name only after it is checked, so the name and the size are enough.
        installed = Set(SeparationModel.all.filter { model in
            model.files.allSatisfy { (try? FileManager.default.attributesOfItem(atPath: file($0).path))?[.size] as? Int64 == $0.size }
        }.map(\.id))
    }

    func remove(_ model: SeparationModel) {
        for file in model.files { try? FileManager.default.removeItem(at: self.file(file)) }
        refresh()
    }

    /// Cancelling the task stops the download and leaves nothing behind.
    func download(_ model: SeparationModel, progress: @escaping @MainActor (Double) -> Void) async throws {
        defer { refresh() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var done: Int64 = 0
        for file in model.files {
            let target = self.file(file)
            let start = done
            let temporary = try await Download(file.url) { bytes in
                Task { @MainActor in progress(Double(start + bytes) / Double(model.size)) }
            }.run()
            defer { try? FileManager.default.removeItem(at: temporary) }
            let hash = try await Task.detached { try Self.sha256(temporary) }.value
            guard hash == file.sha256 else { throw ToolError("La descarga del modelo no coincide con su suma de verificación. Inténtalo de nuevo.") }
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.moveItem(at: temporary, to: target)
            done += file.size
        }
    }

    private nonisolated static func sha256(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let piece = try handle.read(upToCount: 1 << 20), !piece.isEmpty { hash.update(data: piece) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// One file, with its progress. `URLSession.download(from:)` does not tell how it goes.
private final class Download: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let url: URL
    private let progress: @Sendable (Int64) -> Void
    private let waiting = Locked<CheckedContinuation<URL, Error>?>(nil)

    init(_ url: URL, progress: @escaping @Sendable (Int64) -> Void) {
        self.url = url
        self.progress = progress
    }

    func run() async throws -> URL {
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.withValue { $0 = continuation }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    private func finish(_ result: Result<URL, Error>) {
        let continuation = waiting.withValue { waiting in
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { return finish(.failure(ToolError("El servidor no entregó el modelo."))) }
        // The file goes away when this returns.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Pista-\(UUID().uuidString)")
        finish(Result { try FileManager.default.moveItem(at: location, to: file) }.map { file })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure((error as? URLError)?.code == .cancelled ? CancellationError() : error)) }
    }
}
