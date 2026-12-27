import Foundation

/// A stretch of a source file that will be saved as one song.
public struct Clip: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let source: UUID
    public internal(set) var start: Double
    public internal(set) var end: Double
    public internal(set) var fadeIn = 0.0
    public internal(set) var fadeOut = 0.0
    public var name: String
    public var included = true
    /// Louder or softer than the common target, in dB.
    public var trim = 0.0

    public init(source: UUID, start: Double, end: Double, name: String = "") {
        id = UUID()
        self.source = source
        self.start = start
        self.end = end
        self.name = name
    }

    public var range: Range<Double> { start..<end }
    public var length: Double { end - start }
}

/// Clips of one or more sources. Those of a source are in time order and never overlap; there may be gaps.
public struct ClipList: Equatable, Sendable {
    public static let minimumLength = 0.05

    public private(set) var clips: [Clip] = []
    private var durations: [UUID: Double] = [:]

    public init() {}

    public subscript(id: Clip.ID?) -> Clip? { clips.first { $0.id == id } }

    public func clips(of source: UUID) -> [Clip] { clips.filter { $0.source == source } }

    public func clip(at time: Double, in source: UUID) -> Clip? {
        clips.first { $0.source == source && $0.start <= time && time < $0.end }
    }

    // MARK: - Sources

    /// Adds a source as a single clip.
    public mutating func addSource(_ source: UUID, duration: Double, name: String) {
        durations[source] = duration
        clips.append(Clip(source: source, start: 0, end: duration, name: name))
    }

    /// Adds a source with clips that were saved earlier.
    public mutating func addSource(_ source: UUID, duration: Double, clips saved: [Clip]) {
        durations[source] = duration
        clips += saved.filter { $0.source == source }
    }

    /// Replaces the clips of a source with one per interval between `cuts`.
    public mutating func divide(_ source: UUID, at cuts: [Double]) {
        guard let duration = durations[source] else { return }
        let edges = [0] + cuts.filter { $0 > 0 && $0 < duration }.sorted() + [duration]
        replace(source, with: zip(edges, edges.dropFirst()).map { Clip(source: source, start: $0, end: $1) })
    }

    /// Replaces the clips of a source with a list of times and names. Audio before the first time is left out.
    public mutating func divide(_ source: UUID, by entries: [TracklistEntry]) {
        guard let duration = durations[source] else { return }
        let timed = entries
            .compactMap { entry in entry.time.map { (time: $0, name: entry.name) } }
            .filter { $0.time < duration }
            .sorted { $0.time < $1.time }
        guard !timed.isEmpty else { return }
        let ends = timed.dropFirst().map(\.time) + [duration]
        replace(source, with: zip(timed, ends).map { Clip(source: source, start: $0.time, end: $1, name: $0.name) })
    }

    /// True when the source is one clip from its start to its end.
    public func isWhole(_ source: UUID) -> Bool {
        let own = clips(of: source)
        return own.count == 1 && own[0].start == 0 && own[0].end == durations[source]
    }

    /// Turns the source back into one clip, with what had been trimmed or removed.
    public mutating func makeWhole(_ source: UUID, name: String) {
        guard let duration = durations[source] else { return }
        replace(source, with: [Clip(source: source, start: 0, end: duration, name: name)])
    }

    private mutating func replace(_ source: UUID, with new: [Clip]) {
        let position = clips.firstIndex { $0.source == source } ?? clips.count
        clips.removeAll { $0.source == source }
        clips.insert(contentsOf: new.filter { $0.length >= Self.minimumLength }, at: min(position, clips.count))
    }

    // MARK: - Clips

    /// The clip that a cut at `time` would divide.
    private func indexToSplit(_ source: UUID, at time: Double) -> Int? {
        clips.firstIndex {
            $0.source == source && time - $0.start >= Self.minimumLength && $0.end - time >= Self.minimumLength
        }
    }

    public func canSplit(_ source: UUID, at time: Double) -> Bool { indexToSplit(source, at: time) != nil }

