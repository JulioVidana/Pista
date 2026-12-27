import PistaCore
import Foundation
import Observation

struct AudioSource: Identifiable {
    var id = UUID()
    let url: URL
    let bookmark: Data?
    let envelope: Envelope
    /// Possible changes of song, best first.
    let cuts: [SongCut]
    var name: String { url.deletingPathExtension().lastPathComponent }
}

/// The processed version of one clip, ready to listen to.
struct Preview {
    let file: URL
    let envelope: Envelope
    let result: RenderResult
}

/// A short text over the export bar, with what can be done about it.
struct StudioNotice: Equatable {
    enum Action: Equatable {
        case undo, makeWhole, stopDividing, cut
        case chapters([TracklistEntry])

        var title: String {
            switch self {
            case .undo: "Deshacer"
            case .makeWhole: "Quitar divisiones"
            case .stopDividing: "No dividir automáticamente"
            case .cut: "Tijeras"
            case .chapters: "Dividir por capítulos"
            }
        }
    }

    let text: String
    let actions: [Action]
    var seconds: Double?

    init(_ text: String, _ actions: [Action], seconds: Double? = nil) {
        self.text = text
        self.actions = actions
        self.seconds = seconds
    }
}

/// Part of the timeline that is on screen, in seconds.
struct Viewport: Equatable {
    var start = 0.0
    var length = 1.0
    var range: Range<Double> { start..<(start + length) }
}

/// The three things the app does.
enum Section: String, CaseIterable {
    case download, cut, separate

    var title: String {
        switch self {
        case .download: "Descargar"
        case .cut: "Cortar"
        case .separate: "Separar"
        }
    }
}

@MainActor
@Observable
final class StudioModel {
    enum SaveState: Equatable { case none, pending, saved, failed(String) }

    private(set) var sources: [AudioSource] = [] { didSet { scheduleSave(); updateFacts() } }
    private(set) var list = ClipList() { didSet { scheduleSave(); updateFacts(); settle() } }
    /// The same songs for the table, the inspector and the preview. While an edge is dragged on the wave they wait until
    /// the pointer rests: laying them out on every step would make the drag jerky.
    private(set) var settledList = ClipList()
    @ObservationIgnored private var settling: Task<Void, Never>?
    private(set) var selection: Clip.ID? { didSet { scheduleSave(); updateFacts() } }
    private(set) var currentSource: AudioSource.ID? { didSet { scheduleSave(); updateFacts() } }
    private(set) var loading = 0
    private(set) var preview: Preview?
    private(set) var isRendering = false
    private(set) var referenceName: String?
    var message: String?
    /// Something just done that can be taken back or changed from there.
    private(set) var notice: StudioNotice?
    @ObservationIgnored private var noticeTimer: Task<Void, Never>?
    /// While it is on, a click on the wave divides.
    private(set) var isCutting = false
    var viewport = Viewport() { didSet { scheduleSave() } }
    var section = Section.download
    /// Songs separated into stems. They belong to the same project as the cuts.
    let separate = SeparateModel()
    /// Set by the menu; the bar that knows the format and the folder does it.
    var wantsExport = false
    var showsShortcuts = false

