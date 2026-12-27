import AppKit
import PistaCore
import SwiftUI

/// The section that takes a song apart: choose it, separate it and mix what comes out.
struct SeparateView: View {
    let studio: StudioModel
    let ffmpeg: FFmpeg?
    let home: HomeSettings

    @State private var keyMonitor: Any?

    private var model: SeparateModel { studio.separate }

    var body: some View {
        Group {
            if model.song != nil {
                VStack(spacing: 10) {
                    SongBar(model: model, add: add)
                    if let stems = model.stems {
                        MixerTransport(model: model)
                        StemMixer(model: model, stems: stems)
                        MixerFooter(studio: studio, home: home)
                    } else if let job = model.job, job.song == model.current {
                        SeparationProgress(model: model, job: job)
                    } else if model.isLoading {
                        ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        SeparationSetup(model: model, isReady: ffmpeg != nil)
                    }
                }
                .padding(Theme.Space.large)
            } else {
                SeparateStart(studio: studio, isReady: ffmpeg != nil, add: add)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dropDestination(for: URL.self) { files, _ in open(files.filter(\.isFileURL)) }
        .onAppear {
            startKeys()
            DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }
        }
        .onDisappear(perform: stopKeys)
    }

    private func add() {
        guard let ffmpeg, let file = AudioPicker.choose(multiple: false).first else { return }
        model.choose(file, ffmpeg: ffmpeg)
    }

    private func open(_ files: [URL]) -> Bool {
        guard let ffmpeg, let file = files.first else { return false }
        if file.isProject { studio.openDocument(file, ffmpeg: ffmpeg) } else { model.choose(file, ffmpeg: ffmpeg) }
        return true
    }

    /// Plain keys work only while no text is being written.
    private func startKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let window = event.window, window.isMainWindow, window.attachedSheet == nil,
                  !(window.firstResponder is NSTextView), !FineSlider.hasFocus,
                  event.modifierFlags.isDisjoint(with: [.command, .control, .option]), model.stems != nil else { return event }
            let player = model.player
            let step = event.modifierFlags.contains(.shift) ? 1.0 : 0.1
            switch event.keyCode {
            case 49: player.toggle() // space
            case 123: player.seek(to: player.time - step) // left
            case 124: player.seek(to: player.time + step) // right
            default:
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "x": player.hearsOriginal.toggle()
                case "c": player.loops.toggle()
                case let key? where key.count == 1 && ("1"..."6").contains(key): model.toggleSolo(Int(key)! - 1)
                default: return event
                }
            }
            return nil
        }
    }

    private func stopKeys() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        model.player.pause()
    }
}

// MARK: - Choosing

private struct SeparateStart: View {
    let studio: StudioModel
    let isReady: Bool
    let add: () -> Void

    private var model: SeparateModel { studio.separate }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.huge) {
                VStack(spacing: 14) {
                    LaneMark().frame(width: 84, height: 56)
                    Text(model.isLoading ? "Leyendo el audio…" : "Suelta aquí una canción").font(Theme.Fonts.display)
                    Text("Sepárala en voz, batería, bajo y lo demás.\nTodo se hace en tu Mac: el audio no sale de aquí.")
                        .font(Theme.Fonts.body).multilineTextAlignment(.center).foregroundStyle(Theme.secondary)
                    Button("Abrir audio…", systemImage: "waveform", action: add)
                        .buttonStyle(.app(.primary, isLarge: true)).labelStyle(AppLabelStyle()).disabled(!isReady || model.isLoading).padding(.top, 4)
                }
                .frame(maxWidth: .infinity).frame(height: 300)
                .background(Theme.panel.opacity(0.5), in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel).strokeBorder(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                if let message = model.message { Notice(symbol: "info.circle", text: message, isProblem: false) { EmptyView() } }
                if !model.songs.isEmpty {
                    list("Ya elegidas") {
                        ForEach(model.songs) { song in row(song.name, song.length, "slider.horizontal.3") { model.show(song.id) } }
                    }
                }
                if !studio.settledList.clips.isEmpty {
                    list("De Cortar") {
                        ForEach(Array(studio.settledList.clips.enumerated()), id: \.element.id) { index, clip in
                            row(clip.name.isEmpty ? "Canción \(index + 1)" : clip.name, clip.length, "scissors") { studio.separateClip(clip.id) }
                        }
                    }
                }
            }
            .frame(maxWidth: 920)
            .padding(Theme.Space.huge)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .padding(.top, 1)
    }

    private func list(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.Fonts.title)
            VStack(spacing: 2, content: rows).padding(6).panel()
        }
    }

    private func row(_ name: String, _ length: Double, _ symbol: String, choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 18)
                Text(name).font(Theme.Fonts.body).lineLimit(1)
                Spacer()
                Text(Clock.text(length)).font(Theme.Fonts.label).monospacedDigit().foregroundStyle(Theme.secondary)
                Image(systemName: "chevron.right").font(Theme.Fonts.caption).foregroundStyle(Theme.tertiary)
            }
            .padding(.horizontal, 10).frame(height: 32).contentShape(Rectangle())
        }
        .buttonStyle(RowStyle())
    }
}

