import CryptoKit
import PistaCore
import Foundation
import Observation

struct ToolPaths: Sendable {
    let ytDlp: URL
    let ffmpegDirectory: URL
    let deno: URL
}

struct ToolError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Installs and updates yt-dlp, ffmpeg and deno in Application Support. Every download is checked against its SHA-256.
@MainActor
@Observable
final class ToolManager {
    enum State: Equatable {
        case working(String)
        case ready
        case failed(String)
    }

    private(set) var state: State = .working("Preparando…")
    private(set) var isUpdating = false
    private(set) var updateMessage: String?
    private(set) var paths: ToolPaths?
    var ffmpeg: FFmpeg? { paths.map { FFmpeg(directory: $0.ffmpegDirectory) } }

    private let root = AppFolders.tools

    private static let ytDlpBase = "https://github.com/yt-dlp/yt-dlp/releases/latest/download/"
    private static let ytDlpAsset = "yt-dlp_macos.zip"
    private static let denoBase = "https://github.com/denoland/deno/releases/latest/download/"
    private static let denoAsset = "deno-aarch64-apple-darwin.zip"
    private static let ffmpegBase = "https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/"
    private static let ffmpegHashes = [
        "ffmpeg": "a90e3db6a3fd35f6074b013f948b1aa45b31c6375489d39e572bea3f18336584",
        "ffprobe": "bb2db6f5d8cef919da12fbf592119a987202a8c060a886f3cab091f9cab90b64",
    ]

    private static let installedKey = "ytDlpHash"
    private static let lastCheckKey = "ytDlpLastCheck"

    func prepare() async {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for name in ["ffmpeg", "ffprobe"] where !exists(root.appendingPathComponent(name)) {
                state = .working("Descargando \(name)…")
                try await installFFmpegTool(name)
            }
            if !exists(root.appendingPathComponent("deno")) {
                state = .working("Descargando deno…")
                try await installDeno()
            }
            if installedYtDlp == nil {
                state = .working("Descargando yt-dlp…")
                _ = try await installLatestYtDlp()
            }
            publishPaths()
            removeOldYtDlp()
            state = .ready
        } catch {
            state = .failed(error.localizedDescription)
            return
        }

        let lastCheck = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date ?? .distantPast
        if Date().timeIntervalSince(lastCheck) > 24 * 3600 {
            await updateYtDlp()
        }
    }

    /// Sites change often, so yt-dlp has to stay current. A failed update keeps the installed version.
    func updateYtDlp() async {
        guard !isUpdating else { return }
        isUpdating = true
        updateMessage = nil
        defer { isUpdating = false }
        do {
            let changed = try await installLatestYtDlp()
            publishPaths()
            updateMessage = changed ? "yt-dlp se actualizó." : "Ya tienes la última versión."
        } catch {
            updateMessage = "No se pudo actualizar: \(error.localizedDescription)"
        }
    }

    // MARK: - Installation

    /// Each version has its own folder, so an update never touches files that a running download is using.
    private func ytDlpFolder(_ hash: String) -> URL {
        root.appendingPathComponent("yt-dlp-\(hash.prefix(12))", isDirectory: true)
    }

    private var installedYtDlp: URL? {
        guard let hash = UserDefaults.standard.string(forKey: Self.installedKey) else { return nil }
        let binary = ytDlpFolder(hash).appendingPathComponent("yt-dlp_macos")
        return exists(binary) ? binary : nil
    }

    private func installLatestYtDlp() async throws -> Bool {
        let hash = try await publishedHash(of: Self.ytDlpAsset, listing: Self.ytDlpBase + "SHA2-256SUMS")
        let folder = ytDlpFolder(hash)
        let isNew = !exists(folder.appendingPathComponent("yt-dlp_macos"))
        if isNew {
            let zip = try await download(Self.ytDlpBase + Self.ytDlpAsset, sha256: hash)
            defer { try? FileManager.default.removeItem(at: zip) }
            try await unzip(zip, to: folder)
            try makeExecutable(folder.appendingPathComponent("yt-dlp_macos"))
        }
        UserDefaults.standard.set(hash, forKey: Self.installedKey)
        UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
        return isNew
    }

    private func installFFmpegTool(_ name: String) async throws {
        let file = try await download(Self.ffmpegBase + "\(name)-darwin-arm64", sha256: Self.ffmpegHashes[name]!)
        try makeExecutable(file)
        try FileManager.default.moveItem(at: file, to: root.appendingPathComponent(name))
    }

    private func installDeno() async throws {
        let hash = try await publishedHash(of: Self.denoAsset, listing: Self.denoBase + Self.denoAsset + ".sha256sum")
        let zip = try await download(Self.denoBase + Self.denoAsset, sha256: hash)
        defer { try? FileManager.default.removeItem(at: zip) }
        try await unzip(zip, to: root)
        try makeExecutable(root.appendingPathComponent("deno"))
    }

    private func publishPaths() {
        guard let ytDlp = installedYtDlp else { return }
        paths = ToolPaths(ytDlp: ytDlp, ffmpegDirectory: root, deno: root.appendingPathComponent("deno"))
    }

    /// Runs only at launch, before any download starts.
    private func removeOldYtDlp() {
        guard let current = installedYtDlp?.deletingLastPathComponent().lastPathComponent,
              let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        for name in names where name.hasPrefix("yt-dlp-") && name != current {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
    }

    // MARK: - Utilities

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func makeExecutable(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func publishedHash(of asset: String, listing: String) async throws -> String {
        let (data, response) = try await URLSession.shared.data(from: URL(string: listing)!)
        try Self.check(response)
        guard let hash = Checksums.sha256(of: asset, in: String(decoding: data, as: UTF8.self)) else {
            throw ToolError("No encontré la suma de verificación de \(asset).")
        }
        return hash
    }

    private func download(_ address: String, sha256 expected: String) async throws -> URL {
        let (temporary, response) = try await URLSession.shared.download(from: URL(string: address)!)
        try Self.check(response)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at: temporary, to: file)
        let actual = try await Task.detached {
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }.value
        guard actual == expected else {
            try? FileManager.default.removeItem(at: file)
            throw ToolError("La descarga de \(address) no coincide con su suma de verificación.")
        }
        return file
    }

    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ToolError("El servidor no entregó el archivo.")
        }
    }

    private func unzip(_ zip: URL, to folder: URL) async throws {
        let status = try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", zip.path, folder.path]
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }.value
        guard status == 0 else { throw ToolError("No se pudo descomprimir \(folder.lastPathComponent).") }
    }
}