    // Saved work
    var requested: URL?
    private(set) var saveState = SaveState.none
    /// Project document. Once there is one, every change goes to it.
    private(set) var document: URL?
    /// Earlier versions of the open document, newest first.
    private(set) var versions: [SessionStore.Entry] = []
    let recents: RecentProjects
    /// Files of the project that are not open: still loading, or not found.
    private var pending: [StudioProject.Source] = [] { didSet { scheduleSave() } }
    private var isOpening = false
    @ObservationIgnored private let store: SessionStore
    @ObservationIgnored private let saver: SaveWorker
    @ObservationIgnored private var documentBookmark: Data?
    /// Shared by a document and its versions.
    @ObservationIgnored private var projectID = UUID()
    @ObservationIgnored private var hasRestored = false
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// Counts the changes, to know whether what was just written is still the latest.
    @ObservationIgnored private var changes = 0
    /// Where the user was, until every file of the project is open.
    @ObservationIgnored private var resume: StudioProject?
    /// Changes when the studio is emptied, so that files still being read do not turn up later.
    @ObservationIgnored private var generation = 0
    /// Files being read. Emptying the studio stops them.
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    var settings = StudioModel.savedSettings() {
        didSet {
            if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.settingsKey) }
            scheduleSave()
        }
    }
    var matchesLoudness = false { didSet { updateMatching() } }

    // Song detection
    var minTrack = 60.0
    /// Nil to let the app decide.
    var songCount: Int?

    let player = StudioPlayer()
    let queue = ExportQueue()

    /// What the buttons need to know. It changes far less often than the clips, which move with every step of a drag.
    struct Facts: Equatable {
        var canUndo = false
        var canRedo = false
        var canJoin = false
        var canAddCut = false
        var canRemoveCut = false
        var hasSelection = false
        /// The file on screen is one piece, from start to end.
        var isWhole = true
        var included = 0
        var songs = 0
    }

    private(set) var facts = Facts()
    @ObservationIgnored private var undoStack: [ClipList] = [] { didSet { updateFacts() } }
    @ObservationIgnored private var redoStack: [ClipList] = [] { didSet { updateFacts() } }
    /// Cuts made with +, so that − takes back the last one first.
    @ObservationIgnored private var addedCuts: [Clip.ID] = [] { didSet { updateFacts() } }

    private func updateFacts() {
        let new = Facts(
            canUndo: !undoStack.isEmpty, canRedo: !redoStack.isEmpty, canJoin: selection.flatMap { list.previous(of: $0) } != nil,
            canAddCut: nextCut != nil, canRemoveCut: cutToRemove != nil, hasSelection: selectedClip != nil,
            isWhole: currentSource.map(list.isWhole) ?? true,
            included: list.clips.count(where: \.included), songs: list.clips.count)
        if new != facts { facts = new }
    }
    @ObservationIgnored private var editKey: String?
    @ObservationIgnored private var rendering: Task<Void, Never>?
    @ObservationIgnored private var cache: [(request: RenderRequest, preview: Preview)] = []

    private static let settingsKey = "masterSettings"
    /// Longer clips take a while to process, so they wait until the user asks to hear the result.
    private static let automaticPreviewLimit = 900.0
    /// From this length on, a file probably has several songs and is divided as it opens.
    private static let longAudio = 420.0

    init(store: SessionStore = .standard) {
        self.store = store
        saver = SaveWorker(store: store)
        recents = RecentProjects(store: store)
        separate.changed = { [weak self] in self?.scheduleSave() }
    }

    private static func savedSettings() -> MasterSettings {
        UserDefaults.standard.data(forKey: settingsKey)
            .flatMap { try? JSONDecoder().decode(MasterSettings.self, from: $0) } ?? MasterSettings()
    }

    var source: AudioSource? { sources.first { $0.id == currentSource } }
    var selectedClip: Clip? { list[selection] }
    var settledClip: Clip? { settledList[selection] }

    private func settle() {
        settling?.cancel()
        guard editKey == Self.dragKey else {
            settledList = list
            return
        }
        settling = Task {
            try? await Task.sleep(for: .milliseconds(100))
            if !Task.isCancelled { settledList = list }
        }
    }

    /// Key of the edits made by dragging on the wave.
    static let dragKey = "drag"

    // MARK: - Sources

    func add(_ files: [URL], ffmpeg: FFmpeg) {
        let generation = generation
        for file in files {
            if let known = sources.first(where: { $0.url == file }) {
                show(known.id)
                continue
            }
            loading += 1
            message = nil
            let reading = Task {
                defer { loading -= 1 }
                do {
                    let analysis = try await ffmpeg.analysis(of: file)
                    let bookmark = await Self.bookmark(of: file)
                    let envelope = analysis.envelope
                    let chapters = analysis.chapters
                    guard generation == self.generation, !sources.contains(where: { $0.url == file }) else { return }
                    if let saved = missing.first(where: { $0.fileName == file.lastPathComponent && Self.matches($0, envelope) }) {
                        bringBack(saved, file, analysis, bookmark)
                        show(saved.id)
                        return
                    }
                    let source = AudioSource(url: file, bookmark: bookmark, envelope: envelope, cuts: analysis.cuts)
                    sources.append(source)
                    // Earlier states do not know this file, so undo starts again from here.
                    undoStack = []
                    redoStack = []
                    editKey = nil
                    list.addSource(source.id, duration: envelope.duration, name: source.name)
                    let divides = Self.dividesOnOpen
                    if chapters.count > 1, divides { list.divide(source.id, by: chapters) }
                    show(source.id)
                    if chapters.count > 1 {
                        if divides {
                            show(StudioNotice("Dividí el audio en \(chapters.count) canciones, según los capítulos del video.", [.makeWhole, .stopDividing]))
                        } else {
                            show(StudioNotice("El video trae \(chapters.count) capítulos.", [.chapters(chapters)]))
                        }
                    } else if envelope.duration > Self.longAudio, divides {
                        detectSongs()
                        if !facts.isWhole {
                            message = nil
                            show(StudioNotice("Dividí el audio en \(list.clips(of: source.id).count) canciones. Si faltan cortes usa +, y si sobran usa −.", [.makeWhole, .stopDividing]))
                        }
                    }
                } catch {
                    guard generation == self.generation else { return }
                    message = "No se pudo abrir \(file.lastPathComponent): \(error.localizedDescription)"
                }
            }
            tasks.append(reading)
        }
    }

    /// True when the document has the latest changes, even if the recovery copy could not be written.
    private(set) var isSafeInDocument = false

    /// Leaves the studio empty. What was there can be brought back.
    func clear() {
        guard !isBusy else { return }
        let name = document?.deletingPathExtension().lastPathComponent
        let hadWork = hasWork
        guard setAsideCurrentWork() else { return }
        reset()
        saveNow()
        if hadWork { message = name.map { "«\($0)» quedó guardado." } ?? "Tu trabajo quedó en Recientes." }
    }

    private static func bookmark(of file: URL) async -> Data? {
        await Task.detached { try? file.bookmarkData() }.value
    }

    private func reset() {
        generation += 1
        tasks.forEach { $0.cancel() }
        tasks = []
        document = nil
        documentBookmark = nil
        projectID = UUID()
        versions = []
        resume = nil
        isOpening = false
        pending = []
        addedCuts = []
        rendering?.cancel()
        isRendering = false
        player.load(nil)
        sources = []
        list = ClipList()
        undoStack = []
        redoStack = []
        selection = nil
        currentSource = nil
        preview = nil
        message = nil
        show(nil)
        isCutting = false
        separate.open([])
        queue.reset()
    }

    private func show(_ id: AudioSource.ID) {
        if currentSource != id {
            currentSource = id
            show(nil)
            viewport = Viewport(start: 0, length: source?.envelope.duration ?? 1)
            if let source, !player.load(source.url) {
                message = "macOS no puede reproducir este formato, pero sí se puede cortar y guardar."
            }
        }
        if selectedClip?.source != id { select(list.clips(of: id).first?.id) }
    }

    func select(_ id: Clip.ID?, seek: Bool = false) {
        if selection != id {
            selection = id
            preview = nil
            shownRange = nil
            player.clearResult()
        }
        player.clip = selectedClip?.range
        guard let clip = selectedClip else { return }
        if clip.source != currentSource { show(clip.source) }
        if seek {
            player.seek(to: clip.start)
            reveal(clip.range)
        }
    }

    // MARK: - Editing

    /// Changes with the same key, such as the steps of one drag, are undone together.
    func edit(_ key: String? = nil, _ change: (inout ClipList) -> Void) {
        var updated = list
        change(&updated)
        guard updated != list else { return }
        show(nil)
        if !addedCuts.isEmpty, key?.hasPrefix("name") != true { addedCuts = [] }
        if key == nil || key != editKey { record() }
        editKey = key
        list = updated
        if selectedClip == nil, let currentSource { selection = list.clips(of: currentSource).first?.id }
    }

    func endEdit() {
        editKey = nil
        if settledList != list { settle() }
    }

    func undo() { step(from: \.undoStack, to: \.redoStack) }
    func redo() { step(from: \.redoStack, to: \.undoStack) }

    private func record() {
        undoStack.append(list)
        if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack = []
        editKey = nil
    }

    /// By key path, because `inout` would hold the stack while its observer reads it, which stops the app.
    private func step(from: ReferenceWritableKeyPath<StudioModel, [ClipList]>, to: ReferenceWritableKeyPath<StudioModel, [ClipList]>) {
        guard let previous = self[keyPath: from].last else { return }
        show(nil)
        self[keyPath: from].removeLast()
        self[keyPath: to].append(list)
        addedCuts = []
        editKey = nil
        list = previous
        if selectedClip == nil { selection = currentSource.flatMap { list.clips(of: $0).first?.id } ?? list.clips.first?.id }
    }

    func splitAtPlayhead() { split(at: player.time) }

    func split(at time: Double) {
        guard let currentSource else { return }
        var new: Clip.ID?
        edit { new = $0.split(currentSource, at: time) }
        guard let new else {
            message = "Ahí no se puede dividir: queda fuera de las canciones o muy cerca de una orilla."
            return
        }
        message = "Corte en \(Clock.text(time))."
        select(new)
    }

    /// The tool stays on until it is used again or Esc, to make several cuts in a row.
    func toggleCutting() {
        isCutting.toggle()
        guard isCutting, !UserDefaults.standard.bool(forKey: Self.knowsCuttingKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.knowsCuttingKey)
        show(StudioNotice("Haz clic en la onda donde quieras cortar. Con ⌥ el corte no se ajusta al silencio. Para salir, Esc o B.", [], seconds: 20))
    }

    func stopCutting() { isCutting = false }

    func joinPrevious() {
        if let selection { joinPrevious(selection) }
    }

    func joinPrevious(_ id: Clip.ID) {
        var kept: Clip.ID?
        edit { kept = $0.joinPrevious(id) }
        if let kept { select(kept) }
    }

    func removeSelected() {
        if let selection { remove(selection) }
    }

    func remove(_ id: Clip.ID) {
        let next = list.next(of: id) ?? list.previous(of: id)
        edit { $0.remove(id) }
        select(next?.id ?? list.clips.first?.id)
    }

    /// Leaves the file on screen as one piece. The other files stay as they are.
    func makeWhole() {
        guard let source, !list.isWhole(source.id) else { return }
        let losesWork = list.clips(of: source.id).contains { !$0.name.isEmpty || $0.fadeIn > 0 || $0.fadeOut > 0 || $0.trim != 0 }
        edit { $0.makeWhole(source.id, name: source.name) }
        select(list.clips(of: source.id).first?.id)
        message = nil
        show(StudioNotice(
            losesWork ? "Quedó en una sola pieza. Los nombres, fundidos y volúmenes que tenías vuelven con Deshacer."
                : "Quedó en una sola pieza. Para dividir a mano, usa Tijeras.",
            losesWork ? [.undo] : [.cut, .undo], seconds: 20))
    }

    // MARK: - Notices

    /// They go away with the next change, when closed or, if they have a time, after it.
    private func show(_ new: StudioNotice?) {
        noticeTimer?.cancel()
        if notice != new { notice = new }
        guard let seconds = new?.seconds else { return }
        noticeTimer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { notice = nil }
        }
    }

    func closeNotice() { show(nil) }

    func perform(_ action: StudioNotice.Action) {
        guard !queue.isRunning else { return }
        switch action {
        case .undo: undo()
        case .makeWhole: makeWhole()
        case .cut:
            show(nil)
            if !isCutting { toggleCutting() }
        case .stopDividing:
            UserDefaults.standard.set(false, forKey: Self.dividesOnOpenKey)
            show(StudioNotice("Los próximos audios se abrirán en una sola pieza. Puedes cambiarlo en Ajustes.", facts.isWhole ? [] : [.makeWhole], seconds: 20))
        case .chapters(let chapters):
            guard let source else { return }
            edit { $0.divide(source.id, by: chapters) }
            select(list.clips(of: source.id).first?.id)
        }
    }

    static let dividesOnOpenKey = "dividesOnOpen"
    private static let knowsCuttingKey = "knowsCutting"
    private static var dividesOnOpen: Bool { UserDefaults.standard.object(forKey: dividesOnOpenKey) as? Bool ?? true }

    func detectSongs() {
        guard let source else { return }
        let cuts = SongDetector.cuts(source.cuts, envelope: source.envelope, songs: songCount, minTrack: minTrack)
        guard !cuts.isEmpty else {
            message = "No encontré cambios claros de canción. Usa + para probar el corte más probable, o divide a mano con S."
            return
        }
        edit {
            $0.divide(source.id, at: cuts)
            $0.trimSilence(source.id, using: source.envelope)
        }
        select(list.clips(of: source.id).first?.id)
        message = "Encontré \(cuts.count + 1) canciones. Si faltan cortes usa +, y si sobran usa −."
    }

    /// The most likely change of song that is not cut yet.
    var nextCut: SongCut? {
        guard let source else { return nil }
        let clips = list.clips(of: source.id)
        return source.cuts.first { cut in
            clips.contains { $0.start + Self.shortestSuggestion <= cut.time && cut.time <= $0.end - Self.shortestSuggestion }
        }
    }

    /// The least likely of the cuts that the app suggested, as the clip that starts there. Cuts made by hand are left alone.
    var weakestCut: Clip.ID? {
        guard let source else { return nil }
        let clips = list.clips(of: source.id)
        return zip(clips, clips.dropFirst())
            .compactMap { left, right in
                source.cuts.first { left.end - 1 <= $0.time && $0.time <= right.start + 1 }.map { (id: right.id, score: $0.score) }
            }
            .min { $0.score < $1.score }?.id
    }

    /// Adds one cut and keeps the names and edges of the other songs.
    func addCut() {
        guard let source, let cut = nextCut else { return }
        let earlier = addedCuts
        var new: Clip.ID?
        edit { new = $0.split(source.id, at: cut.time) }
        if let new {
            addedCuts = earlier + [new]
            select(new, seek: true)
        }
    }

    /// What − takes away: the last cut made with +, or the least likely one.
    var cutToRemove: Clip.ID? {
        addedCuts.last { list[$0]?.source == currentSource && list.previous(of: $0) != nil } ?? weakestCut
    }

    func removeCut() {
        guard let id = cutToRemove else { return }
        let earlier = addedCuts.filter { $0 != id }
        var kept: Clip.ID?
        edit { kept = $0.joinPrevious(id) }
        addedCuts = earlier
        if let kept { select(kept) }
    }

    private static let shortestSuggestion = 15.0

    func trimSilence() {
        guard let source else { return }
        edit { $0.trimSilence(source.id, using: source.envelope) }
    }

    func apply(tracklist text: String) {
        guard let source else { return }
        let entries = TracklistParser.parse(text)
        edit {
            if entries.contains(where: { $0.time != nil }) {
                $0.divide(source.id, by: entries)
            } else {
                $0.rename(source.id, entries.map(\.name))
            }
        }
    }

    // MARK: - Saved work

    var hasWork: Bool { !sources.isEmpty || !pending.isEmpty || !separate.songs.isEmpty }
    var hasCuts: Bool { !sources.isEmpty || !pending.isEmpty }
    /// Work that must finish before the studio can change projects.
    var isBusy: Bool { queue.isRunning || isOpening || separate.isWorking }
    /// Files of the project that could not be found or read.
    var missing: [StudioProject.Source] { isOpening ? [] : pending }

    /// Brings back the last session, once per launch. Returns false when there was none.
    @discardableResult
    func restore(ffmpeg: FFmpeg) -> Bool {
        guard !hasRestored else { return false }
        do {
            let loaded = try store.load()
            hasRestored = true
            switch loaded {
            case .nothing: return false
            case .project(let project):
                open(project, document: project.document.map { URL(fileURLWithPath: $0) }, ffmpeg: ffmpeg)
            case .setAside(let file, let error):
                message = "No pude abrir tu avance. \(error.localizedDescription) Lo aparté como «\(file.lastPathComponent)», sin borrarlo."
            }
            return true
        } catch {
            // Without `hasRestored` nothing is written, so the file that could not be read stays as it is.
            saveState = .failed(error.localizedDescription)
            message = "No pude leer tu avance guardado: \(error.localizedDescription)"
            return true
        }
    }

    func openDocument(_ file: URL, ffmpeg: FFmpeg) {
        guard !isBusy else { return }
        section = .cut
        do {
            let data = try Data(contentsOf: file)
            let project = try StudioProject(data: data)
            guard setAsideCurrentWork() else { return }
            saver.opened(file, project, data)
            open(project, document: file, ffmpeg: ffmpeg)
        } catch {
            message = "No pude abrir «\(file.lastPathComponent)». \(error.localizedDescription)"
        }
    }

    /// Writes the document that is open, and keeps what it had as a version.
    func saveDocument() {
        guard let document else { return }
        write(to: document, .command)
    }

    /// Makes `file` the document of this work. The one that was open stays as it is.
    func saveDocument(to file: URL) {
        let before = (document, documentBookmark, projectID)
        if document != nil, document != file { projectID = UUID() }
        document = file
        documentBookmark = nil
        if !write(to: file, .replace) { (document, documentBookmark, projectID) = before }
    }

    @discardableResult
    private func write(to file: URL, _ reason: SaveWorker.Reason) -> Bool {
        let outcome = saver.saveNow(snapshot(), to: .init(file: file, bookmark: nil), reason)
        finish(outcome, isLatest: true)
        guard outcome.documentError == nil else {
            message = "No se pudo guardar el proyecto: \(outcome.documentError!)"
            return false
        }
        documentBookmark = try? file.bookmarkData()
        message = "Proyecto guardado en «\(file.lastPathComponent)». Desde ahora se guarda solo."
        rememberDocument()
        return true
    }

    /// Goes back to an earlier version. What was on screen becomes the newest version.
    func restore(_ version: SessionStore.Entry, ffmpeg: FFmpeg) {
        guard !isBusy, let document else { return }
        do {
            try store.keepVersion(snapshot())
        } catch {
            message = "No pude guardar cómo está ahora, así que no cambié nada: \(error.localizedDescription)"
            return
        }
        let (id, bookmark) = (projectID, documentBookmark)
        open(version.project, document: document, ffmpeg: ffmpeg)
        (projectID, documentBookmark) = (id, bookmark)
        refreshVersions()
        message = "Volviste a la versión de las \(version.date.formatted(date: .omitted, time: .shortened)). Lo que tenías quedó en «Versiones anteriores»."
    }

    /// Opens a job that never got a name.
    func recover(_ entry: SessionStore.Entry, ffmpeg: FFmpeg) {
        guard !isBusy, setAsideCurrentWork() else { return }
        open(entry.project, document: entry.project.document.map { URL(fileURLWithPath: $0) }, ffmpeg: ffmpeg)
        saveNow()
        // It is now the current work; the copy goes only once that is safe.
        if saveState == .saved { store.remove(entry) }
        recents.refresh()
        section = .cut
    }

    private func refreshVersions() {
        guard document != nil else { return versions = [] }
        let (store, id) = (store, projectID)
        Task { versions = await Task.detached { store.versions(of: id) }.value }
    }

    private func rememberDocument() {
        if let document { recents.add(document, snapshot()) }
    }

    /// Gives a missing file the audio that the user pointed to.
    func locate(_ id: StudioProject.Source.ID, at file: URL, ffmpeg: FFmpeg) {
        guard let saved = missing.first(where: { $0.id == id }) else { return }
        let generation = generation
        loading += 1
        Task {
            defer { loading -= 1 }
            if await load(saved, from: file, ffmpeg: ffmpeg, generation: generation) { show(id) }
        }
    }

    private func open(_ project: StudioProject, document: URL?, ffmpeg: FFmpeg) {
        reset()
        resume = project
        isOpening = true
        pending = project.sources
        settings = project.settings
        self.document = document
        documentBookmark = document.flatMap { try? $0.bookmarkData() }
        projectID = project.id ?? UUID()
        refreshVersions()
        separate.open(project.separations ?? [])
        let generation = generation
        loading += 1
        let reading = Task {
            defer { loading -= 1 }
            for saved in project.sources {
                if let file = saved.locate() { await load(saved, from: file, ffmpeg: ffmpeg, generation: generation) }
            }
            guard generation == self.generation else { return }
            isOpening = false
            resume = nil
            if let id = sources.first(where: { $0.id == project.currentSource })?.id ?? sources.first?.id {
                show(id)
                if let clip = list[project.selection], clip.source == id { select(clip.id) }
                if id == project.currentSource {
                    if project.viewLength > 0 { setViewport(start: project.viewStart, length: project.viewLength) }
                    player.seek(to: project.playhead)
                }
            }
            if message == nil, !sources.isEmpty { message = "Listo para seguir: \(list.clips.count) canciones." }
            rememberDocument()
        }
        tasks.append(reading)
    }

    /// Reads the audio of a saved source and puts its songs back as they were.
    @discardableResult
    private func load(_ saved: StudioProject.Source, from file: URL, ffmpeg: FFmpeg, generation: Int) async -> Bool {
        do {
            let analysis = try await ffmpeg.analysis(of: file)
            let bookmark = await Self.bookmark(of: file)
            guard generation == self.generation, pending.contains(where: { $0.id == saved.id }) else { return false }
            guard Self.matches(saved, analysis.envelope) else {
                message = "«\(file.lastPathComponent)» no dura lo mismo que el audio del proyecto, así que no le puse los cortes."
                return false
            }
            bringBack(saved, file, analysis, bookmark)
            return true
        } catch {
            if generation == self.generation { message = "No se pudo abrir \(file.lastPathComponent): \(error.localizedDescription)" }
            return false
        }
    }

    private static func matches(_ saved: StudioProject.Source, _ envelope: Envelope) -> Bool {
        abs(saved.duration - envelope.duration) < 1
    }

    private func bringBack(_ saved: StudioProject.Source, _ file: URL, _ analysis: Analysis, _ bookmark: Data?) {
        undoStack = []
        redoStack = []
        editKey = nil
        sources.append(AudioSource(id: saved.id, url: file, bookmark: bookmark ?? saved.bookmark, envelope: analysis.envelope, cuts: analysis.cuts))
        list.addSource(saved.id, duration: saved.duration, clips: saved.clips)
        pending.removeAll { $0.id == saved.id }
    }

    private func snapshot() -> StudioProject {
        let open = sources.map { source in
            StudioProject.Source(id: source.id, url: source.url, bookmark: source.bookmark, duration: source.envelope.duration,
                                 clips: list.clips(of: source.id))
        }
        var project = StudioProject(
            sources: open + pending, settings: settings, currentSource: resume?.currentSource ?? currentSource,
            selection: resume?.selection ?? selection, playhead: resume?.playhead ?? player.time,
            viewStart: resume?.viewStart ?? viewport.start, viewLength: resume?.viewLength ?? viewport.length,
            document: document?.path, id: projectID, separations: separate.songs)
        project.wave = sources.first?.envelope.thumbnail ?? resume?.wave
        return project
    }

    private func scheduleSave() {
        guard hasRestored else { return }
        changes += 1
        if hasWork, saveState != .pending { saveState = .pending }
        guard saving == nil else { return }
        saving = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            saving = nil
            let (written, generation) = (changes, generation)
            let outcome = await saver.save(hasWork ? snapshot() : nil, to: savedDocument)
            // What came before belongs to a job that is no longer on screen.
            guard generation == self.generation else { return }
            finish(outcome, isLatest: written == changes)
        }
    }

    private var savedDocument: SaveWorker.Document? { document.map { .init(file: $0, bookmark: documentBookmark) } }

    /// Before the session of the last launch is read there is nothing to save, and writing would erase it.
    @discardableResult
    func saveNow() -> Bool {
        saving?.cancel()
        saving = nil
        guard hasRestored else { return !(isUnread && hasWork) }
        let outcome = saver.saveNow(hasWork ? snapshot() : nil, to: savedDocument)
        finish(outcome, isLatest: true)
        return outcome.isSaved
    }

    private func finish(_ outcome: SaveWorker.Outcome, isLatest: Bool) {
        isSafeInDocument = isLatest && document != nil && outcome.documentError == nil
        if let file = outcome.document {
            document = file
            documentBookmark = try? file.bookmarkData()
            rememberDocument()
        }
        if let error = outcome.sessionError ?? outcome.documentError {
            saveState = .failed(error)
        } else if isLatest {
            saveState = hasWork ? .saved : .none
        }
        if outcome.keptVersion { refreshVersions() }
    }

    /// The saved session is there but could not be read. Nothing is written over it.
    private var isUnread: Bool {
        if case .failed = saveState { return true }
        return false
    }

    /// Returns false, and changes nothing, when the work on screen could not be kept.
    private func setAsideCurrentWork() -> Bool {
        guard hasWork else { return true }
        if document != nil, saveNow() {
            rememberDocument()
            return true
        }
        do {
            try store.keepUnnamed(snapshot())
            recents.refresh()
            return true
        } catch {
            message = "No pude guardar tu trabajo, así que lo dejé como estaba: \(error.localizedDescription)"
            return false
        }
    }

    // MARK: - Viewport

    func zoom(by factor: Double, around anchor: Double) {
        guard let duration = source?.envelope.duration else { return }
        let length = min(max(viewport.length / factor, min(0.5, duration)), duration)
        let ratio = (anchor - viewport.start) / viewport.length
        setViewport(start: anchor - ratio * length, length: length)
    }

    /// Around the playhead when it is in view.
    func zoom(by factor: Double) {
        let range = viewport.range
        zoom(by: factor, around: range.contains(player.time) ? player.time : (range.lowerBound + range.upperBound) / 2)
    }

    func scroll(by seconds: Double) { setViewport(start: viewport.start + seconds, length: viewport.length) }

    func center(on time: Double) { setViewport(start: time - viewport.length / 2, length: viewport.length) }

    func showAll() { setViewport(start: 0, length: source?.envelope.duration ?? 1) }

    func zoomToSelection() {
        guard let clip = selectedClip else { return }
        setViewport(start: clip.start - clip.length * 0.06, length: clip.length * 1.12)
    }

    private func reveal(_ range: Range<Double>) {
        if !viewport.range.overlaps(range) { center(on: range.lowerBound + viewport.length * 0.4) }
    }

    private func setViewport(start: Double, length: Double) {
        let duration = source?.envelope.duration ?? 1
        let length = min(length, duration)
        let new = Viewport(start: min(max(0, start), duration - length), length: length)
        if new != viewport { viewport = new }
    }

    // MARK: - Listening

    /// What the preview should contain right now. The view watches it for changes.
    var previewRequest: RenderRequest? {
        guard let clip = settledClip, let source = sources.first(where: { $0.id == clip.source }) else { return nil }
        var request = RenderRequest(source: source.url, range: clip.range, fadeIn: clip.fadeIn, fadeOut: clip.fadeOut, settings: settings)
        request.settings.target += clip.trim
        return request
    }

    func refreshPreview(ffmpeg: FFmpeg?) {
        rendering?.cancel()
        player.clip = selectedClip?.range
        guard let ffmpeg, let request = previewRequest else {
            stopRendering()
            forgetPreview()
            return
        }
        if let known = cache.first(where: { $0.request == request }) {
            stopRendering()
            use(known.preview, start: request.range.lowerBound)
            return
        }
        // While only the sound changes, the previous version keeps playing until the new one is ready.
        if shownRange != request.range || shownSource != request.source {
            forgetPreview()
        }
        guard player.hearsResult || request.range.upperBound - request.range.lowerBound <= Self.automaticPreviewLimit else { return stopRendering() }
        if !isRendering { isRendering = true }
        rendering = Task {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("Pista-\(UUID().uuidString).wav")
            do {
                try await Task.sleep(for: .milliseconds(350))
                let result = try await ffmpeg.render(request, to: file)
                let envelope = try await ffmpeg.envelope(of: file)
                try Task.checkCancellation()
                let preview = Preview(file: file, envelope: envelope, result: result)
                cache.append((request, preview))
                if cache.count > 8 { try? FileManager.default.removeItem(at: cache.removeFirst().preview.file) }
                use(preview, start: request.range.lowerBound)
                isRendering = false
            } catch {
                try? FileManager.default.removeItem(at: file)
                guard !Task.isCancelled else { return }
                isRendering = false
                message = "No se pudo preparar el resultado: \(error.localizedDescription)"
            }
        }
    }

    private func stopRendering() { if isRendering { isRendering = false } }

    private func forgetPreview() {
        if preview != nil { preview = nil }
        if player.hasResult { player.clearResult() }
    }

    @ObservationIgnored private var shownRange: Range<Double>?
    @ObservationIgnored private var shownSource: URL?

    private func use(_ preview: Preview, start: Double) {
        self.preview = preview
        shownRange = selectedClip?.range
        shownSource = source?.url
        player.setResult(preview.file, start: start)
        updateMatching()
    }

    private func updateMatching() {
        guard matchesLoudness, let result = preview?.result,
              let before = result.before.integrated, let after = result.after.integrated else {
            player.setMatching(difference: nil)
            return
        }
        player.setMatching(difference: after - before)
    }

    /// Uses the loudness of a file the user already likes as the common target.
    func matchReference(_ file: URL, ffmpeg: FFmpeg) {
        Task {
            do {
                let request = RenderRequest(source: file, range: 0..<360_000, settings: MasterSettings(enabled: false))
                guard let level = try await ffmpeg.loudness(request).integrated else {
                    message = "Ese audio es muy corto o está en silencio; elige otro."
                    return
                }
                settings.target = (level * 10).rounded() / 10
                settings.enabled = true
                referenceName = file.deletingPathExtension().lastPathComponent
            } catch {
                message = "No se pudo medir ese audio: \(error.localizedDescription)"
            }
        }
    }

    /// Takes one song, and only its stretch, to be separated.
    func separateClip(_ id: Clip.ID) {
        guard let clip = list[id], let source = sources.first(where: { $0.id == clip.source }) else { return }
        let number = (list.clips(of: source.id).firstIndex { $0.id == id } ?? 0) + 1
        separate.choose(source.url, range: clip.range, name: clip.name.isEmpty ? "\(source.name) \(number)" : clip.name)
        section = .separate
    }

    /// Name of the folder for what comes out of this project.
    var exportName: String? { document?.deletingPathExtension().lastPathComponent }

    // MARK: - Export

    func export(format: AudioFormat, folder: URL, ffmpeg: FFmpeg) {
        player.pause()
        let chosen = list.clips.filter(\.included)
        var numbers: [AudioSource.ID: Int] = [:]
        let jobs: [ExportQueue.Job] = chosen.compactMap { clip in
            guard let source = sources.first(where: { $0.id == clip.source }) else { return nil }
            let number = numbers[clip.source, default: 0] + 1
            numbers[clip.source] = number
            var request = RenderRequest(
                source: source.url, range: clip.range,
                name: FileNaming.fileName(clip.name, fallback: "\(source.name) \(number)"),
                number: number, album: source.name, format: format,
                fadeIn: clip.fadeIn, fadeOut: clip.fadeOut, settings: settings)
            request.settings.target += clip.trim
            return ExportQueue.Job(id: clip.id, request: request)
        }
        // Each project, or each audio, has its own folder.
        let album = exportName ?? (numbers.count == 1 ? jobs.first?.request.album : nil)
        let destination = folder.appending(path: FileNaming.fileName(album ?? "Emparejados", fallback: "Canciones"), directoryHint: .isDirectory)
        queue.start(jobs, ffmpeg: ffmpeg, folder: destination)
    }

    func cleanUp() {
        rendering?.cancel()
        queue.cancel()
        separate.cleanUp()
        cache.forEach { try? FileManager.default.removeItem(at: $0.preview.file) }
    }
}
