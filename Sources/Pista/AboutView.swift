import AppKit
import SwiftUI

/// The name with its sign.
struct Wordmark: View {
    var size: CGFloat = 13

    var body: some View {
        HStack(spacing: size * 0.55) {
            Mark().frame(width: size * 1.45, height: size * 1.1)
            Text("Pista").fontWeight(.semibold).font(.system(size: size)).foregroundStyle(Theme.text)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pista")
    }
}

struct Credits {
    /// Where the author of Demucs says what the models may be used for.
    static let weightsNotice = URL(string: "https://github.com/facebookresearch/demucs/issues/327#issuecomment-1134828611")!

    let name: String
    let use: String
    let licence: String
    let url: String

    static let all = [
        Credits(name: "yt-dlp", use: "Descarga de los sitios", licence: "Unlicense", url: "https://github.com/yt-dlp/yt-dlp"),
        Credits(name: "FFmpeg", use: "Lectura, sonido y formatos", licence: "GPL y otras", url: "https://ffmpeg.org/legal.html"),
        Credits(name: "Deno", use: "Compatibilidad con YouTube", licence: "MIT", url: "https://github.com/denoland/deno"),
        Credits(name: "Demucs", use: "Separación de pistas", licence: "MIT", url: "https://github.com/adefossez/demucs"),
        Credits(name: "MLX", use: "Cálculo en la tarjeta gráfica", licence: "MIT", url: "https://github.com/ml-explore/mlx-swift"),
    ]
}

struct AboutView: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        return "Versión \(info?["CFBundleShortVersionString"] as? String ?? "–") (\(info?["CFBundleVersion"] as? String ?? "–"))"
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityHidden(true)
            VStack(spacing: 6) {
                Wordmark(size: 20)
                Text(version).font(Theme.Fonts.label).monospacedDigit().foregroundStyle(Theme.secondary)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Funciona gracias a").font(Theme.Fonts.title)
                ForEach(Credits.all, id: \.name) { credit in
                    HStack(alignment: .firstTextBaseline) {
                        Link(credit.name, destination: URL(string: credit.url)!).font(Theme.Fonts.label.weight(.semibold)).foregroundStyle(Theme.accent)
                            .frame(width: 60, alignment: .leading)
                        Text(credit.use).foregroundStyle(Theme.text)
                        Spacer()
                        Text(credit.licence).foregroundStyle(Theme.secondary)
                    }
                    .font(Theme.Fonts.label)
                }
            }
            .padding(14).panel()
            VStack(spacing: 8) {
                Text("La app baja yt-dlp, FFmpeg y Deno de sus sitios y comprueba que lleguen intactos. Úsala con contenido que tengas derecho a descargar.")
                Text("Los modelos entrenados de Demucs no vienen con la app ni están cubiertos por su licencia MIT: su autor los ofrece solo para fines científicos.")
                Link("Lo que dice su autor", destination: Credits.weightsNotice).foregroundStyle(Theme.accent)
            }
                .font(Theme.Fonts.caption).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(width: 400)
        .fixedSize()
        .background(Theme.window)
        .preferredColorScheme(.dark)
    }
}

struct ShortcutsView: View {
    @Environment(\.dismiss) private var dismiss

    private static let groups: [(String, [(String, String)])] = [
        ("Escuchar", [("Espacio", "Reproducir o pausar"), ("X", "Original o resultado"), ("C", "Repetir la canción"), ("← →", "Mover la línea 0.1 s"), ("⇧← ⇧→", "Mover la línea 1 s")]),
        ("Cortar", [("B", "Tijeras"), ("S", "Dividir en la línea"), ("Doble clic", "Dividir ahí mismo"), ("⌘J", "Unir con la anterior"), ("⌫", "Quitar la canción"), ("⌥ y arrastrar", "Separar dos canciones"), ("⌘Z  ⇧⌘Z", "Deshacer y rehacer")]),
        ("Separar", [("X", "Mezcla u original"), ("C", "Repetir"), ("1 a 6", "Solo de esa pista"), ("Arrastrar en los tiempos", "Elegir qué se repite")]),
        ("Ver", [("⌘+  ⌘−", "Acercar y alejar"), ("⌘0", "Ver todo"), ("Z", "Ver la canción elegida"), ("⌘ y desplazar", "Acercar en el puntero"), ("⌘1  ⌘2  ⌘3", "Descargar, Cortar y Separar")]),
        ("Proyecto", [("⌘N", "Nuevo"), ("⌘O", "Abrir proyecto"), ("⇧⌘O", "Agregar audio"), ("⌘S", "Guardar"), ("⌘E", "Exportar")]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Atajos de teclado").font(Theme.Fonts.display)
                Spacer()
                Button("Listo") { dismiss() }.buttonStyle(.primary).keyboardShortcut(.defaultAction)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 28, alignment: .top), GridItem(.flexible(), alignment: .top)], alignment: .leading, spacing: 20) {
                ForEach(Self.groups, id: \.0) { title, keys in
                    VStack(alignment: .leading, spacing: 7) {
                        Text(title).font(Theme.Fonts.title).foregroundStyle(Theme.accent)
                        ForEach(keys, id: \.0) { key, action in
                            HStack {
                                Text(action).font(Theme.Fonts.label)
                                Spacer()
                                Text(key).font(Theme.Fonts.label.weight(.medium)).padding(.horizontal, 7).frame(minWidth: 26, minHeight: 20)
                                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 4))
                            }
                        }
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 620)
        .background(Theme.panel)
        .onExitCommand { dismiss() }
    }
}
