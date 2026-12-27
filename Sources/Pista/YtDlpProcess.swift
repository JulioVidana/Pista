import PistaCore
import Foundation

/// A running yt-dlp process and the events it reports.
final class YtDlpProcess: @unchecked Sendable {
    let events: AsyncStream<OutputEvent>
    private let process = Process()
    private let continuation: AsyncStream<OutputEvent>.Continuation

    init(executable: URL, arguments: [String]) {
        (events, continuation) = AsyncStream.makeStream(of: OutputEvent.self)
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
    }

    /// Starts the process. `events` ends when the process has exited.
    func start() throws {
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()

        let process = process
        let continuation = continuation
        Thread.detachNewThread {
            var buffer = LineBuffer()
            while true {
                let data = pipe.fileHandleForReading.availableData
                if data.isEmpty { break }
                for line in buffer.append(data) {
                    if let event = OutputEvent.parse(line) { continuation.yield(event) }
                }
            }
            if let last = buffer.flush(), let event = OutputEvent.parse(last) { continuation.yield(event) }
            process.waitUntilExit()
            continuation.finish()
        }
    }

    /// Exit code. Valid only after `events` has ended.
    var exitCode: Int32 { process.terminationStatus }

    /// SIGINT lets yt-dlp stop its own ffmpeg before it exits.
    func stop() {
        guard process.isRunning else { return }
        process.interrupt()
        let process = process
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
            if process.isRunning { process.terminate() }
        }
    }
}
