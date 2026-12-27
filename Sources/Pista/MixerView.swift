import AppKit
import PistaCore
import SwiftUI

struct MixerTransport: View {
    let model: SeparateModel

    var body: some View {
        let player = model.player
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                Button("Ir al inicio", systemImage: "backward.end.fill") { player.seek(to: player.loops ? player.region?.lowerBound ?? 0 : 0) }
                    .buttonStyle(.quiet).help("Ir al inicio")
                Button(action: player.toggle) {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 15)).frame(width: 18, height: 18)
                }
                .buttonStyle(.app(.primary, isLarge: true)).help("Reproducir o pausar (espacio)")
                .accessibilityLabel(player.isPlaying ? "Pausar" : "Reproducir")
                Button("Repetir", systemImage: "repeat") { player.loops.toggle() }
                    .buttonStyle(.app(.quiet, isOn: player.loops)).help("Repetir (C). Arrastra sobre los tiempos para elegir qué parte.")
                    .accessibilityAddTraits(player.loops ? .isSelected : [])
            }
            .labelStyle(AppLabelStyle(showsTitle: false))
            TimeDisplay { player.time }
                .frame(width: 128, height: 30).padding(.horizontal, 12).padding(.vertical, 4)
                .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            Segments(title: "Escuchar", selection: Bindable(player).hearsOriginal, options: [(false, "Mezcla"), (true, "Original")])
                .help("Compara la mezcla con la canción original (X)")
            HStack(spacing: 6) {
                ForEach(Mix.Quick.allCases.filter { $0.isPossible(model.lanes) }) { quick in
                    let isOn = !player.hearsOriginal && model.song?.mix.matches(quick, model.lanes) == true
                    Button(quick.rawValue) { model.apply(quick) }
                        .buttonStyle(.app(isOn ? .primary : .normal)).accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            .fixedSize()
            Spacer(minLength: 0)
            LevelMeter { player.levels }.frame(minWidth: 40, maxWidth: 240).frame(height: 20)
        }
        .padding(10)
        .panel()
    }
}

/// Ruler and lanes. They share the time axis, so they are one drawing with the controls on its left.
struct StemMixer: View {
    let model: SeparateModel
    let stems: SeparateModel.Stems

    static let ruler: CGFloat = 24
    static let gap: CGFloat = 4

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: Self.gap) {
                HStack(spacing: 2) {
                    Spacer()
                    Button("Alejar", systemImage: "minus.magnifyingglass") { model.zoom(by: 0.5) }.help("Alejar (⌘−)")
                    Button("Acercar", systemImage: "plus.magnifyingglass") { model.zoom(by: 2) }.help("Acercar (⌘+), pellizcar o ⌘ y desplazar")
                    Button("Ver todo", systemImage: "arrow.left.and.right", action: model.showAll).help("Ver toda la canción (⌘0)")
                }
                .buttonStyle(.quiet).labelStyle(AppLabelStyle(showsTitle: false)).frame(height: Self.ruler - Self.gap)
                ForEach(stems.mode.lanes, id: \.self) { lane in LaneControls(model: model, lane: lane, envelope: stems.envelopes[lane]).frame(maxHeight: .infinity) }
            }
            .frame(width: 236)
            .padding(.trailing, 6)
            StemWaves(model: model, stems: stems)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.control))
        }
        .padding(8)
        .frame(maxHeight: CGFloat(stems.mode.lanes.count) * 190 + Self.ruler + 16)
        .panel()
        .frame(maxHeight: .infinity, alignment: .top)
        .id("\(stems.key)\(stems.mode.rawValue)")
    }
}

private struct LaneControls: View {
    let model: SeparateModel
    let lane: Lane
    let envelope: Envelope?

