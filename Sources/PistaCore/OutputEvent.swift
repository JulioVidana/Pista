import Foundation

/// One meaningful line of yt-dlp output.
public enum OutputEvent: Equatable, Sendable {
    /// Title, address of the picture and length as text.
    case about(title: String?, picture: String?, duration: String?)
    case progress(downloaded: Double, total: Double?, speed: Double?, eta: Double?)
    case converting
    case file(path: String)
    case error(String)

    static let aboutMark = "[[ABOUT]]"
    static let progressMark = "[[PROG]]"
    static let postMark = "[[POST]]"
    static let fileMark = "[[FILE]]"

    public static func parse(_ line: String) -> OutputEvent? {
        if let about = line.dropping(aboutMark) {
            guard let fields = json(about) as? [String: Any] else { return nil }
            let title = (fields["title"] as? String)?.split(whereSeparator: \.isNewline).joined(separator: " ")
            return .about(title: title, picture: fields["thumbnail"] as? String, duration: fields["duration_string"] as? String)
        }
        if let path = line.dropping(fileMark) { return (json(path) as? String).map { .file(path: $0) } }
        // Other steps, such as preparing the cover, also run before the download.
        if line.hasPrefix(postMark + "ExtractAudio") { return .converting }
        if let message = line.dropping("ERROR: ") { return .error(message) }
        if let fields = line.dropping(progressMark) {
            let parts = fields.split(separator: "|", omittingEmptySubsequences: false).map { Double($0) }
            guard parts.count == 4, let downloaded = parts[0] else { return nil }
            return .progress(downloaded: downloaded, total: parts[1], speed: parts[2], eta: parts[3])
        }
        return nil
    }

    private static func json(_ text: String) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)
    }
}

private extension String {
    func dropping(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}

/// Splits a byte stream into lines without breaking multi-byte characters.
public struct LineBuffer {
    private var pending = Data()

    public init() {}

    public mutating func append(_ data: Data) -> [String] {
        pending.append(data)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            lines.append(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
            pending = Data(pending[pending.index(after: newline)...])
        }
        return lines
    }

    public mutating func flush() -> String? {
        defer { pending = Data() }
        return pending.isEmpty ? nil : String(decoding: pending, as: UTF8.self)
    }
}