private struct RowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .background(configuration.isPressed ? Theme.well : isHovered ? Theme.raised.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                .onHover { isHovered = $0 }
        }
    }
}

/// The sign of the app, pulled apart into lanes.
private struct LaneMark: View {
    var body: some View {
        VStack(spacing: 5) {
            ForEach(Array([Lane.vocals, .drums, .bass, .other].enumerated()), id: \.offset) { index, lane in
                HStack(spacing: 4) {
                    ForEach(0..<9, id: \.self) { bar in
                        Capsule().fill(Theme.color(lane)).frame(width: 5, height: [4, 7, 11, 6, 9, 5, 11, 8, 4][(bar + index * 2) % 9])
                    }
                }
                .frame(height: 11)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The song on screen and the others of the project.
private struct SongBar: View {
    let model: SeparateModel
    let add: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(model.songs) { song in
                    Button { model.show(song.id) } label: {
                        if song.id == model.current { Label(song.name, systemImage: "checkmark") } else { Text(song.name) }
                    }
                }
                Divider()
                Button("Elegir otra canción…", action: model.startAnother)
                if let song = model.song { Button("Quitar «\(song.name)» de la lista") { model.remove(song.id) }.disabled(model.job?.song == song.id) }
            } label: {
                Label(model.song?.name ?? "", systemImage: "music.note").labelStyle(AppLabelStyle()).frame(maxWidth: 380, alignment: .leading)
            }
            .menuStyle(.button).buttonStyle(.app).fixedSize().help("Cambiar de canción")
            Text(model.song.map { Clock.text($0.length) } ?? "").font(Theme.Fonts.label).monospacedDigit().foregroundStyle(Theme.secondary)
            Spacer()
            if let job = model.job, job.song != model.current {
                ProgressView(value: job.fraction).frame(width: 90)
                Text("Separando otra canción").font(Theme.Fonts.label).foregroundStyle(Theme.secondary)
                Button("Cancelar", action: model.cancel).buttonStyle(.app)
            }
            if model.stems != nil {
                Segments(title: "Pistas", selection: Binding(get: { model.song?.mode ?? .four }, set: model.setMode), options: SeparationMode.allCases.map { ($0, $0.title) })
                    .disabled(model.isExporting)
            }
            Button("Separar otra", systemImage: "plus", action: model.startAnother).buttonStyle(.app).labelStyle(AppLabelStyle())
        }
        .frame(height: 28)
    }
}

/// Before separating: into what, how long it takes and what has to be downloaded.
private struct SeparationSetup: View {
    let model: SeparateModel
    let isReady: Bool

