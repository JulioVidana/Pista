import AppKit
import PistaCore
import SwiftUI
import UniformTypeIdentifiers

struct StudioView: View {
    let model: StudioModel
    let ffmpeg: FFmpeg?
    let home: HomeSettings

    @State private var isPasting = false
    @State private var keyMonitor: Any?

    var body: some View {
        Group {
            if let source = model.source {
                GeometryReader { geometry in
                    VStack(spacing: 10) {
                        TransportBar(model: model)
                        StudioToolbar(model: model, isPasting: $isPasting)
                        // The wave gives way first in a small window; in a large one the songs get the extra room.
                        WaveTimeline(model: model, source: source, waveHeight: min(max(geometry.size.height - 540, 170), 240))
                        HStack(alignment: .top, spacing: 10) {
                            ClipTable(model: model, add: add)
                            Inspector(model: model, ffmpeg: ffmpeg)
                        }
                        .frame(maxHeight: .infinity)
                        MissingAudio(model: model, ffmpeg: ffmpeg)
                        NoticeBar(model: model)
                        ExportBar(model: model, ffmpeg: ffmpeg, home: home)
                    }
                    .padding(Theme.Space.large)
                }
            } else {
                StartScreen(model: model, ffmpeg: ffmpeg, home: home, add: add)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PreviewUpdater(model: model, ffmpeg: ffmpeg))
        .dropDestination(for: URL.self) { files, _ in open(files.filter(\.isFileURL)) }
        .onChange(of: model.currentSource) { leaveFields() }
        .onAppear {
            startKeys()
            leaveFields()
        }
        .onDisappear(perform: stopKeys)
        .sheet(isPresented: $isPasting) { PasteSheet(model: model) }
    }

    /// Otherwise a text field takes the keyboard and the space bar would not play.
    private func leaveFields() {
        DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }
    }

    private func open(_ files: [URL]) -> Bool {
        guard let ffmpeg, !files.isEmpty else { return false }
        if let project = files.first(where: { $0.isProject }) {
            model.openDocument(project, ffmpeg: ffmpeg)
        } else {
            model.add(files, ffmpeg: ffmpeg)
        }
        return true
    }

    private func add() {
        guard let ffmpeg else { return }
        model.add(AudioPicker.choose(multiple: true), ffmpeg: ffmpeg)
    }

    // MARK: - Keyboard

    /// Plain keys work only while no text is being written.
    private func startKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let window = event.window, window.isMainWindow, window.attachedSheet == nil,
                  !(window.firstResponder is NSTextView), !FineSlider.hasFocus,
                  event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
                  model.source != nil, !model.queue.isRunning else { return event }
            let step = event.modifierFlags.contains(.shift) ? 1.0 : 0.1
            switch event.keyCode {
            case 49: model.player.toggle() // space
            case 51, 117: model.removeSelected() // delete
            case 53 where model.isCutting: model.stopCutting() // escape
            case 123: model.player.seek(to: model.player.time - step) // left
            case 124: model.player.seek(to: model.player.time + step) // right
            default:
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "s": model.splitAtPlayhead()
                case "b": model.toggleCutting()
                case "x": model.player.hearsResult.toggle()
                case "c": model.player.loops.toggle()
                case "z": model.zoomToSelection()
                default: return event
                }
            }
            return nil
        }
    }

    private func stopKeys() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        model.stopCutting()
        model.player.pause()
    }
}

@MainActor
enum AudioPicker {
    static func choose(multiple: Bool) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie]
        panel.allowsMultipleSelection = multiple
        panel.prompt = "Elegir"
        return panel.runModal() == .OK ? panel.urls : []
    }
}

/// Prepares the result when something that it depends on changes. It draws nothing, so the rest of the window is not laid out again.
private struct PreviewUpdater: View {
    let model: StudioModel
    let ffmpeg: FFmpeg?

    var body: some View {
        Color.clear
            .onChange(of: model.previewRequest) { model.refreshPreview(ffmpeg: ffmpeg) }
            .onChange(of: model.player.hearsResult) { _, hears in
                if hears, model.preview == nil { model.refreshPreview(ffmpeg: ffmpeg) }
            }
            .onAppear { if model.preview == nil { model.refreshPreview(ffmpeg: ffmpeg) } }
    }
}