    /// Cuts the clip that contains `time`. Returns the new one, or nil when there is nothing to cut.
    @discardableResult
    public mutating func split(_ source: UUID, at time: Double) -> Clip.ID? {
        guard let index = indexToSplit(source, at: time) else { return nil }
        var second = Clip(source: source, start: time, end: clips[index].end)
        second.fadeOut = clips[index].fadeOut
        second.included = clips[index].included
        second.trim = clips[index].trim
        clips[index].end = time
        clips[index].fadeOut = 0
        clampFades(index)
        clips.insert(second, at: index + 1)
        clampFades(index + 1)
        return second.id
    }

    public func previous(of id: Clip.ID) -> Clip? {
        guard let index = index(id), index > 0, clips[index - 1].source == clips[index].source else { return nil }
        return clips[index - 1]
    }

    public func next(of id: Clip.ID) -> Clip? {
        guard let index = index(id), index + 1 < clips.count, clips[index + 1].source == clips[index].source else { return nil }
        return clips[index + 1]
    }

    /// Joins a clip to the one before it, gap included. Returns the clip that remains.
    @discardableResult
    public mutating func joinPrevious(_ id: Clip.ID) -> Clip.ID? {
        guard let index = index(id), let previous = previous(of: id) else { return nil }
        clips[index - 1].end = clips[index].end
        clips[index - 1].fadeOut = clips[index].fadeOut
        clips.remove(at: index)
        return previous.id
    }

    public mutating func remove(_ id: Clip.ID) {
        clips.removeAll { $0.id == id }
    }

    /// Moves the start. With `rolling`, a neighbour that touches it keeps touching it.
    public mutating func setStart(_ id: Clip.ID, to time: Double, rolling: Bool = false) {
        guard let index = index(id) else { return }
        let neighbour = previous(of: id)
        let upper = clips[index].end - Self.minimumLength
        if rolling, let neighbour, neighbour.end == clips[index].start {
            let edge = min(max(time, neighbour.start + Self.minimumLength), upper)
            clips[index - 1].end = edge
            clips[index].start = edge
            clampFades(index - 1)
        } else {
            clips[index].start = min(max(time, neighbour?.end ?? 0), upper)
        }
        clampFades(index)
    }

    /// Moves the end. With `rolling`, a neighbour that touches it keeps touching it.
    public mutating func setEnd(_ id: Clip.ID, to time: Double, rolling: Bool = false) {
        guard let index = index(id) else { return }
        let neighbour = next(of: id)
        if rolling, let neighbour, neighbour.start == clips[index].end {
            setStart(neighbour.id, to: time, rolling: true)
            return
        }
        let limit = neighbour?.start ?? durations[clips[index].source] ?? clips[index].end
        clips[index].end = max(min(time, limit), clips[index].start + Self.minimumLength)
        clampFades(index)
    }

    public mutating func setFades(_ id: Clip.ID, fadeIn: Double? = nil, fadeOut: Double? = nil) {
        guard let index = index(id) else { return }
        if let fadeIn { clips[index].fadeIn = min(max(0, fadeIn), clips[index].length - clips[index].fadeOut) }
        if let fadeOut { clips[index].fadeOut = min(max(0, fadeOut), clips[index].length - clips[index].fadeIn) }
    }

    public mutating func update(_ id: Clip.ID, _ change: (inout Clip) -> Void) {
        guard let index = index(id) else { return }
        change(&clips[index])
    }

    /// Gives the names, in order, to the selected clips of a source.
    public mutating func rename(_ source: UUID, _ names: [String]) {
        let selected = clips.indices.filter { clips[$0].source == source && clips[$0].included }
        for (index, name) in zip(selected, names) { clips[index].name = name }
    }

    /// Removes the silence at the edges of every clip of a source.
    public mutating func trimSilence(_ source: UUID, using envelope: Envelope) {
        for index in clips.indices where clips[index].source == source {
            let range = envelope.trimmed(clips[index].range)
            guard range.upperBound - range.lowerBound >= Self.minimumLength else { continue }
            clips[index].start = range.lowerBound
            clips[index].end = min(range.upperBound, clips[index].end)
            clampFades(index)
        }
    }

    private func index(_ id: Clip.ID) -> Int? { clips.firstIndex { $0.id == id } }

    private mutating func clampFades(_ index: Int) {
        clips[index].fadeIn = min(clips[index].fadeIn, clips[index].length)
        clips[index].fadeOut = min(clips[index].fadeOut, clips[index].length - clips[index].fadeIn)
    }
}
