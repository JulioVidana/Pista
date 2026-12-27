import AppKit
import SwiftUI

@main
enum Main {
    @MainActor static func main() {
        #if MEDICION
        if CommandLine.arguments.dropFirst().first == Bench.flag { return Bench.run(Array(CommandLine.arguments.dropFirst(2))) }
        #endif
        AppFolders.migrate()
        PistaApp.main()
    }
}

struct PistaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Pista", id: "main") {
            MainView(store: delegate.store, studio: delegate.studio, home: delegate.home)
                .background(WindowGuard(canClose: delegate.canClose))
                .task { await delegate.store.prepare() }
                #if MEDICION
                .onAppear(perform: Bench.reportLaunch)
                #endif
        }
        .defaultSize(width: 1180, height: 820)
        .commands { AppCommands(studio: delegate.studio, tools: delegate.store.tools, home: delegate.home) }

        Window("Acerca de Pista", id: "about") { AboutView() }
            .windowResizability(.contentSize)
            .windowStyle(.hiddenTitleBar)
            .defaultPosition(.center)

        Settings { SettingsView(tools: delegate.store.tools, home: delegate.home, separate: delegate.studio.separate) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = DownloadStore()
    let studio = StudioModel()
    let home = HomeSettings()
    /// The window already asked, so quitting because it closed does not ask again.
    private var hasAgreed = false

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        hasAgreed || canClose() ? .terminateNow : .terminateCancel
    }

    /// Saves, and asks only when closing would stop something or lose work.
    func canClose() -> Bool {
        let downloads = store.items.count { $0.isActive || $0.status == .waiting }
        if studio.queue.isRunning || studio.separate.isWorking || downloads > 0 {
            let work = [studio.queue.isRunning || studio.separate.isExporting ? "exportando" : nil,
                        studio.separate.job != nil ? "separando una canción" : nil,
                        downloads > 0 ? "descargando \(downloads == 1 ? "un audio" : "\(downloads) audios")" : nil].compactMap { $0 }
            guard ask("Todavía estoy \(work.formatted(.list(type: .and).locale(Locale(identifier: "es"))))", "Si cierras ahora, lo que falta se cancela. Lo que ya terminó se conserva.",
                      ["Seguir trabajando", "Cerrar de todos modos"]) == 1 else { return false }
        }
        while !studio.saveNow() {
            let reason = if case .failed(let error) = studio.saveState { error } else { "" }
            switch ask("No pude guardar tu trabajo", "\(reason)\n\nSi cierras ahora puedes perder los últimos cambios.",
                       ["Guardar en otro lugar…", "Cancelar", "Cerrar sin guardar"]) {
            case 0:
                if ProjectPanel.saveAs(studio, home: home), studio.isSafeInDocument { return agree() }
            case 1: return false
            default: return agree()
            }
        }
        return agree()
    }

    private func agree() -> Bool {
        hasAgreed = true
        // If something else stops the app from closing, the next time it asks again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.hasAgreed = false }
        return true
    }

    /// Index of the button that was chosen. The first one is the default.
    private func ask(_ title: String, _ text: String, _ buttons: [String]) -> Int {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = text
        buttons.forEach { alert.addButton(withTitle: $0) }
        return alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    /// A project opened from the Finder waits here until the tools are ready.
    func application(_ application: NSApplication, open urls: [URL]) {
        studio.requested = urls.first(where: \.isFileURL)
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.stopAll()
        studio.cleanUp()
    }
}

/// Asks before the window closes. SwiftUI has no way to refuse, so this stands in front of the delegate it gave the window.
struct WindowGuard: NSViewRepresentable {
    let canClose: @MainActor () -> Bool

    func makeNSView(context: Context) -> NSView {
        let view = Finder()
        view.canClose = canClose
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Finder: NSView {
        var canClose: (@MainActor () -> Bool)?
        private var stand: Stand?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, stand == nil, let canClose else { return }
            // SwiftUI sets its own delegate after this, in the same pass.
            DispatchQueue.main.async {
                window.titleVisibility = .hidden
                let stand = Stand(original: window.delegate, canClose: canClose)
                window.delegate = stand
                self.stand = stand
            }
        }
    }

    private final class Stand: NSObject, NSWindowDelegate {
        private weak var original: NSWindowDelegate?
        private let canClose: @MainActor () -> Bool

        init(original: NSWindowDelegate?, canClose: @escaping @MainActor () -> Bool) {
            self.original = original
            self.canClose = canClose
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            canClose() && (original?.windowShouldClose?(sender) ?? true)
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || original?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? { original }
    }
}
