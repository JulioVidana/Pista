import AppKit
import PistaCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let studioProject = UTType(exportedAs: "io.github.juliovidana.pista.project", conformingTo: .json)
    /// Projects made until 1.5. They open and are saved as they are.
    static let oldProject = UTType(importedAs: "local.descarga-audio.project", conformingTo: .json)
}

extension URL {
    var isProject: Bool { ["pista", Migration.oldProjectExtension].contains(pathExtension.lowercased()) }
}

/// Panels for project documents and for audio that moved.
@MainActor
enum ProjectPanel {
    static func open(_ model: StudioModel, ffmpeg: FFmpeg, home: HomeSettings) {
        let panel = NSOpenPanel()
        panel.directoryURL = home.home.path(of: .projects)
        panel.allowedContentTypes = [.studioProject, .oldProject, .json]
        panel.prompt = "Abrir"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        model.openDocument(file, ffmpeg: ffmpeg)
    }

    static func save(_ model: StudioModel, home: HomeSettings) {
        if model.document != nil { model.saveDocument() } else { Task { _ = await prepareAndSave(model, home) } }
    }

    /// Makes the projects folder first, so that the panel can start in it.
    static func prepareAndSave(_ model: StudioModel, _ home: HomeSettings) async -> Bool {
        _ = await home.folder(.projects)
        return saveAs(model, home: home)
    }

    @discardableResult
    static func saveAs(_ model: StudioModel, home: HomeSettings) -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.studioProject]
        panel.canCreateDirectories = true
        panel.directoryURL = model.document?.deletingLastPathComponent() ?? home.home.path(of: .projects)
        panel.nameFieldStringValue = model.document?.deletingPathExtension().lastPathComponent ?? model.sources.first?.name ?? "Proyecto"
        panel.message = "Guarda los cortes y ajustes. El audio no se copia: conserva los archivos originales."
        guard panel.runModal() == .OK, let file = panel.url else { return false }
        model.saveDocument(to: file)
        return true
    }

    static func locate(_ missing: StudioProject.Source, _ model: StudioModel, ffmpeg: FFmpeg) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie]
        panel.message = "Busca «\(missing.fileName)»"
        panel.prompt = "Elegir"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        model.locate(missing.id, at: file, ffmpeg: ffmpeg)
    }
}

/// The same actions for the menu bar and for the button of the window.
/// The menu bar is redrawn late, so there the items with a shortcut stay on, and each action checks if it can be done.
struct ProjectActions: View {
    let model: StudioModel
    /// Asked when the action runs, because the tools may get ready after the menu was made.
    let ffmpeg: () -> FFmpeg?
    let home: HomeSettings
    var isMenuBar = false

    private var canStart: Bool { model.hasWork && !model.isBusy }
    private var canOpen: Bool { ffmpeg() != nil && !model.isBusy }

    var body: some View {
        Button("Nuevo") {
            guard canStart else { return }
            model.clear()
            model.section = .cut
        }
        .keyboardShortcut(isMenuBar ? KeyboardShortcut("n") : nil).disabled(!isMenuBar && !canStart)
        Button("Abrir proyecto…") {
            guard canOpen, let ffmpeg = ffmpeg() else { return }
            ProjectPanel.open(model, ffmpeg: ffmpeg, home: home)
        }
        .keyboardShortcut(isMenuBar ? KeyboardShortcut("o") : nil).disabled(!isMenuBar && !canOpen)
        Menu("Versiones anteriores") {
            ForEach(model.versions) { version in
                Button("\(version.date.formatted(date: .abbreviated, time: .shortened)) · \(version.project.songCount) canciones") {
                    if let ffmpeg = ffmpeg() { model.restore(version, ffmpeg: ffmpeg) }
                }
            }
        }
        .disabled(model.versions.isEmpty || !canOpen)
        Divider()
        Button(model.document == nil ? "Guardar proyecto…" : "Guardar") { if model.hasWork { ProjectPanel.save(model, home: home) } }
            .keyboardShortcut(isMenuBar ? KeyboardShortcut("s") : nil).disabled(!isMenuBar && !model.hasWork)
        Button("Guardar como…") { if model.hasWork { Task { _ = await ProjectPanel.prepareAndSave(model, home) } } }
            .keyboardShortcut(isMenuBar ? KeyboardShortcut("s", modifiers: [.command, .shift]) : nil).disabled(!isMenuBar && !model.hasWork)
    }
}

/// Says that the work is safe without asking for attention.
struct SaveStatus: View {
    let model: StudioModel

    var body: some View {
        HStack(spacing: 5) {
            switch model.saveState {
            case .none: EmptyView()
            case .pending: label("Guardando…", "circle.dotted", Theme.secondary)
            case .saved: label("Guardado", "checkmark", Theme.secondary)
            case .failed(let reason): label("No se pudo guardar", "exclamationmark.triangle.fill", Theme.coral).help(reason)
            }
        }
        .font(Theme.Fonts.caption).lineLimit(1).fixedSize()
    }

    private func label(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol).foregroundStyle(color)
            .help(model.document.map { "Cada cambio se guarda solo en «\($0.lastPathComponent)»" }
                ?? "Se guarda solo mientras trabajas y vuelve al abrir la app")
    }
}

/// Audio of the project that cannot be found. Its songs stay in the project.
struct MissingAudio: View {
    let model: StudioModel
    let ffmpeg: FFmpeg?

    var body: some View {
        ForEach(model.missing) { source in
            Notice(symbol: "questionmark.folder", text: "No encuentro «\(source.fileName)». Sus \(source.clips.count) canciones siguen guardadas.") {
                Button("Buscar…") { if let ffmpeg { ProjectPanel.locate(source, model, ffmpeg: ffmpeg) } }.buttonStyle(.app).disabled(ffmpeg == nil)
            }
        }
    }
}
