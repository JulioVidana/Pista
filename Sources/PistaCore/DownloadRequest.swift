import Foundation

public enum AudioFormat: String, CaseIterable, Identifiable, Sendable {
    case m4a, mp3, wav

    public var id: String { rawValue }
    public var label: String { rawValue.uppercased() }

    /// M4A prefers a native AAC track, which can be saved without re-encoding.
    var formatSelector: String {
        self == .m4a ? "ba[ext=m4a]/ba/b" : "ba/b"
    }

    /// WAV files cannot carry cover art.
    var supportsCover: Bool { self != .wav }
}

public enum CookieBrowser: String, CaseIterable, Identifiable, Sendable {
    case none, chrome, safari, firefox, edge, brave

    public var id: String { rawValue }
    public var label: String { self == .none ? "No usar" : rawValue.capitalized }
}

public struct DownloadRequest: Sendable {
    public var url: URL
    public var format: AudioFormat
    public var wholePlaylist: Bool
    public var cookies: CookieBrowser

    public init(url: URL, format: AudioFormat, wholePlaylist: Bool, cookies: CookieBrowser) {
        self.url = url
        self.format = format
        self.wholePlaylist = wholePlaylist
        self.cookies = cookies
    }

    /// Arguments for yt-dlp. Files are written to `workDirectory`; the app moves them to the final folder.
    public func arguments(workDirectory: URL, ffmpegDirectory: URL, deno: URL) -> [String] {
        var args = [
            "--ignore-config",
            wholePlaylist ? "--yes-playlist" : "--no-playlist",
            "--newline", "--no-colors", "--progress", "--no-simulate",
            // As JSON, because the site writes the title: a line break in it must not pass for another message.
            "--print", "before_dl:\(OutputEvent.aboutMark)%(.{title,duration_string,thumbnail})j",
            "--print", "after_move:\(OutputEvent.fileMark)%(filepath)j",
            "--progress-template",
            "download:\(OutputEvent.progressMark)%(progress.downloaded_bytes)s|%(progress.total_bytes,progress.total_bytes_estimate)s|%(progress.speed)s|%(progress.eta)s",
            "--progress-template",
            "postprocess:\(OutputEvent.postMark)%(progress.postprocessor)s|%(progress.status)s",
            "--format", format.formatSelector,
            "--extract-audio", "--audio-format", format.rawValue, "--audio-quality", "0",
            "--embed-metadata",
            "--ffmpeg-location", ffmpegDirectory.path,
            "--js-runtimes", "deno:\(deno.path)",
            "--paths", workDirectory.path,
            "--output", "%(title).180B.%(ext)s",
        ]
        if format.supportsCover {
            args += ["--embed-thumbnail", "--convert-thumbnails", "jpg"]
        }
        if cookies != .none {
            args += ["--cookies-from-browser", cookies.rawValue]
        }
        // "--" keeps a link from ever being read as an option.
        return args + ["--", url.absoluteString]
    }
}
