import AppKit
import PistaCore
import ImageIO
import SwiftUI

/// The downloads screen.
struct ContentView: View {
    let store: DownloadStore
    let home: HomeSettings
    let cut: ([URL]) -> Void
    let separate: (URL) -> Void

    @AppStorage("format") private var format = AudioFormat.m4a
    @AppStorage("cookies") private var cookies = CookieBrowser.none
    @State private var wholePlaylist = false
    @State private var text = ""
    @State private var notice: String?
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(spacing: Theme.Space.large) {
            VStack(alignment: .leading, spacing: 14) {
                linkField
                options
                if let notice { Label(notice, systemImage: "exclamationmark.triangle.fill").font(Theme.Fonts.label).foregroundStyle(Theme.coral) }
            }
            .padding(16)
            .panel()
            toolStatus
            downloads
        }
        .padding(Theme.Space.large)
        .dropDestination(for: String.self) { dropped, _ in start(dropped.joined(separator: "\n")) }
        .onAppear { isTyping = true }
    }

    private var linkField: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "link").foregroundStyle(Theme.secondary)
                TextField("Pega aquí uno o varios enlaces", text: $text)
                    .font(.system(size: 15)).focused($isTyping).onSubmit(downloadTypedLinks)
                if !text.isEmpty {
                    Button("Borrar", systemImage: "xmark.circle.fill") { text = "" }
                        .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(Theme.secondary)
                }
            }
            .padding(.horizontal, 4)
            .fieldBox(isFocused: isTyping, height: 38)
            // With an empty field, the clipboard is the likely source.
            Button(text.isEmpty ? "Pegar y descargar" : "Descargar", systemImage: text.isEmpty ? "doc.on.clipboard" : "arrow.down") {
                if text.isEmpty { start(NSPasteboard.general.string(forType: .string) ?? "") } else { downloadTypedLinks() }
            }
            .labelStyle(AppLabelStyle()).buttonStyle(.app(.primary, isLarge: true)).frame(height: 38)
        }
    }

    private var options: some View {
        HStack(spacing: 16) {
            Segments(title: "Formato", selection: $format, options: AudioFormat.allCases.map { ($0, $0.label) })
                .help("M4A guarda el audio original del sitio, sin recodificar, cuando se puede")
            Toggle("Lista completa", isOn: $wholePlaylist).toggleStyle(.checkbox).font(Theme.Fonts.label)
                .help("Si el enlace es de una lista, descarga todos sus elementos")
            Spacer()
            Text("Guardar en").font(Theme.Fonts.label).foregroundStyle(Theme.secondary)
            Menu {
                Button("Elegir otra carpeta…", action: home.chooseDownloads)
                if !home.downloads.isEmpty { Button("Usar la carpeta general", action: home.useHomeForDownloads) }
            } label: {
                Label(home.downloadsFolder.lastPathComponent, systemImage: "folder").labelStyle(AppLabelStyle())
            }
            .menuStyle(.button).buttonStyle(.app).fixedSize().help(home.downloadsFolder.path)
        }
    }

    @ViewBuilder private var toolStatus: some View {
        switch store.tools.state {
        case .ready: EmptyView()
        case .working(let message):
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("\(message) Solo se hace la primera vez.").font(Theme.Fonts.label)
                Spacer()
            }
            .padding(12).panel()
        case .failed(let message):
            Notice(symbol: "exclamationmark.triangle.fill", text: message) {
                Button("Reintentar") { Task { await store.prepare() } }.buttonStyle(.app)
            }
        }
    }

    @ViewBuilder private var downloads: some View {
        if store.items.isEmpty {
            VStack(spacing: 12) {
                Mark(color: Theme.tertiary).frame(width: 60, height: 46)
                Text("Pega un enlace para empezar").font(Theme.Fonts.display)
                Text("Sirve casi cualquier página con video. También puedes arrastrar el enlace a esta ventana.")
                    .font(Theme.Fonts.body).foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                HStack {
                    Text("Descargas").font(Theme.Fonts.title)
                    Text("\(store.items.count)").font(Theme.Fonts.label).monospacedDigit().foregroundStyle(Theme.secondary)
                    Spacer()
                    Button("Limpiar terminadas", action: store.clearFinished).buttonStyle(.app)
                        .disabled(!store.items.contains(where: \.isFinished)).help("Las quita de la lista. Los archivos se quedan.")
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                Theme.line.frame(height: 1)
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(store.items) { item in
                            DownloadRow(item: item, cancel: { store.cancel(item) }, retry: { store.retry(item, cookies: cookies) }, cut: cut, separate: separate)
                        }
                    }
                    .padding(6)
                }
            }
            .panel()
        }
    }

    private func downloadTypedLinks() {
        if start(text) { text = "" }
    }

    @discardableResult
    private func start(_ source: String) -> Bool {
        let links = LinkExtractor.links(in: source)
        notice = links.isEmpty ? "No encontré ningún enlace en ese texto." : nil
        guard !links.isEmpty else { return false }
        Task {
            guard let folder = await home.folder(.downloads) else {
                // The links go back to the field, so that they are not lost.
                text = links.map(\.absoluteString).joined(separator: " ")
                return
            }
            store.add(links, format: format, wholePlaylist: wholePlaylist, cookies: cookies, folder: folder)
        }
        return true
    }
}

