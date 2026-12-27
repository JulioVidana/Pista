#if MEDICION
import AppKit
import PistaCore
import SwiftUI

/// Performance test: `Pista --medir <salida.json> <carpeta de herramientas> <carpeta de estado> <audio>…`.
/// `scripts/bench.sh` builds the app with it and runs it; the app that is given to people does not have it.
/// It plays with the volume at zero and never touches the work of the user.
@MainActor
enum Bench {
    static let flag = "--medir"

    static func run(_ arguments: [String]) {
        guard arguments.count >= 4 else { fatalError("Uso: \(flag) salida.json herramientas estado audio…") }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task {
            await measure(
                output: URL(fileURLWithPath: arguments[0]), ffmpeg: FFmpeg(directory: URL(fileURLWithPath: arguments[1])),
                state: URL(fileURLWithPath: arguments[2]), files: arguments[3...].prefix { !$0.hasPrefix("-") }.map { URL(fileURLWithPath: $0) })
            exit(0)
        }
        app.run()
    }

    /// With `-medirInicio YES`, says how long the window took to appear since the process began, and quits.
    static func reportLaunch() {
        guard UserDefaults.standard.bool(forKey: "medirInicio") else { return }
        DispatchQueue.main.async {
            DispatchQueue.main.async {
                var info = kinfo_proc()
                var size = MemoryLayout<kinfo_proc>.stride
                var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
                sysctl(&name, 4, &info, &size, nil, 0)
                let start = Double(info.kp_proc.p_starttime.tv_sec) + Double(info.kp_proc.p_starttime.tv_usec) / 1e6
                print("inicio", Date().timeIntervalSince1970 - start)
                exit(0)
            }
        }
    }

    private static var results: [String: Double] = [:]

    private static func note(_ name: String, _ value: Double) {
        results[name] = value
        print("\(name)\t\(String(format: "%.3f", value))")
        fflush(stdout)
    }

