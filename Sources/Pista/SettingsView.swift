import PistaCore
import SwiftUI

struct SettingsView: View {
    let tools: ToolManager
    let home: HomeSettings
    let separate: SeparateModel
    @AppStorage(StudioModel.dividesOnOpenKey) private var dividesOnOpen = true
    @AppStorage("cookies") private var cookies = CookieBrowser.none

    @AppStorage(SeparateModel.limitKey) private var limit = SeparateModel.defaultLimit
    @State private var used = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.large) {
            section("Carpeta de trabajo", "Aquí van tus descargas, proyectos y exportaciones. Si la cambias, lo que ya tienes se queda donde está.") {
                path(home.home.url)
                HStack(spacing: 8) {
                    Button("Mostrar en Finder", action: home.showInFinder)
                    Button("Elegir otra ubicación…", action: home.chooseHome)
                    if home.home.isChosen { Button("Volver a Documentos", action: home.useDefaultHome) }
                }
                if !home.downloads.isEmpty {
                    Text("Las descargas van a otra carpeta que elegiste:").font(Theme.Fonts.label).foregroundStyle(Theme.secondary).padding(.top, 4)
                    path(home.downloadsFolder)
                    Button("Guardarlas también aquí", action: home.useHomeForDownloads)
                }
                if let problem = home.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").font(Theme.Fonts.label).foregroundStyle(Theme.coral)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            section("Al abrir un audio", "Busca las canciones en los audios de más de 7 minutos, o usa los capítulos del video.") {
                Toggle("Dividir automáticamente al abrir", isOn: $dividesOnOpen).toggleStyle(.checkbox).font(Theme.Fonts.body)
            }
            section("Separar pistas", "Las pistas separadas se guardan para abrirlas al instante. Al pasar del límite se borran las más antiguas, nunca las del proyecto abierto. Se pueden volver a hacer.") {
                HStack(spacing: 8) {
                    Text("Pistas guardadas: \(Self.size(used))").font(Theme.Fonts.body)
                    Spacer()
                    Picker("Límite", selection: $limit) { ForEach([2, 5, 10, 20], id: \.self) { Text("Hasta \($0) GB").tag($0) } }.labelsHidden().fixedSize()
                    Button("Borrar") { Task { await separate.removeStems(); used = await separate.usedSpace() } }.disabled(used == 0 || separate.isWorking)
                }
                ForEach(SeparationModel.all) { model in
                    HStack {
                        Text("Modelo de \(model.stems.count) pistas").font(Theme.Fonts.body)
                        Text(separate.models.has(model) ? Self.size(Int(model.size)) : "Sin descargar").font(Theme.Fonts.label).foregroundStyle(Theme.secondary)
                        Spacer()
                        Button("Borrar") { separate.models.remove(model) }.disabled(!separate.models.has(model) || separate.isWorking)
                    }
                }
            }
            .task { used = await separate.usedSpace() }
            .onChange(of: limit) { separate.applyLimit() }
            section("Sitios que piden iniciar sesión", "macOS puede pedirte permiso para leer las cookies. Con Safari hay que dar a la app Acceso total al disco.") {
                HStack {
                    Text("Usar la sesión de").font(Theme.Fonts.body)
                    Spacer()
                    Picker("Usar la sesión de", selection: $cookies) {
                        ForEach(CookieBrowser.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            section("Motor de descarga", "La app busca una versión nueva de yt-dlp una vez al día, al abrirse.") {
                HStack(spacing: 10) {
                    Button("Buscar actualización") { Task { await tools.updateYtDlp() } }.disabled(tools.isUpdating || tools.state != .ready)
                    if tools.isUpdating { ProgressView().controlSize(.small) }
                    if let message = tools.updateMessage { Text(message).font(Theme.Fonts.label).foregroundStyle(Theme.secondary) }
                }
            }
        }
        .buttonStyle(.app)
        .padding(20)
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.window)
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
    }

    private static func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }

    private func path(_ url: URL) -> some View {
        Text((url.path as NSString).abbreviatingWithTildeInPath)
            .font(Theme.Fonts.label).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
    }

    private func section(_ title: String, _ note: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.Fonts.title)
            content()
            Text(note).font(Theme.Fonts.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel()
    }
}
