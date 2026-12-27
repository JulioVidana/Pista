import Foundation
import Observation
import PistaCore

/// The section that separates songs into stems and mixes them.
@MainActor
@Observable
final class SeparateModel {
    /// A separation in progress.
    struct Job: Equatable {
        enum Step: Equatable { case downloading, reading, separating, finishing }

        let song: Separation.ID
        var step: Step
        var fraction = 0.0
        /// In seconds. Nil until there is enough to go by.
        var remaining: Double?
    }

    /// The stems of the song on screen, ready to be heard.
    struct Stems {
        let song: Separation.ID
        let mode: SeparationMode
        let key: String
        let files: [String: URL]
        let envelopes: [Lane: Envelope]
        let duration: Double
    }

    enum Export: Equatable { case mix, stems }

    private(set) var songs: [Separation] = [] { didSet { if songs != oldValue { changed() } } }
    private(set) var current: Separation.ID?
    private(set) var stems: Stems?
    private(set) var isLoading = false
    private(set) var job: Job?
    private(set) var isExporting = false
    private(set) var exported: [URL] = []
    var message: String?
    var viewport = Viewport()
    /// Set by the menu; the bar that has the options opens them.
    var wantsExport = false

    let player = StemPlayer()
    let models: ModelStore
    @ObservationIgnored let store: StemStore
    @ObservationIgnored var changed: () -> Void = {}
    @ObservationIgnored private var separating: Task<Void, Never>?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var exporting: Task<Void, Never>?

    static let limitKey = "stemsLimit"
    static let defaultLimit = 5
    private static let modeKey = "separationMode"
    private static let speedKey = "separationSpeed"

    init(folder: URL = AppFolders.stems) {
        store = StemStore(folder: folder)
        models = ModelStore()
        let store = store
        Task.detached(priority: .utility) { store.removeUnfinished() }
    }

    var song: Separation? { songs.first { $0.id == current } }
    /// Work that would be lost by closing or by opening another project.
    var isWorking: Bool { job != nil || isExporting }
    var lanes: [Lane] { stems?.mode.lanes ?? [] }

    // MARK: - Songs

    /// Replaces everything with the songs of a project.
    func open(_ saved: [Separation]) {
        cancel()
        exporting?.cancel()
        songs = saved
        message = nil
        exported = []
        show(saved.first?.id)
    }

    /// `range` is nil for the whole file. The same stretch chosen again only comes back to the screen.
    func choose(_ file: URL, range: Range<Double>, name: String) {
        if let known = songs.first(where: { $0.audio.path == file.path && $0.range == range }) { return show(known.id) }
        let mode = UserDefaults.standard.string(forKey: Self.modeKey).flatMap(SeparationMode.init) ?? .four
        let song = Separation(name: name, audio: AudioReference(url: file, bookmark: try? file.bookmarkData()), range: range, mode: mode)
        songs.append(song)
        show(song.id)
    }