    var body: some View {
        let channel = model.song?.mix[lane] ?? .init()
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(Theme.color(lane)).frame(width: 4)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Text(lane.name).font(Theme.Fonts.title).lineLimit(1)
                    Spacer(minLength: 0)
                    toggle("M", channel.isMuted, Theme.coral, "Silenciar \(lane.name)") { model.edit { $0[lane].isMuted.toggle() } }
                    toggle("S", channel.isSolo, Theme.accent, "Solo \(lane.name)") { model.edit { $0[lane].isSolo.toggle() } }
                }
                HStack(spacing: 6) {
                    FineSlider(title: "Volumen de \(lane.name)", value: Binding(get: { channel.volume }, set: { value in model.edit { $0[lane].volume = (value * 2).rounded() / 2 } }),
                               range: Mix.volumes, step: 1, unit: "dB")
                        .onTapGesture(count: 2) { model.edit { $0[lane].volume = 0 } }
                    Text(channel.volume <= Mix.volumes.lowerBound ? "−∞" : channel.volume.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false))))
                        .font(Theme.Fonts.caption).monospacedDigit().foregroundStyle(Theme.secondary).frame(width: 34, alignment: .trailing)
                }
                .help("Doble clic para volver a 0 dB")
                LevelMeter { level(model.player) }.frame(height: 5)
            }
        }
        .padding(.vertical, 6).padding(.horizontal, 8)
        .frame(maxHeight: .infinity)
        .background(Theme.raised.opacity(0.45), in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        .contextMenu {
            Button("Volumen a 0 dB") { model.edit { $0[lane].volume = 0 } }
            Button("Dejar solo \(lane.name)") { model.edit { mix in model.lanes.forEach { mix[$0].isSolo = $0 == lane; mix[$0].isMuted = false } } }
            Button("Quitar solos y silencios") { model.apply(.all) }
        }
    }

    /// Read from the drawing of the lane, which costs nothing, instead of measuring each stem as it plays.
    private func level(_ player: StemPlayer) -> [StudioPlayer.Level] {
        guard player.isPlaying, !player.hearsOriginal, let envelope, let gain = player.gains[lane.stems[0]], gain > 0 else { return [.init()] }
        let level = envelope.level(at: player.time)
        let change = 20 * log10(gain / StemStore.headroom)
        return [.init(rms: level.rms + change, peak: level.peak + change)]
    }

    private func toggle(_ letter: String, _ isOn: Bool, _ color: Color, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(letter).font(.system(size: 11, weight: .bold)).foregroundStyle(isOn ? Color.black : Theme.secondary)
                .frame(width: 24, height: 20).background(isOn ? color : Theme.well, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct StemWaves: NSViewRepresentable {
    let model: SeparateModel
    let stems: SeparateModel.Stems

    func makeNSView(context: Context) -> StemWavesView { StemWavesView(model, stems) }
    func updateNSView(_ view: StemWavesView, context: Context) {}
}

/// The waves of all the lanes, with one ruler and one playhead.
final class StemWavesView: LiveView {
    private let model: SeparateModel
    private let stems: SeparateModel.Stems
    private let playhead = CAShapeLayer()
    private var visible: Range<Double> = 0..<1
    private var gains: [Stem: Float] = [:]
    private var region: Range<Double>?
    private var loops = false
    /// Where a drag on the ruler began.
    private var anchor: Double?
    private var isSeeking = false

    init(_ model: SeparateModel, _ stems: SeparateModel.Stems) {
        self.model = model
        self.stems = stems
        super.init(frame: .zero)
        let path = CGMutablePath()
        path.addRect(CGRect(x: -0.75, y: 8, width: 1.5, height: 3000))
        path.addLines(between: [CGPoint(x: -6, y: 6), CGPoint(x: 6, y: 6), CGPoint(x: 0, y: 16)])
        path.closeSubpath()
        playhead.path = path
        playhead.fillColor = Ink.coral.cgColor
        layer?.addSublayer(playhead)
        layer?.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Ondas de \(stems.mode.lanes.count) pistas")
        toolTip = "Arrastra sobre los tiempos para elegir qué parte se repite"
        follow { [weak self] in
            guard let self else { return }
            let player = model.player
            (visible, gains, region, loops) = (model.viewport.range, player.hearsOriginal ? [:] : player.gains, player.region, player.loops)
            needsDisplay = true
        }
        follow { [weak self] in
            guard let self else { return }
            let time = model.player.time
            let view = model.viewport
            // Turns the page when playback reaches the edge.
            if model.player.isPlaying, !isSeeking, !view.range.contains(time) { model.scroll(by: time - view.start - view.length * 0.05) }
            placePlayhead(time)
        }
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }
    private func x(_ time: Double) -> CGFloat { (time - visible.lowerBound) / (visible.upperBound - visible.lowerBound) * bounds.width }
    private func time(at x: CGFloat) -> Double { min(max(0, model.viewport.start + x / max(bounds.width, 1) * model.viewport.length), stems.duration) }

    private func placePlayhead(_ time: Double) {
        let view = model.viewport
        Self.still {
            playhead.isHidden = !view.range.contains(time)
            playhead.position = CGPoint(x: ((time - view.start) / view.length * bounds.width * scale).rounded() / scale, y: 0)
        }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        placePlayhead(model.player.time)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        playhead.contentsScale = scale
        updateVisibility()
        NotificationCenter.default.addObserver(self, selector: #selector(updateVisibility), name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }

    @objc private func updateVisibility() { model.player.isWatched = window?.occlusionState.contains(.visible) == true }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        playhead.contentsScale = scale
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ rect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, bounds.width > 1, bounds.height > StemMixer.ruler else { return }
        TimeRuler.draw(context, CGRect(x: 0, y: 0, width: bounds.width, height: StemMixer.ruler - StemMixer.gap), visible)
        if let region {
            context.setFillColor(Ink.accent.withAlphaComponent(loops ? 0.55 : 0.25).cgColor)
            context.fill(CGRect(x: x(region.lowerBound), y: 0, width: x(region.upperBound) - x(region.lowerBound), height: StemMixer.ruler - StemMixer.gap))
        }
        let lanes = stems.mode.lanes
        let height = (bounds.height - StemMixer.ruler - StemMixer.gap * CGFloat(lanes.count - 1)) / CGFloat(lanes.count)
        for (index, lane) in lanes.enumerated() {
            drawLane(context, lane, CGRect(x: 0, y: StemMixer.ruler + CGFloat(index) * (height + StemMixer.gap), width: bounds.width, height: height))
        }
        guard let region, loops else { return }
        // Dims what is not repeated.
        context.setFillColor(CGColor(gray: 0, alpha: 0.4))
        let (start, end) = (x(region.lowerBound), x(region.upperBound))
        context.fill([CGRect(x: 0, y: StemMixer.ruler, width: max(0, start), height: bounds.height), CGRect(x: end, y: StemMixer.ruler, width: max(0, bounds.width - end), height: bounds.height)])
    }

    private func drawLane(_ context: CGContext, _ lane: Lane, _ area: CGRect) {
        guard let envelope = stems.envelopes[lane] else { return }
        let count = Int((area.width * scale).rounded())
        let height = Int((area.height * scale).rounded(.down)) / 2 * 2
        let full = Float(height) / 2 - 3 * Float(scale)
        guard count > 0, full > 0 else { return }
        let space = window?.colorSpace ?? .sRGB
        let well = WaveBitmap.rgb(Ink.well, space)
        let isHeard = (gains[lane.stems[0]] ?? 0) > 0
        let color = isHeard ? WaveBitmap.rgb(Ink.color(lane), space) : well + (WaveBitmap.RGB(repeating: 1) - well) * 0.22
        let background = isHeard ? well + (color - well) * 0.08 : well
        // The wave shows the stem as it came out; the volume is in its fader.
        let columns = envelope.columns(from: visible.lowerBound, step: (visible.upperBound - visible.lowerBound) / Double(count), count: count).map {
            WaveBitmap.Column(background: background, color: color, peak: WaveBitmap.height(min($0.peak / StemStore.headroom, 1), full),
                              body: WaveBitmap.height(min($0.body / StemStore.headroom, 1), full))
        }
        guard let image = WaveBitmap.image(columns, height: height, space) else { return }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: area.minY, width: CGFloat(count) / scale, height: CGFloat(height) / scale))
    }

    // MARK: - Pointer

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(nil)
        let point = convert(event.locationInWindow, from: nil)
        if point.y < StemMixer.ruler {
            anchor = time(at: point.x)
            if event.clickCount == 2 { model.player.region = nil }
        } else {
            isSeeking = true
            model.player.seek(to: time(at: point.x))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let time = time(at: convert(event.locationInWindow, from: nil).x)
        if isSeeking { return model.player.seek(to: time) }
        guard let anchor, abs(time - anchor) / model.viewport.length * bounds.width > 4 else { return }
        region = min(anchor, time)..<max(anchor, time)
        loops = true
        needsDisplay = true
    }

    /// The player changes what it repeats only when the pointer is released.
    override func mouseUp(with event: NSEvent) {
        let time = time(at: convert(event.locationInWindow, from: nil).x)
        if let anchor {
            if abs(time - anchor) / model.viewport.length * bounds.width > 4 {
                model.player.region = min(anchor, time)..<max(anchor, time)
                model.player.loops = true
            } else if event.clickCount == 1 {
                model.player.seek(to: time)
            }
        }
        (anchor, isSeeking) = (nil, false)
    }

    override func scrollWheel(with event: NSEvent) {
        let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        let (dx, dy) = (event.scrollingDeltaX * unit, event.scrollingDeltaY * unit)
        if event.modifierFlags.contains(.command) {
            if dy != 0 { model.zoom(by: exp(Double(dy) * 0.01), around: time(at: convert(event.locationInWindow, from: nil).x)) }
        } else {
            let amount = abs(dy) > abs(dx) ? dy : dx
            if amount != 0 { model.scroll(by: -amount * model.viewport.length / max(bounds.width, 1)) }
        }
    }

    override func magnify(with event: NSEvent) {
        model.zoom(by: max(0.2, 1 + event.magnification), around: time(at: convert(event.locationInWindow, from: nil).x))
    }
}

// MARK: - Export

struct MixerFooter: View {
    let studio: StudioModel
    let home: HomeSettings

    @AppStorage("stemsFormat") private var format = AudioFormat.wav
    @State private var isChoosing = false

    private var model: SeparateModel { studio.separate }

    var body: some View {
        HStack(spacing: 12) {
            if model.isExporting { ProgressView().controlSize(.small) }
            Text(model.player.problem ?? model.message ?? "Los volúmenes se guardan con el proyecto.")
                .font(Theme.Fonts.label).foregroundStyle(Theme.secondary).lineLimit(2)
            Spacer()
            SaveStatus(model: studio)
            if !model.exported.isEmpty { Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting(model.exported) }.buttonStyle(.app) }
            if model.isExporting {
                Button("Cancelar", action: model.cancelExport).buttonStyle(.app)
            } else {
                Button("Llevar a Cortar", systemImage: "scissors", action: sendToCut).buttonStyle(.app).labelStyle(AppLabelStyle())
                    .help("Guarda la mezcla en WAV y la abre en Cortar")
                Button("Exportar", systemImage: "square.and.arrow.up") { isChoosing = true }.buttonStyle(.primary).labelStyle(AppLabelStyle())
                    .help("Guarda la mezcla o las pistas (⌘E)")
                    .popover(isPresented: $isChoosing, arrowEdge: .top) { ExportPanel(format: $format, target: studio.settings.target) { what, target in
                        isChoosing = false
                        export(what, format, target)
                    } }
            }
        }
        .frame(height: 30)
        .onChange(of: model.wantsExport) { _, wants in
            guard wants else { return }
            model.wantsExport = false
            isChoosing = !model.isExporting
        }
    }

    private func export(_ what: SeparateModel.Export, _ format: AudioFormat, _ target: Double?, then: @escaping ([URL]) -> Void = { _ in }) {
        let album = FileNaming.fileName(studio.exportName ?? model.song.map { ($0.audio.fileName as NSString).deletingPathExtension } ?? "", fallback: "Pistas")
        Task {
            guard let folder = await home.folder(.exports) else { return }
            model.export(what, format: format, target: target, folder: folder.appending(path: album, directoryHint: .isDirectory), then: then)
        }
    }

    private func sendToCut() {
        export(.mix, .wav, nil) { files in
            guard let ffmpeg = model.ffmpeg else { return }
            studio.add(files, ffmpeg: ffmpeg)
            studio.section = .cut
        }
    }
}

