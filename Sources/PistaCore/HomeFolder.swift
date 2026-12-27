import Foundation

/// The one place where downloads, projects and exports go. Nothing is created until it is needed.
public struct HomeFolder: Equatable, Sendable {
    public static let name = "Pista"
    /// Until 1.5 the app had another name. Whoever has that folder goes on using it.
    public static let oldName = "Descarga Audio"

    public enum Section: String, CaseIterable, Sendable {
        case downloads = "Descargas"
        case projects = "Proyectos"
        case exports = "Exportaciones"
    }

    public enum Problem: LocalizedError, Equatable {
        case missing(String)
        case notWritable(String)
        case notAllowed(String)

        public var errorDescription: String? {
            switch self {
            case .missing(let path): "No encuentro la carpeta «\(path)». Si está en un disco externo, conéctalo, o elige otra ubicación."
            case .notWritable(let path): "No se puede escribir en «\(path)». Elige otra ubicación."
            case .notAllowed(let path): "macOS no dio permiso para usar «\(path)». Dalo en Ajustes del Sistema › Privacidad y seguridad › Archivos y carpetas, o elige otra ubicación."
            }
        }
    }

    public let url: URL
    /// A chosen folder already existed, so when it is gone it must not be made again somewhere it does not belong.
    public let isChosen: Bool

    /// `chosen` is empty to use the default, inside `documents`.
    public init(chosen: String, documents: URL, keepsOldName: Bool = false) {
        isChosen = !chosen.isEmpty
        url = isChosen ? URL(fileURLWithPath: chosen, isDirectory: true) : documents.appendingPathComponent(keepsOldName ? Self.oldName : Self.name, isDirectory: true)
    }

    public func path(of section: Section) -> URL { url.appendingPathComponent(section.rawValue, isDirectory: true) }

    /// The folder of a section, created if needed. The first time, macOS may ask for permission and this waits for the answer.
    public func prepare(_ section: Section) throws -> URL {
        if isChosen { try Self.check(url) }
        let folder = path(of: section)
        try Self.create(folder)
        return folder
    }

    /// The folder to use when the user picks `folder`: itself when it is already a home, or a new one inside it.
    public static func adopt(_ folder: URL) throws -> URL {
        let isHome = [name, oldName].contains(folder.lastPathComponent) || Section.allCases.contains {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.rawValue).path)
        }
        let home = isHome ? folder : folder.appendingPathComponent(name, isDirectory: true)
        try create(home)
        return home
    }

    /// Throws when `folder` is not there or cannot be written.
    public static func check(_ folder: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw Problem.missing(folder.path)
        }
        guard FileManager.default.isWritableFile(atPath: folder.path) else { throw Problem.notWritable(folder.path) }
    }

    private static func create(_ folder: URL) throws {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw problem(error, folder)
        }
        try check(folder)
    }

    /// Privacy protection answers EPERM; ordinary permissions answer EACCES.
    static func problem(_ error: Error, _ folder: URL) -> Error {
        var next: NSError? = error as NSError
        while let current = next {
            if current.domain == NSPOSIXErrorDomain {
                switch Int32(current.code) {
                case EPERM: return Problem.notAllowed(folder.path)
                case EACCES, EROFS: return Problem.notWritable(folder.path)
                case ENOENT: return Problem.missing(folder.path)
                default: return error
                }
            }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return error
    }
}