    func choose(_ file: URL, ffmpeg: FFmpeg) {
        message = nil
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                guard let duration = try await ffmpeg.description(of: file).duration, duration > 0.05 else { throw ToolError("Este archivo no tiene audio.") }
                choose(file, range: 0..<duration, name: file.deletingPathExtension().lastPathComponent)
            } catch {
                message = "No se pudo abrir \(file.lastPathComponent): \(error.localizedDescription)"
            }
        }
    }

    /// Leaves the screen ready for another song. The ones in the list stay.
    func startAnother() { show(nil) }

    func remove(_ id: Separation.ID) {
        guard job?.song != id else { return }
        songs.removeAll { $0.id == id }
        if current == id { show(songs.last?.id) }
    }

    func rename(_ name: String) { update { $0.name = name } }

    private func update(_ change: (inout Separation) -> Void) {
        guard let index = songs.firstIndex(where: { $0.id == current }) else { return }
        change(&songs[index])
    }

    func show(_ id: Separation.ID?) {
        guard id != current || stems == nil else { return }
        loading?.cancel()
        player.unload()
        stems = nil
        exported = []
        current = id
        load()
    }

    /// Brings the stems of the song on screen when they are already made.
    private func load() {
        guard let song, let ffmpeg else { return isLoading = false }
        isLoading = true
        loading = Task {
            defer { if !Task.isCancelled { isLoading = false } }
            do {
                guard let found = try await Self.find(song, store, ffmpeg) else { return }
                try Task.checkCancellation()
                try player.load(found.files)
                stems = found
                player.gains = song.mix.gains(found.mode.lanes)
                viewport = Viewport(start: 0, length: found.duration)
            } catch {
                if !Task.isCancelled { message = "No se pudieron abrir las pistas: \(error.localizedDescription)" }
            }
        }
    }

    /// Set when the tools are ready.
    @ObservationIgnored var ffmpeg: FFmpeg? { didSet { if oldValue == nil, ffmpeg != nil, stems == nil { load() } } }

    private nonisolated static func find(_ song: Separation, _ store: StemStore, _ ffmpeg: FFmpeg) async throws -> Stems? {
        guard let audio = song.audio.locate(), let key = store.key(for: audio, range: song.range, model: song.mode.model),
              let files = store.files(key, song.mode.model) else { return nil }
        let cache = AnalysisCache(folder: AppFolders.cache)
        let envelopes = try await withThrowingTaskGroup(of: (Lane, Envelope).self) { group in
            for lane in song.mode.lanes {
                group.addTask {
                    let name = "\(key)-\(lane.rawValue)"
                    if let known = cache.load(name) { return (lane, known.envelope) }
                    let envelope = try await ffmpeg.envelope(ofMix: lane.stems.compactMap { files[$0.rawValue] })
                    cache.save(Analysis(envelope: envelope, chapters: [], cuts: []), name)
                    return (lane, envelope)
                }
            }
            return try await group.reduce(into: [Lane: Envelope]()) { $0[$1.0] = $1.1 }
        }
        return Stems(song: song.id, mode: song.mode, key: key, files: files, envelopes: envelopes, duration: envelopes.values.first?.duration ?? 0)
    }

    // MARK: - Separating

    /// The stems of the other mode are shown at once when they are already made.
    func setMode(_ mode: SeparationMode) {
        guard song?.mode != mode, job?.song != current else { return }
        UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey)
        update { $0.mode = mode }
        loading?.cancel()
        player.unload()
        stems = nil
        load()
    }

    /// How long it may take, from what it took before on this Mac.
    func estimate(_ song: Separation) -> Double {
        let speed = UserDefaults.standard.double(forKey: Self.speedKey)
        return song.length / (speed > 0 ? speed : 8) + 3
    }

    func separate() {
        guard job == nil, let song, let ffmpeg else { return }
        message = nil
        job = Job(song: song.id, step: .reading)
        separating = Task {
            do {
                try await run(song, ffmpeg)
                job = nil
                if current == song.id { load() } else { message = "«\(song.name)» ya está separada." }
            } catch {
                let stopped = Task.isCancelled || error is CancellationError
                job = nil
                message = stopped ? "Separación cancelada." : "No se pudo separar «\(song.name)». \(error.localizedDescription)"
            }
        }
    }

    func cancel() {
        separating?.cancel()
        separating = nil
    }

    private func run(_ song: Separation, _ ffmpeg: FFmpeg) async throws {
        let model = song.mode.model
        let separator = try SeparatorProcess.find()
        guard let audio = song.audio.locate() else { throw ToolError("No encuentro el audio «\(song.audio.fileName)».") }
        guard let key = store.key(for: audio, range: song.range, model: model) else { throw ToolError("No se puede leer «\(song.audio.fileName)».") }
        try checkSpace(StemMix.neededSpace(seconds: song.length, stems: model.stems.count) + (models.has(model) ? 0 : Int(model.size)))

        if !models.has(model) {
            job = Job(song: song.id, step: .downloading)
            try await models.download(model) { fraction in if self.job?.step == .downloading { self.job?.fraction = fraction } }
        }
        job = Job(song: song.id, step: .reading)
        let work = try store.begin()
        defer { try? FileManager.default.removeItem(at: work) }
        let raw = work.appendingPathComponent("audio.f32")
        try await ffmpeg.decode(audio, song.range, to: raw)

        job = Job(song: song.id, step: .separating)
        let start = ContinuousClock.now
        try await separator.run(raw, model: model, models: models.folder, to: work) { fraction in
            guard self.job?.step == .separating else { return }
            let elapsed = (ContinuousClock.now - start) / .seconds(1)
            self.job?.fraction = fraction
            self.job?.remaining = fraction > 0.04 ? elapsed / fraction * (1 - fraction) : nil
        }
        UserDefaults.standard.set(song.length / ((ContinuousClock.now - start) / .seconds(1)), forKey: Self.speedKey)
        job = Job(song: song.id, step: .finishing)
        try FileManager.default.removeItem(at: raw)
        try store.finish(work, key)
        prune()
    }

    private func checkSpace(_ needed: Int) throws {
        try FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
        let volume = try store.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // The first one counts what macOS can free up, but some volumes always answer zero.
        let free = max(volume.volumeAvailableCapacityForImportantUsage ?? 0, Int64(volume.volumeAvailableCapacity ?? 0))
        guard Int64(needed) > free else { return }
        func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        throw ToolError("No hay espacio suficiente en el disco: hacen falta \(size(Int64(needed))) y quedan \(size(free)).")
    }

    // MARK: - Room on disk

    /// The songs of the open project are not taken away.
    private func prune() {
        let limit = (UserDefaults.standard.object(forKey: Self.limitKey) as? Int ?? Self.defaultLimit) * 1_000_000_000
        let (store, songs) = (store, songs)
        Task.detached(priority: .utility) { store.prune(limit: limit, keeping: Self.keys(songs, store)) }
    }

    func applyLimit() { prune() }

    func usedSpace() async -> Int {
        let store = store
        return await Task.detached { store.size() }.value
    }

    /// Except the ones of the open project.
    func removeStems() async {
        let (store, songs) = (store, songs)
        await Task.detached { store.removeAll(keeping: Self.keys(songs, store)) }.value
    }

    private nonisolated static func keys(_ songs: [Separation], _ store: StemStore) -> Set<String> {
        Set(songs.flatMap { song in
            song.audio.locate().map { audio in SeparationModel.all.compactMap { store.key(for: audio, range: song.range, model: $0) } } ?? []
        })
    }

    // MARK: - Mixer

    func edit(_ change: (inout Mix) -> Void) {
        update { change(&$0.mix) }
        if let song { player.gains = song.mix.gains(lanes) }
    }

    func apply(_ quick: Mix.Quick) {
        player.hearsOriginal = false
        edit { $0.apply(quick, lanes) }
    }

    func toggleSolo(_ index: Int) {
        guard lanes.indices.contains(index) else { return }
        edit { $0[lanes[index]].isSolo.toggle() }
    }

    // MARK: - View

    func zoom(by factor: Double, around anchor: Double? = nil) {
        guard let duration = stems?.duration else { return }
        let anchor = anchor ?? (viewport.range.contains(player.time) ? player.time : viewport.start + viewport.length / 2)
        let length = min(max(viewport.length / factor, min(0.5, duration)), duration)
        setViewport(start: anchor - (anchor - viewport.start) / viewport.length * length, length: length)
    }

    func scroll(by seconds: Double) { setViewport(start: viewport.start + seconds, length: viewport.length) }

    func showAll() { setViewport(start: 0, length: stems?.duration ?? 1) }

    private func setViewport(start: Double, length: Double) {
        let new = Viewport(start: min(max(0, start), (stems?.duration ?? 1) - length), length: length)
        if new != viewport { viewport = new }
    }

    // MARK: - Export

    /// Name of what is heard now.
    private var mixName: String {
        guard let song else { return "Mezcla" }
        return Mix.Quick.allCases.first { $0 != .all && song.mix.matches($0, lanes) }?.rawValue ?? "Mezcla"
    }

    /// `target` is the loudness to reach, or nil to keep the level of the song. `then` gets the files once they are saved.
    func export(_ what: Export, format: AudioFormat, target: Double?, folder: URL, then: @escaping ([URL]) -> Void = { _ in }) {
        guard !isExporting, let song, let stems, let ffmpeg = ffmpeg?.inBackground() else { return }
        func inputs(_ gains: [Stem: Float]) -> [(URL, Float)] { stems.mode.model.stems.compactMap { stem in gains[stem].flatMap { gain in stems.files[stem.rawValue].map { ($0, gain) } } } }
        let pieces: [(name: String, inputs: [(URL, Float)])] = switch what {
        case .mix: [(mixName, inputs(song.mix.gains(stems.mode.lanes)))]
        // As they came out, without what was done in the mixer, so that together they are the song.
        case .stems: stems.mode.lanes.map { lane in (lane.name, inputs(Dictionary(uniqueKeysWithValues: lane.stems.map { ($0, 1) }))) }
        }
        guard pieces.allSatisfy({ !$0.inputs.isEmpty }) else { return message = "Todo está en silencio: no hay nada que exportar." }
        isExporting = true
        exported = []
        message = "Exportando…"
        let name = FileNaming.fileName(song.name, fallback: "Canción")
        let destination = folder.appending(path: name, directoryHint: .isDirectory)
        let jobs = pieces.map { piece in
            RenderRequest(source: destination, range: 0..<stems.duration, name: "\(name) - \(piece.name)", album: song.name, format: format,
                          settings: target.map { MasterSettings(target: $0) } ?? MasterSettings(enabled: false))
        }
        exporting = Task {
            do {
                let (files, gain) = try await Self.save(zip(jobs, pieces.map(\.inputs)).map { ($0, $1) }, to: destination, ffmpeg)
                exported = files
                message = (files.count == 1 ? "Se guardó «\(files[0].lastPathComponent)»." : "Se guardaron \(files.count) pistas en Exportaciones › \(folder.lastPathComponent) › \(name).")
                    + (gain < -0.05 ? " Bajé \((-gain).formatted(.number.precision(.fractionLength(1)))) dB para que no distorsione." : "")
                then(files)
            } catch {
                message = Task.isCancelled ? "Exportación cancelada." : "No se pudo exportar: \(error.localizedDescription)"
            }
            isExporting = false
        }
    }

    func cancelExport() { exporting?.cancel() }

    /// Every piece is mixed first, because all of them must go down by the same amount when one would clip.
    private nonisolated static func save(_ jobs: [(RenderRequest, [(URL, Float)])], to folder: URL, _ ffmpeg: FFmpeg) async throws -> ([URL], Double) {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("Pista-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        var requests: [RenderRequest] = []
        var peaks: [Double?] = []
        for (index, (request, inputs)) in jobs.enumerated() {
            var request = request
            request.source = work.appendingPathComponent("\(index).wav")
            try await ffmpeg.mix(inputs.map { (file: $0.0, gain: $0.1) }, to: request.source)
            peaks.append(try await ffmpeg.loudness(request).peak)
            requests.append(request)
        }
        let gain = jobs.contains { $0.0.settings.enabled } ? 0 : StemMix.safeGain(peaks: peaks)
        var finished: [(URL, String)] = []
        for (index, request) in requests.enumerated() {
            var request = request
            request.gain = gain
            let output = work.appendingPathComponent("\(index)-listo.\(request.format.rawValue)")
            _ = try await ffmpeg.render(request, to: output)
            finished.append((output, "\(request.name).\(request.format.rawValue)"))
        }
        // They appear together, only when all of them are ready.
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = try finished.map { output, name in
            let target = FileNaming.freeDestination(for: name, in: folder)
            try FileManager.default.moveItem(at: output, to: target)
            return target
        }
        return (files, gain)
    }

    func cleanUp() {
        cancel()
        exporting?.cancel()
        player.unload()
    }
}