// MARK: - Transport

private struct TransportBar: View {
    @Bindable var model: StudioModel

    var body: some View {
        HStack(spacing: 16) {
            HStack(spacing: 4) {
                Button("Ir al inicio de la canción", systemImage: "backward.end.fill") {
                    model.player.seek(to: model.selectedClip?.start ?? 0)
                }
                .buttonStyle(.quiet).help("Ir al inicio de la canción")
                PlayButton(player: model.player)
                Button("Repetir", systemImage: "repeat") { model.player.loops.toggle() }
                    .buttonStyle(.app(.quiet, isOn: model.player.loops)).help("Repetir la canción elegida (C)")
                    .accessibilityAddTraits(model.player.loops ? .isSelected : [])
            }
            .labelStyle(AppLabelStyle(showsTitle: false))

            VStack(alignment: .leading, spacing: 0) {
                TimeDisplay { [player = model.player] in player.time }.frame(width: 170, height: 30)
                SongCaption(model: model)
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
            .frame(width: 250, alignment: .leading)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.Radius.control))

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Segments(title: "Escuchar", selection: Bindable(model.player).hearsResult, options: [(false, "Original"), (true, "Resultado")])
                        .help("Cambia al instante entre el original y el resultado (X)")
                    if model.isRendering { ProgressView().controlSize(.small) }
                }
                Toggle("Comparar al mismo volumen", isOn: $model.matchesLoudness)
                    .toggleStyle(.checkbox).font(Theme.Fonts.caption).foregroundStyle(Theme.secondary)
                    .help("Baja la versión más fuerte solo al escuchar, para juzgar el sonido y no el volumen")
            }
            Spacer(minLength: 0)
            LevelMeter { [player = model.player] in player.levels }.frame(minWidth: 120, maxWidth: 240).frame(height: 20)
        }
        .padding(10)
        .panel()
    }
}

private struct PlayButton: View {
    let player: StudioPlayer

    var body: some View {
        Button(action: player.toggle) {
            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 15)).frame(width: 18, height: 18)
        }
        .buttonStyle(.app(.primary, isLarge: true))
        .help("Reproducir o pausar (espacio)")
        .accessibilityLabel(player.isPlaying ? "Pausar" : "Reproducir")
    }
}

private struct SongCaption: View {
    let model: StudioModel

    var body: some View {
        let name = model.selectedClip?.name ?? ""
        Text(name.isEmpty ? model.source?.name ?? "" : name)
            .font(Theme.Fonts.caption).foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.middle)
    }
}

// MARK: - Tools

private struct StudioToolbar: View {
    let model: StudioModel
    @Binding var isPasting: Bool

