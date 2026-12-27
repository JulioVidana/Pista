import PistaCore
import SwiftUI

/// What the studio shows with nothing open: a place to drop audio, and the work done before.
struct StartScreen: View {
    let model: StudioModel
    let ffmpeg: FFmpeg?
    let home: HomeSettings
    let add: () -> Void

    private var recents: RecentProjects { model.recents }
    private var hasRecents: Bool { !recents.items.isEmpty || !recents.unnamed.isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.huge) {
                dropArea
                MissingAudio(model: model, ffmpeg: ffmpeg)
                if let message = model.message { Notice(symbol: "info.circle", text: message, isProblem: false) { EmptyView() } }
                if hasRecents { recentWork }
            }
            .frame(maxWidth: 920)
            .padding(Theme.Space.huge)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        // Kept off the title bar, which would otherwise blur what is under it.
        .padding(.top, 1)
        .onAppear(perform: recents.refresh)
    }

    private var dropArea: some View {
        VStack(spacing: 14) {
            if model.loading > 0 {
                ProgressView().controlSize(.large).frame(height: 56)
                Text("Leyendo el audio…").font(Theme.Fonts.display)
                Text("La primera vez tarda unos segundos. Después se abre al instante.").foregroundStyle(Theme.secondary)
            } else {
                Mark().frame(width: 72, height: 56)
                Text("Suelta aquí un audio").font(Theme.Fonts.display)
                Text("Córtalo en canciones, ajusta dónde empieza y termina cada una\ny haz que todas suenen al mismo volumen.")
                    .multilineTextAlignment(.center).foregroundStyle(Theme.secondary)
                HStack(spacing: 8) {
                    Button("Abrir audio…", systemImage: "waveform", action: add).buttonStyle(.app(.primary, isLarge: true))
                    Button("Abrir proyecto…", systemImage: "folder") { if let ffmpeg { ProjectPanel.open(model, ffmpeg: ffmpeg, home: home) } }
                        .buttonStyle(.app(.normal, isLarge: true))
                }
                .labelStyle(AppLabelStyle()).disabled(ffmpeg == nil).padding(.top, 4)
            }
        }
        .font(Theme.Fonts.body)
        .frame(maxWidth: .infinity).frame(height: hasRecents ? 270 : 380)
        .background(Theme.panel.opacity(0.5), in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel).strokeBorder(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    }

    private var recentWork: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recientes").font(Theme.Fonts.title)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 12)], spacing: 12) {
                ForEach(recents.items) { item in
                    card(item.name, item.date, item.songs, item.wave, isUnnamed: false) { if let ffmpeg { model.openDocument(item.file, ffmpeg: ffmpeg) } }
                        .help(item.path)
                        .contextMenu {
                            Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.file]) }
                            Button("Quitar de Recientes") { recents.forget(item) }
                        }
                }
                ForEach(recents.unnamed) { entry in
                    let audio = entry.project.sources.first?.fileName ?? "Trabajo"
                    card((audio as NSString).deletingPathExtension, entry.date, entry.project.songCount, entry.project.wave, isUnnamed: true) {
                        if let ffmpeg { model.recover(entry, ffmpeg: ffmpeg) }
                    }
                    .help("Trabajo que quedó sin nombre")
                }
            }
        }
        .disabled(ffmpeg == nil || model.isBusy || model.loading > 0)
    }

    private func card(_ name: String, _ date: Date, _ songs: Int, _ wave: Data?, isUnnamed: Bool, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 10) {
                WaveThumbnail(wave: wave, color: isUnnamed ? Theme.tertiary : Theme.accent).frame(height: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(Theme.Fonts.title).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                    Text([isUnnamed ? "Sin nombre" : nil, songs == 1 ? "1 canción" : "\(songs) canciones", date.formatted(.relative(presentation: .named))]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(Theme.Fonts.caption).monospacedDigit().foregroundStyle(Theme.secondary).lineLimit(1)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(CardStyle())
    }
}

struct CardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .background(configuration.isPressed ? Theme.well : isHovered ? Theme.raised : Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel).strokeBorder(isHovered ? Color.white.opacity(0.18) : Theme.line))
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.panel))
                .onHover { isHovered = $0 }
        }
    }
}
