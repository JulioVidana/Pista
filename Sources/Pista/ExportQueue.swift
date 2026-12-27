import PistaCore
import Foundation
import Observation

/// Saves a batch of tracks, a few at a time, and keeps the state of each one.
@MainActor
@Observable
final class ExportQueue {
    enum Status: Equatable {
        case waiting
        case working
        case done(URL, note: String)
        case failed(String)
    }

    struct Job {
        let id: UUID
        let request: RenderRequest
    }

    private(set) var statuses: [UUID: Status] = [:]
    private(set) var isRunning = false
    private(set) var message: String?

    @ObservationIgnored private var task: Task<Void, Never>?
    /// Half of the cores, so that the Mac stays free for everything else.
    private static let concurrent = max(2, min(ProcessInfo.processInfo.activeProcessorCount / 2, 6))

    var savedFiles: [URL] {
        statuses.values.compactMap { if case .done(let url, _) = $0 { url } else { nil } }
    }

    func start(_ jobs: [Job], ffmpeg: FFmpeg, folder: URL) {
        guard !isRunning, !jobs.isEmpty else { return }
        isRunning = true
        message = nil
        statuses = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, .waiting) })
        let ffmpeg = ffmpeg.inBackground()
        task = Task {
            await withTaskGroup(of: Void.self) { group in
                for (index, job) in jobs.enumerated() {
                    if index >= Self.concurrent { await group.next() }
                    if Task.isCancelled { break }
                    group.addTask { await self.save(job.id, job.request, ffmpeg: ffmpeg, folder: folder) }
                }
            }
            finish(total: jobs.count, folder: folder)
        }
    }

    func cancel() { task?.cancel() }

    func reset() {
        guard !isRunning else { return }
        statuses = [:]
        message = nil
    }

    private func save(_ id: UUID, _ request: RenderRequest, ffmpeg: FFmpeg, folder: URL) async {
        statuses[id] = .working
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).\(request.format.rawValue)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            let result = try await ffmpeg.render(request, to: temporary)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = FileNaming.freeDestination(for: "\(request.name).\(request.format.rawValue)", in: folder)
            try FileManager.default.moveItem(at: temporary, to: target)
            statuses[id] = .done(target, note: Self.note(result))
        } catch {
            statuses[id] = Task.isCancelled ? nil : .failed(error.localizedDescription)
        }
    }

    private static func note(_ result: RenderResult) -> String {
        guard let level = result.after.integrated else { return "Guardada. Muy corta para medir su volumen." }
        let value = level.formatted(.number.precision(.fractionLength(1)))
        return result.isCapped
            ? "Quedó en \(value) LUFS; subirla más la distorsionaría."
            : "\(value) LUFS"
    }

    private func finish(total: Int, folder: URL) {
        isRunning = false
        let cancelled = Task.isCancelled
        statuses = statuses.filter { if case .waiting = $0.value { false } else { true } }
        let saved = savedFiles.count
        message = cancelled
            ? "Cancelado. Se guardaron \(saved) de \(total)."
            : "Se guardaron \(saved) de \(total) en Exportaciones › \(folder.lastPathComponent)."
    }
}