    @State private var isDetecting = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(titles: 2)
            row(titles: 1)
            row(titles: 0)
        }
        .buttonStyle(.app)
        .disabled(model.queue.isRunning)
    }

    /// The names of the least used tools give way first in a small window.
    private func row(titles: Int) -> some View {
        let facts = model.facts
        return HStack(spacing: 6) {
            Button("Tijeras", systemImage: "scissors", action: model.toggleCutting)
                .buttonStyle(.app(model.isCutting ? .primary : .normal))
                .labelStyle(AppLabelStyle())
                .help("Con esta herramienta, cada clic en la onda hace un corte (B)")
                .accessibilityAddTraits(model.isCutting ? .isSelected : [])
            Group {
                Button("Dividir", systemImage: "square.split.2x1", action: model.splitAtPlayhead)
                    .help("Divide en la línea de reproducción, también mientras suena (S)")
                Button("Unir", systemImage: "arrow.right.and.line.vertical.and.arrow.left", action: model.joinPrevious)
                    .help("Une la canción con la anterior (⌘J)").disabled(!facts.canJoin)
                Button("Quitar", systemImage: "trash", action: model.removeSelected)
                    .help("Quita la canción de la lista (Suprimir)").disabled(!facts.hasSelection)
            }
            .labelStyle(AppLabelStyle(showsTitle: titles > 0))
            separator
            Group {
                Button("Detectar", systemImage: "wand.and.stars") { isDetecting = true }
                    .help("Busca los cambios de canción y corta el audio")
                    .popover(isPresented: $isDetecting, arrowEdge: .bottom) { DetectionPanel(model: model, isShown: $isDetecting) }
            }
            .labelStyle(AppLabelStyle())
            Button("Quitar divisiones", systemImage: "rectangle", action: model.makeWhole)
                .labelStyle(AppLabelStyle(showsTitle: titles > 0)).disabled(facts.isWhole)
                .help("Deja este audio en una sola pieza, de principio a fin")
            Button("Separar", systemImage: "square.3.layers.3d") { model.selection.map(model.separateClip) }
                .labelStyle(AppLabelStyle()).disabled(!facts.hasSelection)
                .help("Separa la canción elegida en voz, batería, bajo y lo demás")
            separator
            Button("Quitar un corte", systemImage: "minus", action: model.removeCut)
                .disabled(!facts.canRemoveCut).help("Quita el último corte agregado con + o, si no hay, el menos seguro")
            Button("Agregar un corte", systemImage: "plus", action: model.addCut)
                .disabled(!facts.canAddCut).help("Agrega el siguiente corte más probable y va a él para que lo escuches")
            Group {
                Button("Pegar lista…", systemImage: "list.bullet.clipboard") { isPasting = true }
                    .help("Pega los nombres, o tiempos y nombres, de las canciones")
                Button("Quitar silencios", systemImage: "arrow.left.and.right.square", action: model.trimSilence)
                    .help("Ajusta el inicio y el final de cada canción para quitar el silencio")
            }
            .labelStyle(AppLabelStyle(showsTitle: titles > 1))
            Spacer(minLength: 8)
            Button("Deshacer", systemImage: "arrow.uturn.backward", action: model.undo).disabled(!facts.canUndo).help("Deshacer (⌘Z)")
            Button("Rehacer", systemImage: "arrow.uturn.forward", action: model.redo).disabled(!facts.canRedo).help("Rehacer (⇧⌘Z)")
            separator
            Button("Alejar", systemImage: "minus.magnifyingglass") { model.zoom(by: 0.5) }.help("Alejar (⌘−)")
            Button("Acercar", systemImage: "plus.magnifyingglass") { model.zoom(by: 2) }.help("Acercar (⌘+), pellizcar o ⌘ y desplazar")
            Button("Ver canción", systemImage: "arrow.up.left.and.down.right.magnifyingglass", action: model.zoomToSelection).help("Ver la canción elegida (Z)")
            Button("Ver todo", systemImage: "arrow.left.and.right", action: model.showAll).help("Ver todo el audio (⌘0)")
        }
        .labelStyle(AppLabelStyle(showsTitle: false))
    }

    private var separator: some View { Theme.line.frame(width: 1, height: 18).padding(.horizontal, 4) }
}

private struct DetectionPanel: View {
    @Bindable var model: StudioModel
    @Binding var isShown: Bool
    @AppStorage(StudioModel.dividesOnOpenKey) private var dividesOnOpen = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Duración mínima de una canción")
                    Spacer()
                    Text("\(Int(model.minTrack)) s").monospacedDigit().foregroundStyle(Theme.secondary)
                }
                FineSlider(title: "Duración mínima de una canción", value: $model.minTrack, range: 5...300, step: 5, unit: "segundos")
            }
            HStack {
                Toggle("Sé cuántas canciones hay", isOn: Binding(
                    get: { model.songCount != nil },
                    set: { model.songCount = $0 ? max(2, model.source.map { model.list.clips(of: $0.id).count } ?? 2) : nil }))
                    .toggleStyle(.checkbox)
                Spacer()
                if let count = model.songCount {
                    Stepper("\(count)", value: Binding(get: { count }, set: { model.songCount = $0 }), in: 2...200).monospacedDigit()
                }
            }
            .frame(height: 24)
            Divider()
            HStack {
                Text("Reemplaza los cortes actuales.\nSe puede deshacer.").font(Theme.Fonts.caption).foregroundStyle(Theme.secondary)
                Spacer()
                Button("Detectar") {
                    model.detectSongs()
                    isShown = false
                }
                .buttonStyle(.primary)
            }
            Divider()
            Toggle("Dividir automáticamente al abrir", isOn: $dividesOnOpen).toggleStyle(.checkbox)
        }
        .font(Theme.Fonts.body)
        .padding(16)
        .frame(width: 340)
        // Larger than the content, to cover the arrow too.
        .background(Theme.panel.padding(-80))
    }
}