    private var mode: SeparationMode { model.song?.mode ?? .four }
    private var isMissing: Bool { !model.models.has(mode.model) }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Text("¿En cuántas pistas la separo?").font(Theme.Fonts.display)
                HStack(spacing: 12) { ForEach(SeparationMode.allCases, content: card) }
                if isMissing { download }
                if let message = model.message { Notice(symbol: "info.circle", text: message, isProblem: false) { EmptyView() } }
                VStack(spacing: 8) {
                    Button(isMissing ? "Descargar y separar" : "Separar", systemImage: "square.3.layers.3d", action: model.separate)
                        .buttonStyle(.app(.primary, isLarge: true)).labelStyle(AppLabelStyle()).disabled(!isReady || model.job != nil)
                    if let song = model.song {
                        Text(model.job != nil ? "Espera a que termine la otra canción." : "\(isMissing ? "Después de la descarga tarda" : "Tarda") \(SeparationProgress.time(model.estimate(song))) en esta Mac, y puedes seguir usando la app.")
                            .font(Theme.Fonts.label).foregroundStyle(Theme.secondary)
                    }
                }
            }
            .frame(maxWidth: 760)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .panel()
    }

    private func card(_ option: SeparationMode) -> some View {
        let isSelected = option == mode
        return Button { model.setMode(option) } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(option.title).font(Theme.Fonts.title)
                    if option == .six {
                        Text("Experimental").font(Theme.Fonts.caption).foregroundStyle(Theme.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 1).overlay(Capsule().strokeBorder(Theme.line))
                    }
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(option.lanes, id: \.self) { lane in
                        HStack(spacing: 7) {
                            RoundedRectangle(cornerRadius: 1.5).fill(Theme.color(lane)).frame(width: 12, height: 5)
                            Text(lane.name).font(Theme.Fonts.label).foregroundStyle(Theme.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
                Text(note(option)).font(Theme.Fonts.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.leading)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading).frame(height: 220)
            .background(isSelected ? Theme.accent.opacity(0.14) : Theme.raised.opacity(0.4), in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel).strokeBorder(isSelected ? Theme.accent : Theme.line, lineWidth: isSelected ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.panel))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func note(_ option: SeparationMode) -> String {
        switch option {
        case .voice: "Para cantar o tocar encima."
        case .four: "La que mejor separa la batería."
        case .six: "Guitarra y piano salen peor, sobre todo el piano."
        }
    }

    private var download: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.down.circle").foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text("Hace falta descargar el modelo una sola vez: \(ByteCountFormatter.string(fromByteCount: mode.model.size, countStyle: .file)).").font(Theme.Fonts.label)
                HStack(spacing: 4) {
                    Text("Su autor lo ofrece solo para fines científicos.").foregroundStyle(Theme.secondary)
                    Link("Leer más", destination: Credits.weightsNotice).foregroundStyle(Theme.accent)
                }
                .font(Theme.Fonts.caption)
            }
            Spacer(minLength: 0)
        }
        .padding(12).background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
    }
}

struct SeparationProgress: View {
    let model: SeparateModel
    let job: SeparateModel.Job

    var body: some View {
        VStack(spacing: 16) {
            LaneMark().frame(width: 84, height: 56)
            Text(title).font(Theme.Fonts.display)
            ProgressView(value: job.step == .finishing ? 1 : job.fraction).frame(width: 360)
            Text(detail).font(Theme.Fonts.body).monospacedDigit().foregroundStyle(Theme.secondary)
            Button("Cancelar", action: model.cancel).buttonStyle(.app).padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panel()
    }

    private var title: String {
        switch job.step {
        case .downloading: "Descargando el modelo"
        case .reading: "Leyendo la canción"
        case .separating: "Separando las pistas"
        case .finishing: "Terminando"
        }
    }

    private var detail: String {
        let percent = "\(Int(job.fraction * 100)) %"
        return switch job.step {
        case .downloading: "\(percent) · solo la primera vez"
        case .separating: job.remaining.map { "\(percent) · faltan \(Self.time($0))" } ?? percent
        case .reading, .finishing: "Un momento…"
        }
    }

    static func time(_ seconds: Double) -> String {
        seconds < 50 ? "unos \(max(5, Int((seconds / 5).rounded(.up)) * 5)) segundos" : seconds < 90 ? "un minuto" : "unos \(Int((seconds / 60).rounded(.up))) minutos"
    }
}
