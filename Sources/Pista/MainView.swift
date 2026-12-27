import PistaCore
import SwiftUI

struct MainView: View {
    let store: DownloadStore
    @Bindable var studio: StudioModel
    let home: HomeSettings

    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    private var ffmpeg: FFmpeg? { store.tools.ffmpeg }

    var body: some View {
        Group {
            switch studio.section {
            case .download: ContentView(store: store, home: home, cut: cut, separate: separate)
            case .cut: StudioView(model: studio, ffmpeg: ffmpeg, home: home)
            case .separate: SeparateView(studio: studio, ffmpeg: ffmpeg, home: home)
            }
        }
        .frame(minWidth: 980, maxWidth: .infinity, minHeight: 720, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) { HomeProblem(home: home) }
        .background(Theme.window)
        .foregroundStyle(Theme.text)
        .toolbar { toolbar }
        .sheet(isPresented: $studio.showsShortcuts) { ShortcutsView() }
        .animation(reducesMotion ? nil : .easeOut(duration: 0.15), value: studio.section)
        .onChange(of: ffmpeg != nil, initial: true) { openSavedWork() }
        .onChange(of: studio.requested) { openSavedWork() }
        .onChange(of: studio.isBusy) { openSavedWork() }
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(placement: .navigation) { Wordmark().padding(.leading, 6) }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigation) { Wordmark().padding(.leading, 6) }
        }
        ToolbarItem(placement: .principal) {
            Picker("Sección", selection: $studio.section) {
                ForEach(Section.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                ProjectActions(model: studio, ffmpeg: { ffmpeg }, home: home)
            } label: {
                Label(studio.document?.deletingPathExtension().lastPathComponent ?? "Proyecto", systemImage: "folder")
            }
            .labelStyle(.titleAndIcon).help("Abrir, guardar o empezar un proyecto")
        }
    }

    /// The last session comes first, so that opening a project keeps it as the previous work.
    private func openSavedWork() {
        guard let ffmpeg else { return }
        studio.separate.ffmpeg = ffmpeg
        if studio.restore(ffmpeg: ffmpeg) { studio.section = studio.hasCuts || studio.separate.songs.isEmpty ? .cut : .separate }
        guard let file = studio.requested, !studio.isBusy else { return }
        studio.requested = nil
        studio.openDocument(file, ffmpeg: ffmpeg)
    }

    private func cut(_ files: [URL]) {
        guard let ffmpeg else { return }
        studio.add(files, ffmpeg: ffmpeg)
        studio.section = .cut
    }

    private func separate(_ file: URL) {
        guard let ffmpeg else { return }
        studio.separate.choose(file, ffmpeg: ffmpeg)
        studio.section = .separate
    }
}

/// Says why the folder cannot be used, until another one is chosen or it is back.
struct HomeProblem: View {
    let home: HomeSettings

    var body: some View {
        if let problem = home.problem {
            Notice(symbol: "externaldrive.badge.exclamationmark", text: problem) {
                Button("Elegir ubicación…") { home.downloads.isEmpty ? home.chooseHome() : home.chooseDownloads() }.buttonStyle(.app)
                Button("Cerrar", systemImage: "xmark") { home.problem = nil }.buttonStyle(.quiet).labelStyle(AppLabelStyle(showsTitle: false))
            }
            .padding([.horizontal, .top], Theme.Space.large)
        }
    }
}