private struct ExportPanel: View {
    @Binding var format: AudioFormat
    let target: Double
    let export: (SeparateModel.Export, Double?) -> Void

    @AppStorage("stemsMatch") private var matches = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Formato")
                Spacer()
                Segments(title: "Formato", selection: $format, options: AudioFormat.allCases.map { ($0, $0.label) })
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Emparejar el volumen a \(target.formatted(.number.precision(.fractionLength(1)))) LUFS", isOn: $matches).toggleStyle(.checkbox)
                Text(matches ? "Cada archivo queda igual de fuerte, así que las pistas ya no suman la canción." : "Las pistas conservan su nivel: juntas suenan como la canción.")
                    .font(Theme.Fonts.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            option("Mezcla actual", "Lo que estás escuchando, en un archivo.", "Exportar mezcla", .mix)
            option("Pistas por separado", "Todas, sin los cambios de la mezcla.", "Exportar pistas", .stems)
        }
        .font(Theme.Fonts.body)
        .padding(16)
        .frame(width: 380)
        // Larger than the content, to cover the arrow too.
        .background(Theme.panel.padding(-80))
    }

    private func option(_ title: String, _ note: String, _ button: String, _ what: SeparateModel.Export) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.Fonts.title)
                Text(note).font(Theme.Fonts.caption).foregroundStyle(Theme.secondary)
            }
            Spacer()
            Button(button) { export(what, matches ? target : nil) }.buttonStyle(.primary)
        }
    }
}
