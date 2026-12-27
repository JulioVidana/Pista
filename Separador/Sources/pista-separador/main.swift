import Demucs
import Foundation
import MLX

/// Separates one song into stems. The app runs it as another process: it can be stopped at any moment, all of its memory
/// goes back to the system when it ends, and an error of the graphics card does not close the app.
///
/// Use: pista-separador <carpeta del modelo> <modelo> <audio> <carpeta de salida>
///
/// The audio is raw: 32-bit float, stereo, interleaved, 44.1 kHz. Each stem, and the audio itself as `original`, is
/// written as a CAF file. One JSON object per line tells how it goes: `{"progress": 0.4}`, and at the end `{"stems": [...]}`
/// or `{"error": "..."}`.

func say(_ message: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}

let arguments = CommandLine.arguments
guard arguments.count == 5, let model = DemucsModel(rawValue: arguments[2]) else {
    say(["error": "Uso: pista-separador <carpeta del modelo> <modelo> <audio> <carpeta de salida>"])
    exit(64)
}

// Nobody would use the result if the app is gone.
let watch = DispatchSource.makeTimerSource(queue: .global())
watch.schedule(deadline: .now() + 1, repeating: 1)
watch.setEventHandler { if getppid() == 1 { exit(1) } }
watch.resume()

do {
    // What is kept between steps would otherwise grow to several GB.
    Memory.cacheLimit = 256 << 20
    let audio = try RawAudio(URL(fileURLWithPath: arguments[3]))
    var options = SeparationOptions()
    options.batchSize = 1
    options.seed = 1
    let separator = try await Separator.load(model: model, cacheDirectory: URL(fileURLWithPath: arguments[1]), options: options)
    let output = try StemWriter(folder: URL(fileURLWithPath: arguments[4]), stems: separator.sources)
    let job = BlockSeparation(audio: audio, separator: separator)
    try await job.run(to: output) { say(["progress": $0]) }
    output.finish()
    say(["stems": separator.sources, "peakMemory": Memory.peakMemory])
} catch {
    say(["error": error.localizedDescription])
    exit(1)
}
