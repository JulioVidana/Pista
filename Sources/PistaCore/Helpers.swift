import Foundation

extension URL {
    /// True for a file, not a link or a folder, somewhere inside `folder`.
    public func isRegularFile(in folder: URL) -> Bool {
        let (file, folder) = (resolvingSymlinksInPath().standardizedFileURL, folder.resolvingSymlinksInPath().standardizedFileURL)
        return file.path.hasPrefix(folder.path + "/") && (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }
}

public enum LinkExtractor {
    /// Every distinct web link in a piece of text, in order.
    public static func links(in text: String) -> [URL] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        var seen = Set<URL>()
        return detector
            .matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap(\.url)
            .filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") && seen.insert($0).inserted }
    }
}

public enum FileNaming {
    /// A name typed by the user, made safe to use as a file name.
    public static func fileName(_ name: String, fallback: String) -> String {
        let clean = name
            .components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        let visible = String(clean.drop { $0 == "." }.prefix(120))
        return visible.isEmpty ? fallback : visible
    }

    /// `name.ext`, or `name 2.ext`, `name 3.ext`… when that name is taken.
    public static func freeDestination(for fileName: String, in folder: URL) -> URL {
        let original = folder.appendingPathComponent(fileName)
        let ext = original.pathExtension
        let base = original.deletingPathExtension().lastPathComponent
        var candidate = original
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = "\(base) \(number)"
            candidate = folder.appendingPathComponent(ext.isEmpty ? name : "\(name).\(ext)")
            number += 1
        }
        return candidate
    }
}

public enum Checksums {
    /// Finds the hash of `file` in `sha256sum` output ("<hash>  <name>" per line).
    public static func sha256(of file: String, in listing: String) -> String? {
        for line in listing.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2, parts[0].count == 64 else { continue }
            let name = parts[1].hasPrefix("*") ? parts[1].dropFirst() : parts[1]
            if name == file { return parts[0].lowercased() }
        }
        return nil
    }
}

public enum FriendlyError {
    /// Explains the usual yt-dlp errors in Spanish; anything else is shown as it came.
    public static func message(for raw: String) -> String {
        let text = raw.lowercased()
        let known: [(String, String)] = [
            ("drm", "Este contenido está protegido con DRM y no se puede descargar."),
            ("unsupported url", "No encontré ningún video o audio en esta página."),
            ("no video formats found", "No encontré ningún video o audio en esta página."),
            ("not a bot", "El sitio pide iniciar sesión. Elige tu navegador en Ajustes > Cookies e inténtalo de nuevo."),
            ("sign in", "El sitio pide iniciar sesión. Elige tu navegador en Ajustes > Cookies e inténtalo de nuevo."),
            ("login required", "El sitio pide iniciar sesión. Elige tu navegador en Ajustes > Cookies e inténtalo de nuevo."),
            ("private video", "El video es privado."),
            ("video unavailable", "El video ya no está disponible."),
            ("http error 404", "La página no existe (error 404)."),
            ("http error 403", "El sitio rechazó la descarga (error 403). Busca una actualización en Ajustes e inténtalo de nuevo."),
            ("failed to resolve", "No hay conexión con el sitio. Revisa el enlace y tu internet."),
        ]
        return known.first { text.contains($0.0) }?.1 ?? raw
    }
}