private struct PasteSheet: View {
    let model: StudioModel

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pega la lista de canciones").font(Theme.Fonts.display)
            Text("Una por línea. Si llevan tiempo, como «3:45 Nombre», también se usan para cortar el audio.")
                .font(Theme.Fonts.body).foregroundStyle(Theme.secondary)
            TextEditor(text: $text)
                .font(.system(size: 13).monospacedDigit()).scrollContentBackground(.hidden).padding(8)
                .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.line))
            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }.buttonStyle(.app).keyboardShortcut(.cancelAction)
                Button("Aplicar") {
                    model.apply(tracklist: text)
                    dismiss()
                }
                .buttonStyle(.primary).keyboardShortcut(.defaultAction).disabled(text.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480, height: 380)
        .background(Theme.panel)
    }
}

// MARK: - Songs

private struct ClipTable: View {
    let model: StudioModel
    let add: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            TableHeader(model: model, add: add)
            Theme.line.frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(model.sources) { source in
                            let clips = model.settledList.clips(of: source.id)
                            if model.sources.count > 1, clips.count > 1 {
                                Text(source.name).font(Theme.Fonts.caption).foregroundStyle(Theme.secondary).lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6).padding(.leading, 8)
                            }
                            ForEach(Array(clips.enumerated()), id: \.element.id) { index, clip in
                                ClipRow(model: model, clip: clip, index: index, isSelected: clip.id == model.selection,
                                        status: model.queue.statuses[clip.id], isLocked: model.queue.isRunning)
                                    .equatable().id(clip.id)
                            }
                        }
                    }
                    .padding(6)
                }
                .onChange(of: model.selection) { _, id in if let id { proxy.scrollTo(id) } }
            }
        }
        .panel()
    }
}

private struct TableHeader: View {
    let model: StudioModel
    let add: () -> Void

    var body: some View {
        HStack {
            Text("Canciones").font(Theme.Fonts.title)
            Text("\(model.facts.songs)").font(Theme.Fonts.label).monospacedDigit().foregroundStyle(Theme.secondary)
            Spacer()
            Button("Agregar audio…", systemImage: "plus", action: add).buttonStyle(.app).labelStyle(AppLabelStyle())
            Button("Vaciar", action: model.clear).buttonStyle(.app).disabled(model.isBusy)
                .help("Cierra este trabajo y empieza otro. Lo que había queda guardado.")
        }
        .disabled(model.queue.isRunning)
        .padding(.horizontal, 10).padding(.vertical, 8)
    }
}

/// Compared by value, so that dragging the edge of one song does not work out the rows of the others.
private struct ClipRow: View, Equatable {
    let model: StudioModel
    let clip: Clip
    let index: Int
    let isSelected: Bool
    let status: ExportQueue.Status?
    let isLocked: Bool

    @State private var isHovered = false

    nonisolated static func == (a: ClipRow, b: ClipRow) -> Bool {
        a.clip == b.clip && a.index == b.index && a.isSelected == b.isSelected && a.status == b.status && a.isLocked == b.isLocked
    }

