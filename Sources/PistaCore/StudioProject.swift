import Foundation

/// Everything needed to go on with a job later. It points to the audio files and never copies them.
public struct StudioProject: Codable, Equatable, Sendable {
    /// 2 added the separated songs. Projects without them are still written as 1, which the earlier app can open.
    public static let currentVersion = 2

    public struct Source: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public var path: String
        /// Finds the file again after it is moved or renamed.
        public var bookmark: Data?
        public var duration: Double
        public var clips: [Clip]

        public init(id: UUID, url: URL, bookmark: Data?, duration: Double, clips: [Clip]) {
            self.id = id
            path = url.path
            self.bookmark = bookmark
            self.duration = duration
            self.clips = clips
        }

        public var fileName: String { URL(fileURLWithPath: path).lastPathComponent }

        /// Where the audio is now, or nil when it cannot be found.
        public func locate() -> URL? { AudioReference(url: URL(fileURLWithPath: path), bookmark: bookmark).locate() }
    }

    public private(set) var version = 1
    public var sources: [Source]
    public var settings: MasterSettings
    public var currentSource: UUID?
    public var selection: UUID?
    public var playhead: Double
    public var viewStart: Double
    public var viewLength: Double
    /// Only in the automatic copy: the project document that was open.
    public var document: String?
    /// Ties a project document to its earlier versions. Projects from 1.4 get one when they are opened.
    public var id: UUID?
    /// Small drawing of the audio, one byte per bar, for the list of recent projects.
    public var wave: Data?
    /// Songs separated into stems. Nil when there are none.
    public private(set) var separations: [Separation]?

    public init(
        sources: [Source], settings: MasterSettings, currentSource: UUID? = nil, selection: UUID? = nil,
        playhead: Double = 0, viewStart: Double = 0, viewLength: Double = 0, document: String? = nil, id: UUID? = nil, separations: [Separation] = []
    ) {
        self.sources = sources
        self.settings = settings
        self.currentSource = currentSource
        self.selection = selection
        self.playhead = playhead
        self.viewStart = viewStart
        self.viewLength = viewLength
        self.document = document
        self.id = id
        self.separations = separations.isEmpty ? nil : separations
        version = separations.isEmpty ? 1 : Self.currentVersion
    }

    /// The same songs and sound. Where the user was looking does not count as a change.
    public func hasSameWork(as other: StudioProject) -> Bool {
        func work(_ project: StudioProject) -> [Source] {
            project.sources.map { source in
                var source = source
                source.bookmark = nil
                return source
            }.sorted { $0.id.uuidString < $1.id.uuidString }
        }
        func stems(_ project: StudioProject) -> [Separation] {
            (project.separations ?? []).map { separation in
                var separation = separation
                separation.audio.bookmark = nil
                return separation
            }
        }
        return settings == other.settings && work(self) == work(other) && stems(self) == stems(other)
    }

    public var songCount: Int { sources.reduce(0) { $0 + $1.clips.count } }

    // MARK: - Files

    public enum ReadError: LocalizedError, Equatable {
        case newerVersion(Int)
        case damaged

        public var errorDescription: String? {
            switch self {
            case .newerVersion: "Se guardó con una versión más nueva de Pista."
            case .damaged: "El archivo está dañado o no es un proyecto de Pista."
            }
        }
    }

    public init(data: Data) throws {
        struct Header: Decodable { let version: Int }
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else { throw ReadError.damaged }
        guard header.version <= Self.currentVersion else { throw ReadError.newerVersion(header.version) }
        guard let project = try? decoder.decode(StudioProject.self, from: data), project.isValid else { throw ReadError.damaged }
        self = project
    }

    public func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    private var isValid: Bool {
        (separations ?? []).allSatisfy(\.isValid) && Set(sources.map(\.id)).count == sources.count && sources.allSatisfy { source in
            source.duration > 0 && source.clips.allSatisfy { $0.source == source.id && 0 <= $0.start && $0.start < $0.end }
                && zip(source.clips, source.clips.dropFirst()).allSatisfy { $0.end <= $1.start }
        }
    }
}