struct DownloadRow: View {
    let item: DownloadItem
    let cancel: () -> Void
    let retry: () -> Void
    let cut: ([URL]) -> Void
    let separate: (URL) -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            Picture(url: item.picture).frame(width: 80, height: 45)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(Theme.Fonts.title).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    state
                    Text(facts).font(Theme.Fonts.caption).monospacedDigit().foregroundStyle(Theme.secondary).lineLimit(1)
                }
                if item.isActive { ProgressLine(fraction: fraction) }
                if case .failed(let message) = item.status {
                    Text(message).font(Theme.Fonts.caption).foregroundStyle(Theme.text).lineLimit(3).textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            actions
        }
        .padding(8)
        .background(isHovered ? Theme.raised.opacity(0.4) : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }

    private var fraction: Double? {
        if case .downloading(let fraction) = item.status { return fraction }
        return nil
    }

    private var facts: String {
        [item.site, item.duration, item.request.format.label, item.detail.isEmpty ? nil : item.detail].compactMap { $0 }.joined(separator: " · ")
    }

    private var state: some View {
        let (text, symbol, color): (String, String, Color) = switch item.status {
        case .waiting: ("En espera", "clock", Theme.secondary)
        case .reading: ("Leyendo la página", "ellipsis", Theme.accent)
        case .downloading: ("Descargando", "arrow.down", Theme.accent)
        case .converting: ("Convirtiendo", "waveform", Theme.accent)
        case .done: ("Lista", "checkmark", Theme.accent)
        case .failed: ("Falló", "exclamationmark.triangle.fill", Theme.coral)
        case .cancelled: ("Cancelada", "xmark", Theme.secondary)
        }
        return Label(text, systemImage: symbol).font(Theme.Fonts.caption.weight(.semibold)).foregroundStyle(color).lineLimit(1).fixedSize()
    }

    @ViewBuilder private var actions: some View {
        switch item.status {
        case .done:
            Button("Reproducir", systemImage: "play.fill") { item.files.first.map { _ = NSWorkspace.shared.open($0) } }
                .buttonStyle(.quiet).labelStyle(AppLabelStyle(showsTitle: false)).help("Reproducir")
            Button("Mostrar en Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting(item.files) }
                .buttonStyle(.quiet).labelStyle(AppLabelStyle(showsTitle: false)).help("Mostrar en Finder")
            Button("Cortar", systemImage: "scissors") { cut(item.files) }
                .buttonStyle(.app).labelStyle(AppLabelStyle()).help("Dividir, nombrar y emparejar las canciones")
            Button("Separar", systemImage: "square.3.layers.3d") { item.files.first.map(separate) }
                .buttonStyle(.app).labelStyle(AppLabelStyle()).help("Separar en voz, batería, bajo y lo demás")
        case .failed, .cancelled: Button("Reintentar", action: retry).buttonStyle(.app)
        default: Button("Cancelar", action: cancel).buttonStyle(.app)
        }
    }
}

/// Thin line that fills up. Without a known amount it stays dim, instead of moving without end.
private struct ProgressLine: View {
    let fraction: Double?

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(Theme.well)
            Capsule().fill(Theme.accent.opacity(fraction == nil ? 0.35 : 1)).frame(width: geometry.size.width * (fraction ?? 1))
        }
        .frame(height: 3)
        .accessibilityElement()
        .accessibilityLabel("Avance")
        .accessibilityValue(fraction.map { "\(Int($0 * 100)) por ciento" } ?? "en proceso")
    }
}

/// Picture of the video, read small so that it takes little memory.
private struct Picture: View {
    let url: URL?
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Theme.well
            if let image {
                Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill)
            } else {
                Mark(color: Theme.tertiary).frame(width: 30, height: 22)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.line))
        .task(id: url) { image = if let url { await Self.load(url) } else { nil } }
        .accessibilityHidden(true)
    }

    private nonisolated static func load(_ url: URL) async -> CGImage? {
        guard let (data, _) = try? await URLSession.shared.data(from: url), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 240, kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
