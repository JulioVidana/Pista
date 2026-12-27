import PistaCore
import Foundation
import Observation

@MainActor
@Observable
final class DownloadItem: Identifiable {
    enum Status: Equatable {
        case waiting
        case reading
        case downloading(fraction: Double?)
        case converting
        case done
        case failed(String)
        case cancelled
    }

    let id = UUID()
    let request: DownloadRequest
    let folder: URL
    var title: String
    var status: Status = .waiting
    var detail = ""
    var duration: String?
    var picture: URL?
    /// Name of the site, without the part that says nothing.
    var site: String { (request.url.host() ?? "").replacingOccurrences(of: "www.", with: "") }
    var files: [URL] = []
    @ObservationIgnored var process: YtDlpProcess?

    init(request: DownloadRequest, folder: URL) {
        self.request = request
        self.folder = folder
        title = request.url.absoluteString
    }

    var isActive: Bool {
        switch status {
        case .reading, .downloading, .converting: true
        case .waiting, .done, .failed, .cancelled: false
        }
    }

    var isFinished: Bool { !isActive && status != .waiting }
}

@MainActor
@Observable
final class DownloadStore {
    private(set) var items: [DownloadItem] = []
    let tools = ToolManager()
    private let maxActive = 3

    func prepare() async {
        await tools.prepare()
        startWaiting()
    }

    func add(_ links: [URL], format: AudioFormat, wholePlaylist: Bool, cookies: CookieBrowser, folder: URL) {
        for link in links {
            let request = DownloadRequest(url: link, format: format, wholePlaylist: wholePlaylist, cookies: cookies)
            items.insert(DownloadItem(request: request, folder: folder), at: 0)
        }
        startWaiting()
    }

    func cancel(_ item: DownloadItem) {
        guard !item.isFinished else { return }
        item.status = .cancelled
        item.process?.stop()
    }

    func retry(_ item: DownloadItem, cookies: CookieBrowser) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        var request = item.request
        request.cookies = cookies
        items[index] = DownloadItem(request: request, folder: item.folder)
        startWaiting()
    }

    func clearFinished() {
        items.removeAll(where: \.isFinished)
    }

    func stopAll() {
        items.forEach { $0.process?.stop() }
    }

    /// Items are shown newest first and run oldest first.
    private func startWaiting() {
        guard let paths = tools.paths else { return }
        let free = maxActive - items.filter(\.isActive).count
        guard free > 0 else { return }
        for item in items.reversed().filter({ $0.status == .waiting }).prefix(free) {
            item.status = .reading
            Task {
                await run(item, paths: paths)
                startWaiting()
            }
        }
    }

    private func run(_ item: DownloadItem, paths: ToolPaths) async {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("Pista-\(item.id.uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let process = YtDlpProcess(
            executable: paths.ytDlp,
            arguments: item.request.arguments(
                workDirectory: work, ffmpegDirectory: paths.ffmpegDirectory, deno: paths.deno))
        var lastError: String?
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            try process.start()
        } catch {
            item.status = .failed(error.localizedDescription)
            return
        }
        item.process = process
        defer { item.process = nil }
        if item.status == .cancelled { process.stop() }

        for await event in process.events where item.status != .cancelled {
            switch event {
            case .about(let title, let picture, let duration):
                if let title { item.title = title }
                item.duration = duration
                item.picture = picture.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
            case .progress(let downloaded, let total, let speed, let eta):
                item.status = .downloading(fraction: total.flatMap { $0 > 0 ? min(downloaded / $0, 1) : nil })
                item.detail = Self.describe(downloaded: downloaded, total: total, speed: speed, eta: eta)
            case .converting:
                item.status = .converting
                item.detail = ""
            case .file(let path):
                do {
                    let source = URL(fileURLWithPath: path).resolvingSymlinksInPath()
                    guard source.isRegularFile(in: work) else { throw ToolError("yt-dlp dio un archivo que no es de esta descarga.") }
                    try FileManager.default.createDirectory(at: item.folder, withIntermediateDirectories: true)
                    let target = FileNaming.freeDestination(for: source.lastPathComponent, in: item.folder)
                    try FileManager.default.moveItem(at: source, to: target)
                    item.files.append(target)
                } catch {
                    lastError = "No se pudo guardar el archivo: \(error.localizedDescription)"
                }
            case .error(let message):
                lastError = message
            }
        }

        guard item.status != .cancelled else { return }
        item.detail = ""
        if let lastError, item.files.isEmpty {
            item.status = .failed(FriendlyError.message(for: lastError))
        } else if item.files.isEmpty {
            item.status = .failed("yt-dlp terminó sin descargar nada (código \(process.exitCode)).")
        } else {
            item.status = .done
            let count = item.files.count == 1 ? item.files[0].lastPathComponent : "\(item.files.count) archivos"
            item.detail = lastError == nil ? count : "\(count). Algunos elementos fallaron."
        }
    }

    private static func describe(downloaded: Double, total: Double?, speed: Double?, eta: Double?) -> String {
        func size(_ bytes: Double) -> String {
            ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        }
        var parts = [total.map { "\(size(downloaded)) de \(size($0))" } ?? size(downloaded)]
        if let speed { parts.append("\(size(speed))/s") }
        if let eta { parts.append("faltan \(Duration.seconds(eta).formatted(.time(pattern: .minuteSecond)))") }
        return parts.joined(separator: " · ")
    }
}
