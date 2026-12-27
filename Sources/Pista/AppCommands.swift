import PistaCore
import SwiftUI

/// The menu bar. SwiftUI may update it late, so what has a shortcut is always on and checks by itself if it can run.
/// Keys without ⌘ are not here, because a menu would take them away from the text fields; the studio reads them itself.
struct AppCommands: Commands {
    let studio: StudioModel
    let tools: ToolManager
    let home: HomeSettings

    @Environment(\.openWindow) private var openWindow

    /// Nothing changes while the songs are being exported.
    private var canEdit: Bool { studio.section == .cut && studio.source != nil && !studio.queue.isRunning }

    private var separate: SeparateModel { studio.separate }
    private var canMix: Bool { studio.section == .separate && separate.stems != nil }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("Acerca de Pista") { openWindow(id: "about") }
        }
        CommandGroup(replacing: .newItem) {
            ProjectActions(model: studio, ffmpeg: { tools.ffmpeg }, home: home, isMenuBar: true)
        }
        CommandGroup(replacing: .importExport) {
            Button("Agregar audio…") {
                guard let ffmpeg = tools.ffmpeg, !studio.isBusy else { return }
                studio.section = .cut
                studio.add(AudioPicker.choose(multiple: true), ffmpeg: ffmpeg)
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Exportar") { if canEdit { studio.wantsExport = true } else if canMix { separate.wantsExport = true } }
                .keyboardShortcut("e")
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Deshacer") { undo(#selector(UndoManager.undo), studio.undo) }.keyboardShortcut("z")
            Button("Rehacer") { undo(#selector(UndoManager.redo), studio.redo) }.keyboardShortcut("z", modifiers: [.command, .shift])
            Divider()
            // Always on too: right after an audio opens, this menu may not know yet that there is something to take away.
            Button("Quitar divisiones") { if canEdit { studio.makeWhole() } }
        }
        CommandGroup(before: .sidebar) {
            Button("Descargar") { studio.section = .download }.keyboardShortcut("1")
            Button("Cortar") { studio.section = .cut }.keyboardShortcut("2")
            Button("Separar") { studio.section = .separate }.keyboardShortcut("3")
            Divider()
            Button("Acercar") { if canEdit { studio.zoom(by: 2) } else if canMix { separate.zoom(by: 2) } }.keyboardShortcut("+")
            Button("Alejar") { if canEdit { studio.zoom(by: 0.5) } else if canMix { separate.zoom(by: 0.5) } }.keyboardShortcut("-")
            Button("Ver la canción elegida", action: studio.zoomToSelection).disabled(!canEdit || !studio.facts.hasSelection)
            Button("Ver todo el audio") { if canEdit { studio.showAll() } else if canMix { separate.showAll() } }.keyboardShortcut("0")
            Divider()
        }
        CommandMenu("Canción") {
            Button("Detectar canciones") { if canEdit { studio.detectSongs() } }.keyboardShortcut("d")
            Button("Unir con la anterior") { if canEdit, studio.facts.canJoin { studio.joinPrevious() } }.keyboardShortcut("j")
            Divider()
            Group {
                Button("Reproducir o pausar", action: studio.player.toggle)
                Button("Alternar original y resultado") { studio.player.hearsResult.toggle() }
                Button("Repetir la canción") { studio.player.loops.toggle() }
                Divider()
                Toggle("Tijeras", isOn: Binding(get: { studio.isCutting }, set: { _ in studio.toggleCutting() }))
                Button("Dividir en la línea", action: studio.splitAtPlayhead)
                Button("Separar en pistas…") { studio.selection.map(studio.separateClip) }.disabled(!studio.facts.hasSelection)
                Button("Quitar", action: studio.removeSelected).disabled(!studio.facts.hasSelection)
                Divider()
                Button("Agregar un corte", action: studio.addCut).disabled(!studio.facts.canAddCut)
                Button("Quitar un corte", action: studio.removeCut).disabled(!studio.facts.canRemoveCut)
                Button("Quitar silencios", action: studio.trimSilence)
            }
            .disabled(!canEdit)
        }
        CommandMenu("Mezcla") {
            Group {
                Button("Reproducir o pausar", action: separate.player.toggle)
                Button("Alternar mezcla y original") { separate.player.hearsOriginal.toggle() }
                Button("Repetir") { separate.player.loops.toggle() }
                Divider()
                ForEach(Mix.Quick.allCases) { quick in
                    Button(quick.rawValue) { separate.apply(quick) }.disabled(!quick.isPossible(separate.lanes))
                }
            }
            .disabled(!canMix)
        }
        CommandGroup(replacing: .help) {
            Button("Atajos de teclado") { studio.showsShortcuts = true }.keyboardShortcut("/")
        }
    }

    /// While something is being typed, the text goes first.
    private func undo(_ action: Selector, _ change: () -> Void) {
        if NSApp.keyWindow?.firstResponder is NSTextView {
            NSApp.sendAction(Selector((NSStringFromSelector(action) + ":")), to: nil, from: nil)
        } else if canEdit {
            change()
        }
    }
}