    private static func measure(output: URL, ffmpeg: FFmpeg, state: URL, files: [URL]) async {
        let model = StudioModel(store: SessionStore(folder: state))
        model.restore(ffmpeg: ffmpeg)
        model.section = .cut
        let window = window(for: model, ffmpeg)
        await pause(1)
        note("memoria.vacia.MB", footprint())

        for (index, file) in files.enumerated() {
            let name = ["corto", "1h", "3h"][min(index, 2)]
            for round in ["primera", "otra_vez"] {
                model.clear()
                await pause(0.5)
                let start = ContinuousClock.now
                model.add([file], ffmpeg: ffmpeg)
                await until { model.loading == 0 && model.source != nil }
                note("abrir.\(name).\(round).s", seconds(since: start))
                await until { !model.isRendering }
                await pause(1)
            }
            note("memoria.\(name).MB", footprint())
            divide(model, into: 60)
            await pause(1)
            await draw(model, window, name)
        }

        // Memory after opening and closing the same file again and again.
        model.clear()
        for cycle in 1...6 {
            await openAndClose(files[0], model, ffmpeg)
            if cycle == 1 || cycle == 6 { note("memoria.ciclo\(cycle).MB", footprint()) }
        }

        model.add([files[0]], ffmpeg: ffmpeg)
        await until { model.loading == 0 && model.source != nil }
        await until { !model.isRendering }
        await pause(2)
        note("cpu.reposo.pct", await processor(over: 5))
        model.player.setMatching(difference: -200)
        model.player.play()
        // Counts as visible even with the screen locked.
        model.player.isWatched = true
        await pause(1)
        note("cpu.sonando.pct", await processor(over: 5))
        window.orderOut(nil)
        model.player.isWatched = window.occlusionState.contains(.visible)
        await pause(1)
        note("cpu.sonando_oculta.pct", await processor(over: 5))
        model.player.pause()
        window.orderFrontRegardless()

        if let request = model.previewRequest {
            let file = state.appendingPathComponent("resultado.wav")
            let start = ContinuousClock.now
            _ = try? await ffmpeg.render(request, to: file)
            note("resultado.cancion1.s", seconds(since: start))
        }

        let exports = state.appendingPathComponent("exportar")
        let start = ContinuousClock.now
        let count = model.facts.included
        model.export(format: .wav, folder: exports, ffmpeg: ffmpeg)
        var longest = 0.0
        while model.queue.isRunning {
            let before = ContinuousClock.now
            await pause(0.01)
            longest = max(longest, seconds(since: before) - 0.01)
        }
        note("exportar.\(count)canciones.s", seconds(since: start))
        note("exportar.espera_maxima_interfaz.ms", longest * 1000)

        let data = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])
        try? data?.write(to: output)
        model.cleanUp()
    }

    private static func openAndClose(_ file: URL, _ model: StudioModel, _ ffmpeg: FFmpeg) async {
        model.add([file], ffmpeg: ffmpeg)
        await until { model.loading == 0 && model.source != nil }
        await until { !model.isRendering }
        model.clear()
        await pause(0.5)
    }

    private static func window(for model: StudioModel, _ ffmpeg: FFmpeg) -> NSWindow {
        let view = StudioView(model: model, ffmpeg: ffmpeg, home: HomeSettings())
            .background(Theme.window).tint(Theme.accent).preferredColorScheme(.dark)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1728, height: 1050), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = NSHostingController(rootView: view)
        window.setContentSize(NSSize(width: 1728, height: 1050))
        window.orderFrontRegardless()
        return window
    }

    private static func divide(_ model: StudioModel, into count: Int) {
        guard let source = model.source else { return }
        let step = source.envelope.duration / Double(count)
        model.edit { $0.divide(source.id, at: (1..<count).map { Double($0) * step }) }
        model.select(model.list.clips.first?.id)
    }

    /// Work of the main thread for each change on screen.
    private static func draw(_ model: StudioModel, _ window: NSWindow, _ name: String) async {
        guard let source = model.source else { return }
        let duration = source.envelope.duration
        let clip = model.list.clips[1]
        let cases: [(String, (Int) -> Void)] = [
            ("acercar", { model.zoom(by: $0 < 60 ? 1.08 : 1 / 1.08, around: duration / 3) }),
            ("desplazar", { _ in model.scroll(by: model.viewport.length * 0.01) }),
            ("orilla", { model.edit("drag") { [step = Double($0)] in $0.setEnd(clip.id, to: clip.end - step * 0.02, rolling: true) } }),
            ("nombre", { step in model.edit("name") { $0.update(clip.id) { $0.name = "Canción \(step)" } } }),
            ("cortar", { step in move(over: window, to: Double(step) / 121) }),
            ("linea", { model.player.seek(to: Double($0) * duration / 130) }),
        ]
        for (label, change) in cases {
            model.showAll()
            if (label == "cortar") != model.isCutting { model.toggleCutting() }
            if label == "desplazar" { model.zoom(by: 4, around: 0) }
            await pause(0.3)
            var times: [Double] = []
            for step in 0..<120 {
                let before = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                change(step)
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                CATransaction.flush()
                await pause(0.012)
                times.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - before) / 1e6)
            }
            model.endEdit()
            times.sort()
            note("dibujo.\(name).\(label).p50.ms", times[60])
            note("dibujo.\(name).\(label).p95.ms", times[114])
        }
        model.showAll()
    }

    /// The pointer over the wave, from 0 to 1 of its width.
    private static func move(over window: NSWindow, to place: Double) {
        func timeline(_ view: NSView) -> TimelineView? { view as? TimelineView ?? view.subviews.lazy.compactMap(timeline).first }
        guard let view = window.contentView.flatMap(timeline) else { return }
        let point = view.convert(CGPoint(x: view.bounds.width * place, y: view.bounds.midY), to: nil)
        guard let event = NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 0, pressure: 0) else { return }
        view.mouseMoved(with: event)
    }

    // MARK: - Instruments

    private static func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    private static func until(_ condition: () -> Bool) async {
        while !condition() { await pause(0.005) }
    }

    private static func seconds(since start: ContinuousClock.Instant) -> Double {
        let parts = (ContinuousClock.now - start).components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    /// Per cent of one core used by this process. ffmpeg and the window server are not included.
    private static func processor(over seconds: Double) async -> Double {
        func used() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        }
        let (before, start) = (used(), ContinuousClock.now)
        await pause(seconds)
        return (used() - before) / Self.seconds(since: start) * 100
    }

    /// What Activity Monitor shows as memory, in MB.
    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}
#endif
