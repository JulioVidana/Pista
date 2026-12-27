import Foundation
import PistaCore

/// Runs the separator. Cancelling the task stops it.
struct SeparatorProcess: Sendable {
    let executable: URL

    /// It comes inside the app. `-separador <ruta>` uses another one while developing.
    static func find() throws -> SeparatorProcess {
        let argument = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["separador"] as? String
        let file = argument.map { URL(fileURLWithPath: $0) } ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/separador/pista-separador")
        guard FileManager.default.isExecutableFile(atPath: file.path) else {
            throw ToolError("Esta copia de Pista no trae el separador. Compílala con scripts/build-app.sh.")
        }
        return SeparatorProcess(executable: file)
    }

    func run(_ audio: URL, model: SeparationModel, models: URL, to folder: URL, progress: @escaping @MainActor (Double) -> Void) async throws {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = executable
        process.arguments = [models.path, model.id, audio.path, folder.path]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .userInitiated
        let output = Pipe()
        process.standardOutput = output

        let (events, continuation) = AsyncStream.makeStream(of: SeparatorEvent.self)
        try process.run()
        Thread.detachNewThread {
            var buffer = LineBuffer()
            while case let data = output.fileHandleForReading.availableData, !data.isEmpty {
                for line in buffer.append(data) { SeparatorEvent.parse(line).map { _ = continuation.yield($0) } }
            }
            process.waitUntilExit()
            continuation.finish()
        }

        var isFinished = false
        var failure: String?
        await withTaskCancellationHandler {
            for await event in events {
                switch event {
                case .progress(let fraction): await progress(fraction)
                case .finished: isFinished = true
                case .failed(let reason): failure = reason
                }
            }
        } onCancel: { process.terminate() }
        try Task.checkCancellation()
        if let failure { throw ToolError(failure) }
        // The graphics card stops the whole process when it runs out of memory or of time.
        guard isFinished, process.terminationStatus == 0 else {
            throw ToolError("El separador se detuvo antes de terminar. Suele ser por falta de memoria: cierra otras apps pesadas e inténtalo de nuevo.")
        }
    }
}