    var body: some View {
        HStack(spacing: 8) {
            Toggle("Guardar", isOn: Binding(get: { clip.included }, set: { value in model.edit { $0.update(clip.id) { $0.included = value } } }))
                .labelsHidden().toggleStyle(.checkbox).help("Incluir al guardar")
            RoundedRectangle(cornerRadius: 1.5).fill(clip.included ? Theme.clipColor(index) : Theme.tertiary).frame(width: 3, height: 20)
            Text("\(index + 1)").font(Theme.Fonts.label).monospacedDigit().foregroundStyle(Theme.secondary).frame(width: 22, alignment: .trailing)
            TextField("Escribe un nombre", text: Binding(
                get: { clip.name },
                set: { value in model.edit("name\(clip.id)") { $0.update(clip.id) { $0.name = value } } }))
                .textFieldStyle(.plain).font(Theme.Fonts.body)
            ExportStatusLabel(status: status)
            Text(Clock.text(clip.length)).font(Theme.Fonts.label).monospacedDigit().foregroundStyle(Theme.secondary)
            Button("Escuchar", systemImage: "play.fill") {
                model.select(clip.id, seek: true)
                model.player.play()
            }
            .buttonStyle(.quiet).labelStyle(AppLabelStyle(showsTitle: false)).help("Escuchar desde el inicio")
        }
        .padding(.leading, 8).padding(.trailing, 4).frame(height: 32)
        .background(isSelected ? Theme.accent.opacity(0.2) : isHovered ? Theme.raised.opacity(0.5) : .clear,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture {
            NSApp.keyWindow?.makeFirstResponder(nil)
            model.select(clip.id, seek: true)
        }
        .opacity(clip.included ? 1 : 0.55)
        .disabled(isLocked)
    }
}

private struct ExportStatusLabel: View {
    let status: ExportQueue.Status?

    var body: some View {
        switch status {
        case nil: EmptyView()
        case .waiting: Text("En espera").font(Theme.Fonts.caption).foregroundStyle(Theme.secondary)
        case .working: ProgressView().controlSize(.small)
        case .done(_, let note):
            Label(note, systemImage: "checkmark").font(Theme.Fonts.caption).foregroundStyle(Theme.accent).lineLimit(1).help("Exportada. \(note)")
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").font(Theme.Fonts.caption).foregroundStyle(Theme.coral).lineLimit(1).help(message)
        }
    }
}

// MARK: - Export

private struct NoticeBar: View {
    let model: StudioModel

    var body: some View {
        if let notice = model.notice {
            Notice(symbol: "info.circle", text: notice.text, isProblem: false) {
                ForEach(notice.actions, id: \.title) { action in
                    Button(action.title) { model.perform(action) }.buttonStyle(.app)
                }
                Button("Cerrar aviso", systemImage: "xmark", action: model.closeNotice)
                    .buttonStyle(.quiet).labelStyle(AppLabelStyle(showsTitle: false)).help("Cerrar aviso")
            }
            .disabled(model.queue.isRunning)
        }
    }
}

private struct ExportBar: View {
    let model: StudioModel
    let ffmpeg: FFmpeg?
    let home: HomeSettings

    @AppStorage("finishFormat") private var format = AudioFormat.wav

    var body: some View {
        HStack(spacing: 12) {
            if model.loading > 0 { ProgressView().controlSize(.small) }
            Text(model.queue.message ?? model.message ?? "Los originales no se modifican.")
                .font(Theme.Fonts.label).foregroundStyle(Theme.secondary).lineLimit(2)
            Spacer()
            SaveStatus(model: model)
            if !model.queue.savedFiles.isEmpty, !model.queue.isRunning {
                Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting(model.queue.savedFiles) }.buttonStyle(.app)
            }
            Segments(title: "Formato", selection: $format, options: AudioFormat.allCases.map { ($0, $0.label) })
                .help("WAV se guarda en 16 bits y 44.1 kHz, listo para la SPD-SX")
            if model.queue.isRunning {
                ProgressView().controlSize(.small)
                Button("Cancelar", action: model.queue.cancel).buttonStyle(.app)
            } else {
                Button("Exportar \(model.facts.included)", systemImage: "square.and.arrow.up") { export() }
                    .buttonStyle(.primary).labelStyle(AppLabelStyle())
                    .disabled(model.facts.included == 0 || ffmpeg == nil)
                    .help("Guarda las canciones marcadas en «Exportaciones» (⌘E)")
            }
        }
        .frame(height: 30)
        .onChange(of: model.wantsExport) { _, wants in
            guard wants else { return }
            model.wantsExport = false
            export()
        }
    }

    private func export() {
        guard let ffmpeg, model.facts.included > 0, !model.queue.isRunning else { return }
        Task { if let folder = await home.folder(.exports) { model.export(format: format, folder: folder, ffmpeg: ffmpeg) } }
    }
}
