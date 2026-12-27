import Foundation

public struct TracklistEntry: Equatable, Sendable {
    public var time: Double?
    public var name: String

    public init(time: Double?, name: String) {
        self.time = time
        self.name = name
    }
}

public enum TracklistParser {
    /// Reads one song per line. If any line has a time such as `3:45` or `1:02:03`, only the lines with a time count.
    public static func parse(_ text: String) -> [TracklistEntry] {
        let entries = text.split(whereSeparator: \.isNewline).compactMap { entry(String($0)) }
        let timed = entries.filter { $0.time != nil }
        return timed.isEmpty ? entries : timed
    }

    private static func entry(_ line: String) -> TracklistEntry? {
        let pattern = /(?:(\d{1,2}):)?(\d{1,3}):(\d{2})(?!\d)/
        let time = line.firstMatch(of: pattern).map { match -> Double in
            let hours = match.1.flatMap { Double($0) } ?? 0
            let minutes = Double(match.2) ?? 0
            let seconds = Double(match.3) ?? 0
            return hours * 3600 + minutes * 60 + seconds
        }
        let edges = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-–—|•·:[]()"))
        // Only empty brackets left behind by a time are dropped, so "Tema (en vivo)" keeps its own.
        var name = line.replacing(pattern, with: "")
            .replacing(/\(\s*[-–—]?\s*\)|\[\s*[-–—]?\s*\]/, with: "")
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-–—|•·:")))
        name = name.replacing(/^\d{1,3}(?:[.)]\s*|\s+[-–—]\s+)/, with: "")
            .trimmingCharacters(in: .whitespaces)
        if name.trimmingCharacters(in: edges).isEmpty { name = "" }
        return time == nil && name.isEmpty ? nil : TracklistEntry(time: time, name: name)
    }
}
