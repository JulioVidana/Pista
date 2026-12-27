import AppKit
import PistaCore
import SwiftUI

/// Ruler, waveform and clips of one file, with the whole file below.
struct WaveTimeline: View {
    let model: StudioModel
    let source: AudioSource
    let waveHeight: CGFloat

    var body: some View {
        VStack(spacing: 6) {
            Timeline(model: model, source: source)
                .frame(height: waveHeight)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel).strokeBorder(Theme.line).allowsHitTesting(false))
            Overview(model: model, source: source)
                .frame(height: 30)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.control))
                .help("Arrastra para moverte por el audio")
        }
        // Each file has its own views, which keep what they have worked out about it.
        .id(source.id)
    }

    private struct Timeline: NSViewRepresentable {
        let model: StudioModel
        let source: AudioSource
        func makeNSView(context: Context) -> TimelineView { TimelineView(model, source) }
        func updateNSView(_ view: TimelineView, context: Context) {}
    }

    private struct Overview: NSViewRepresentable {
        let model: StudioModel
        let source: AudioSource
        func makeNSView(context: Context) -> OverviewView { OverviewView(model, source) }
        func updateNSView(_ view: OverviewView, context: Context) {}
    }
}

/// Edges and fades are dragged right on the waveform.
final class TimelineView: LiveView {
    private enum Target: Equatable {
        case start(Clip.ID), end(Clip.ID), fadeIn(Clip.ID), fadeOut(Clip.ID), playhead
    }

    private static let ruler: CGFloat = 22
    private static let nameHeight: CGFloat = 20
    private static let grabDistance: CGFloat = 7

    private let model: StudioModel
    private let source: AudioSource
    private var target: Target?
    private let playhead = CAShapeLayer()

    // The cut tool. It moves on its own layers, so the wave is not drawn again with every step of the pointer.
    private let cutLine = CALayer()
    private let cutTime = CATextLayer()
    /// Last place of the pointer while it is over the view.
    private var pointer: CGPoint?
    /// Tells when Option is pressed with the pointer still.
    private var optionMonitor: Any?

    // What is on screen.
    private var visible: Range<Double> = 0..<1
    private var clips: [Clip] = []
    private var selection: Clip.ID?
    private var preview: Preview?

    /// Heights of the wave, which stay the same while only the clips change.
    private struct Shape {
        struct Key: Equatable {
            let file: URL
            let start: Double
            let length: Double
            let count: Int
        }
        let key: Key
        let columns: [WaveColumn]
    }
    private var original: Shape?
    private var result: Shape?
    private var lines: [String: CTLine] = [:]

    init(_ model: StudioModel, _ source: AudioSource) {
        self.model = model
        self.source = source
        super.init(frame: .zero)
        let path = CGMutablePath()
        path.addRect(CGRect(x: -0.75, y: 8, width: 1.5, height: 2000))
        path.addLines(between: [CGPoint(x: -6, y: 6), CGPoint(x: 6, y: 6), CGPoint(x: 0, y: 16)])
        path.closeSubpath()
        playhead.path = path
        playhead.fillColor = Ink.coral.cgColor
        layer?.addSublayer(playhead)
        cutLine.backgroundColor = .white
        cutTime.backgroundColor = .white
        cutTime.foregroundColor = Ink.well.cgColor
        cutTime.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        cutTime.fontSize = 11
        cutTime.alignmentMode = .center
        cutTime.cornerRadius = 4
        for part in [cutLine, cutTime] {
            part.isHidden = true
            layer?.addSublayer(part)
        }
        layer?.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)

        follow { [weak self] in
            guard let self else { return }
            visible = model.viewport.range
            clips = model.list.clips(of: source.id)
            selection = model.selection
            preview = model.player.hearsResult ? model.preview : nil
            needsDisplay = true
        }
        follow { [weak self] in
            guard let self else { return }
            let time = model.player.time
            _ = model.viewport
            // Turns the page when playback reaches the edge.
            if model.player.isPlaying, target == nil, !model.viewport.range.contains(time) { model.center(on: time + model.viewport.length * 0.45) }
            placePlayhead(time)
        }
        follow { [weak self] in
            guard let self else { return }
            _ = (model.viewport, model.list)
            watchOption(model.isCutting && !model.queue.isRunning)
            placeCut()
        }
    }

    override func accessibilityLabel() -> String? { "Onda de audio con \(clips.count) canciones" }

    private func placePlayhead(_ time: Double) {
        let view = model.viewport
        let x = ((time - view.start) / view.length * bounds.width * scale).rounded() / scale
        Self.still {
            playhead.isHidden = !view.range.contains(time)
            playhead.position = CGPoint(x: x, y: 0)
        }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        placePlayhead(model.player.time)
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }
    private var length: Double { visible.upperBound - visible.lowerBound }
    private func x(_ time: Double) -> CGFloat { (time - visible.lowerBound) / length * bounds.width }
    private func time(at x: CGFloat) -> Double { model.viewport.start + x / max(bounds.width, 1) * model.viewport.length }

    // MARK: - Following the window

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return watchOption(false) }
        playhead.contentsScale = scale
        cutTime.contentsScale = scale
        updateVisibility()
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateVisibility), name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }

    /// Nobody sees the playhead and the meters while the window is covered or minimised.
    @objc private func updateVisibility() { model.player.isWatched = window?.occlusionState.contains(.visible) == true }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        playhead.contentsScale = scale
        cutTime.contentsScale = scale
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ rect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, length > 0, bounds.width > 1 else { return }
        let top = Self.ruler + Self.nameHeight
        let wave = CGRect(x: 0, y: top, width: bounds.width, height: bounds.height - top)
        drawWave(context, wave)
        TimeRuler.draw(context, CGRect(x: 0, y: 0, width: bounds.width, height: Self.ruler), visible)
        for (index, clip) in clips.enumerated() where clip.range.overlaps(visible) {
            let isSelected = clip.id == selection
            let color = clip.included ? Ink.clip(index) : .gray
            let area = CGRect(x: x(clip.start), y: Self.ruler, width: x(clip.end) - x(clip.start), height: bounds.height - Self.ruler)
            drawFades(context, clip, wave: wave, isSelected: isSelected)
            drawName(context, clip, number: index + 1, area: area, color: color, isSelected: isSelected)
            if isSelected {
                context.setStrokeColor(color.cgColor)
                context.setLineWidth(1.5)
                context.stroke(area.insetBy(dx: 0.75, dy: 0.75))
            }
            context.setFillColor(CGColor(gray: 1, alpha: isSelected ? 0.9 : 0.35))
            context.fill([CGRect(x: area.minX + 2, y: wave.midY - 14, width: 2, height: 28), CGRect(x: area.maxX - 4, y: wave.midY - 14, width: 2, height: 28)])
        }
        drawDragged(context, wave)
    }

    /// Exact time of what is being dragged, next to it.
    private func drawDragged(_ context: CGContext, _ wave: CGRect) {
        let (time, text): (Double, String)
        switch target {
        case .start(let id): (time, text) = clips.first { $0.id == id }.map { ($0.start, Clock.text($0.start)) } ?? (-1, "")
        case .end(let id): (time, text) = clips.first { $0.id == id }.map { ($0.end, Clock.text($0.end)) } ?? (-1, "")
        case .fadeIn(let id): (time, text) = clips.first { $0.id == id }.map { ($0.start + $0.fadeIn, Clock.text($0.fadeIn)) } ?? (-1, "")
        case .fadeOut(let id): (time, text) = clips.first { $0.id == id }.map { ($0.end - $0.fadeOut, Clock.text($0.fadeOut)) } ?? (-1, "")
        case .playhead, nil: return
        }
        guard visible.contains(time) || time == visible.upperBound else { return }
        let line = line(text, size: 11, weight: .semibold, color: .black)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil) + 12
        let box = CGRect(x: min(max(x(time) - width / 2, 2), bounds.width - width - 2), y: wave.maxY - 26, width: width, height: 18)
        context.setFillColor(.white)
        context.addPath(CGPath(roundedRect: box, cornerWidth: 4, cornerHeight: 4, transform: nil))
        context.fillPath()
        draw(line, context, at: CGPoint(x: box.minX + 6, y: box.minY + 13))
    }

    private func shape(_ known: Shape?, _ file: URL, _ envelope: Envelope, from start: Double, count: Int) -> Shape {
        let key = Shape.Key(file: file, start: start, length: length, count: count)
        if let known, known.key == key { return known }
        return Shape(key: key, columns: envelope.columns(from: start, step: length / Double(count), count: count))
    }

    private func drawWave(_ context: CGContext, _ area: CGRect) {
        let count = Int((area.width * scale).rounded())
        let height = Int((area.height * scale).rounded(.down)) / 2 * 2
        let full = Float(height) / 2 - 6 * Float(scale)
        let shape = shape(original, source.url, source.envelope, from: visible.lowerBound, count: count)
        original = shape
        guard shape.columns.count == count, full > 0 else { return }

        // Everything outside the songs stays visible but grey: it will not be saved.
        // In the colours of the screen, so that nothing has to be converted when it is drawn.
        let space = window?.colorSpace ?? .sRGB
        let well = WaveBitmap.rgb(Ink.well, space)
        let grey = well + (WaveBitmap.RGB(repeating: 1) - well) * 0.25
        var columns = shape.columns.map {
            WaveBitmap.Column(background: well, color: grey, peak: WaveBitmap.height($0.peak, full), body: WaveBitmap.height($0.body, full))
        }
        for (index, clip) in clips.enumerated() where clip.range.overlaps(visible) {
            let isSelected = clip.id == selection
            let color = WaveBitmap.rgb(clip.included ? Ink.clip(index) : .gray, space)
            let background = well + (color - well) * (isSelected ? 0.17 : 0.07)
            // One dark pixel between songs that touch.
            let (first, last) = (max(0, Int(x(clip.start) * scale) + 1), min(count, Int(x(clip.end) * scale)))
            guard first < last else { continue }
            let range = first..<last
            var processed: [WaveColumn]?
            if isSelected, let preview {
                let shape = self.shape(result, preview.file, preview.envelope, from: visible.lowerBound - clip.start, count: count)
                result = shape
                processed = shape.columns
            }
            for column in range {
                columns[column].background = background
                columns[column].color = isSelected || processed != nil ? color : color * 0.86
                if let processed {
                    columns[column].shadow = columns[column].peak
                    columns[column].peak = WaveBitmap.height(processed[column].peak, full)
                    columns[column].body = WaveBitmap.height(processed[column].body, full)
                }
            }
        }
        guard let image = WaveBitmap.image(columns, height: height, space) else { return }
        context.setFillColor(Ink.well.cgColor)
        context.fill(area)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: area.minY, width: CGFloat(count) / scale, height: CGFloat(height) / scale))
    }

    private func drawName(_ context: CGContext, _ clip: Clip, number: Int, area: CGRect, color: NSColor, isSelected: Bool) {
        let bar = CGRect(x: area.minX + 1, y: area.minY + 1, width: area.width - 2, height: Self.nameHeight - 1)
        guard bar.width > 0 else { return }
        context.setFillColor(color.withAlphaComponent(isSelected ? 1 : 0.38).cgColor)
        context.fill(bar)
        guard bar.width > 14 else { return }
        let name = clip.name.isEmpty ? "\(number)" : "\(number)  \(clip.name)"
        let position = CGPoint(x: max(bar.minX, 0) + 6, y: bar.minY + 13.5)
        let line = line(name, size: 11, weight: .semibold, color: isSelected ? .black : .white)
        let room = bar.maxX - position.x - 3
        if CTLineGetTypographicBounds(line, nil, nil, nil) <= room {
            draw(line, context, at: position)
        } else if let short = CTLineCreateTruncatedLine(line, room, .end, self.line("…", size: 11, weight: .semibold, color: isSelected ? .black : .white)) {
            draw(short, context, at: position)
        }
    }

    private func drawFades(_ context: CGContext, _ clip: Clip, wave: CGRect, isSelected: Bool) {
        for (edge, inner) in [(clip.start, clip.start + clip.fadeIn), (clip.end, clip.end - clip.fadeOut)] {
            let (outside, inside) = (x(edge), x(inner))
            if edge != inner {
                context.setFillColor(CGColor(gray: 0, alpha: 0.5))
                context.addLines(between: [CGPoint(x: outside, y: wave.maxY), CGPoint(x: outside, y: wave.minY), CGPoint(x: inside, y: wave.minY)])
                context.fillPath()
                context.setStrokeColor(CGColor(gray: 1, alpha: 0.8))
                context.setLineWidth(1)
                context.addLines(between: [CGPoint(x: outside, y: wave.maxY), CGPoint(x: inside, y: wave.minY)])
                context.strokePath()
            }
            if isSelected {
                let center = inside + (edge == clip.start ? 7 : -7)
                context.setFillColor(.white)
                context.fillEllipse(in: CGRect(x: center - 4, y: wave.minY + 5, width: 8, height: 8))
            }
        }
    }

    // MARK: - Text

    private func line(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> CTLine {
        let key = "\(size)\(color.whiteComponentOrZero)\(text)"
        if let known = lines[key] { return known }
        if lines.count > 600 { lines = [:] }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: color,
        ]))
        lines[key] = line
        return line
    }

    private func draw(_ line: CTLine, _ context: CGContext, at point: CGPoint) {
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = point
        CTLineDraw(line, context)
    }

    // MARK: - Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        showCursor(event)
        follow(event)
    }

    override func mouseEntered(with event: NSEvent) { follow(event) }

    override func mouseExited(with event: NSEvent) {
        pointer = nil
        placeCut()
    }

    private func follow(_ event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        placeCut()
    }

    override func cursorUpdate(with event: NSEvent) { showCursor(event) }

    private func showCursor(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if model.isCutting, point.y > Self.ruler { return NSCursor.crosshair.set() }
        switch hit(point) {
        case .playhead: NSCursor.arrow.set()
        case .fadeIn, .fadeOut: NSCursor.pointingHand.set()
        case .start, .end: NSCursor.resizeLeftRight.set()
        }
    }

    /// What is under the pointer: a fade handle of the selected clip, an edge, or nothing in particular.
    private func hit(_ point: CGPoint) -> Target {
        let waveTop = Self.ruler + Self.nameHeight
        guard point.y > Self.ruler else { return .playhead }
        if let clip = model.selectedClip, clip.source == source.id, point.y > waveTop, point.y < waveTop + 18 {
            if abs(point.x - x(clip.start + clip.fadeIn) - 7) < 9 { return .fadeIn(clip.id) }
            if abs(point.x - x(clip.end - clip.fadeOut) + 7) < 9 { return .fadeOut(clip.id) }
        }
        var best: (distance: CGFloat, target: Target)?
        for clip in clips {
            // Where two clips touch, the side of the pointer decides which one is held.
            let start = abs(point.x - x(clip.start)) + (point.x < x(clip.start) ? 0.5 : 0)
            let end = abs(point.x - x(clip.end)) + (point.x > x(clip.end) ? 0.5 : 0)
            if start < Self.grabDistance, start < best?.distance ?? .infinity { best = (start, .start(clip.id)) }
            if end < Self.grabDistance, end < best?.distance ?? .infinity { best = (end, .end(clip.id)) }
        }
        return best?.target ?? .playhead
    }

    override func mouseDown(with event: NSEvent) {
        // Leaves any text field, so that the keyboard goes back to the transport.
        window?.makeFirstResponder(nil)
        guard !model.queue.isRunning else { return }
        let point = convert(event.locationInWindow, from: nil)
        if model.isCutting, point.y > Self.ruler {
            // What is on screen is what is cut.
            follow(event)
            if event.clickCount == 1 { model.split(at: cut(at: point, event.modifierFlags)) }
            return
        }
        let hit = hit(point)
        if event.clickCount == 2, hit == .playhead, point.y > Self.ruler + Self.nameHeight {
            let time = cut(at: point, event.modifierFlags)
            model.player.seek(to: time)
            return model.split(at: time)
        }
        target = hit
        switch hit {
        case .start(let id), .end(let id), .fadeIn(let id), .fadeOut(let id): model.select(id)
        case .playhead:
            if let clip = model.list.clip(at: time(at: point.x), in: source.id) { model.select(clip.id) }
        }
        move(to: point, event)
    }

    override func mouseDragged(with event: NSEvent) {
        if model.isCutting { follow(event) }
        move(to: convert(event.locationInWindow, from: nil), event)
    }

    override func mouseUp(with event: NSEvent) {
        target = nil
        needsDisplay = true
        model.endEdit()
    }

    private func move(to point: CGPoint, _ event: NSEvent) {
        guard let target else { return }
        let now = time(at: point.x)
        // Option separates two clips that touch.
        let rolling = !event.modifierFlags.contains(.option)
        switch target {
        case .playhead: model.player.seek(to: now)
        case .start(let id): model.edit(StudioModel.dragKey) { $0.setStart(id, to: now, rolling: rolling) }
        case .end(let id): model.edit(StudioModel.dragKey) { $0.setEnd(id, to: now, rolling: rolling) }
        // The handles sit 7 points inside the fade, so that grabbing one does not move it.
        case .fadeIn(let id):
            if let clip = model.list[id] { model.edit(StudioModel.dragKey) { $0.setFades(id, fadeIn: time(at: point.x - 7) - clip.start) } }
        case .fadeOut(let id):
            if let clip = model.list[id] { model.edit(StudioModel.dragKey) { $0.setFades(id, fadeOut: clip.end - time(at: point.x + 7)) } }
        }
    }

    // MARK: - Cutting

    /// Where a click cuts: a quiet point that is very close or, with Option, right under the pointer.
    private func cut(at point: CGPoint, _ flags: NSEvent.ModifierFlags) -> Double {
        // Never so far that the line would leave the pointer.
        let reach = flags.contains(.option) ? 0 : min(0.04, model.viewport.length * 8 / Double(max(bounds.width, 1)))
        return source.envelope.cutPoint(near: time(at: point.x), within: reach)
    }

    private func placeCut() {
        guard model.isCutting, !model.queue.isRunning, let pointer, pointer.y > Self.ruler, bounds.contains(pointer) else {
            if !cutLine.isHidden { Self.still { (cutLine.isHidden, cutTime.isHidden) = (true, true) } }
            return
        }
        let time = cut(at: pointer, NSEvent.modifierFlags)
        let x = ((time - model.viewport.start) / model.viewport.length * bounds.width * scale).rounded() / scale
        Self.still {
            (cutLine.isHidden, cutTime.isHidden) = (false, false)
            cutLine.frame = CGRect(x: x - 0.5, y: Self.ruler, width: 1, height: bounds.height - Self.ruler)
            cutTime.string = Clock.text(time)
            cutTime.frame = CGRect(x: x + 78 < bounds.width ? x + 6 : x - 74, y: bounds.height - 25, width: 68, height: 16)
            // Dim where there is nothing to cut.
            (cutLine.opacity, cutTime.opacity) = model.list.canSplit(source.id, at: time) ? (1, 1) : (0.35, 0.35)
        }
    }

    private func watchOption(_ isOn: Bool) {
        if isOn, optionMonitor == nil {
            if let window {
                let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
                pointer = bounds.contains(point) ? point : nil
            }
            optionMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.placeCut()
                return event
            }
        } else if !isOn, let optionMonitor {
            NSEvent.removeMonitor(optionMonitor)
            self.optionMonitor = nil
        }
    }

    // MARK: - Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard !model.queue.isRunning, point.y > Self.ruler else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let time = cut(at: point, event.modifierFlags)
        clips = model.list.clips(of: source.id)
        let hit = hit(point)
        var clip = model.list.clip(at: self.time(at: point.x), in: source.id)
        // On the edge between two songs, the first thing is to take that cut away.
        let second: Clip? = switch hit {
        case .start(let id): model.list.previous(of: id) == nil ? nil : model.list[id]
        case .end(let id): model.list.next(of: id)
        default: nil
        }
        if let second {
            clip = clip ?? second
            menu.addItem(MenuAction("Quitar esta división") { [model] in model.joinPrevious(second.id) })
            menu.addItem(.separator())
        }
        menu.addItem(MenuAction("Dividir aquí, en \(Clock.text(time))", isEnabled: model.list.canSplit(source.id, at: time)) { [model] in model.split(at: time) })
        guard let clip else { return menu }
        model.select(clip.id)
        let next = model.list.next(of: clip.id)
        menu.addItem(.separator())
        menu.addItem(MenuAction("Unir con la anterior", isEnabled: model.list.previous(of: clip.id) != nil) { [model] in model.joinPrevious(clip.id) })
        menu.addItem(MenuAction("Unir con la siguiente", isEnabled: next != nil) { [model] in if let next { model.joinPrevious(next.id) } })
        menu.addItem(.separator())
        menu.addItem(MenuAction("Separar en pistas…") { [model] in model.separateClip(clip.id) })
        menu.addItem(.separator())
        menu.addItem(MenuAction("Quitar esta canción") { [model] in model.remove(clip.id) })
        return menu
    }

    override func scrollWheel(with event: NSEvent) {
        let unit: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        let (dx, dy) = (event.scrollingDeltaX * unit, event.scrollingDeltaY * unit)
        let anchor = time(at: convert(event.locationInWindow, from: nil).x)
        if event.modifierFlags.contains(.command) {
            if dy != 0 { model.zoom(by: exp(Double(dy) * 0.01), around: anchor) }
        } else {
            let amount = abs(dy) > abs(dx) ? dy : dx
            if amount != 0 { model.scroll(by: -amount * model.viewport.length / max(bounds.width, 1)) }
        }
    }

    override func magnify(with event: NSEvent) {
        model.zoom(by: max(0.2, 1 + event.magnification), around: time(at: convert(event.locationInWindow, from: nil).x))
    }
}

private extension NSColor {
    /// Enough to tell apart the few colours used for text.
    var whiteComponentOrZero: CGFloat { usingColorSpace(.genericGray)?.whiteComponent ?? 0 }
}

/// The whole file, with a frame around the part shown above.
final class OverviewView: LiveView {
    private let model: StudioModel
    private let source: AudioSource
    private let frameLayer = CALayer()

    init(_ model: StudioModel, _ source: AudioSource) {
        self.model = model
        self.source = source
        super.init(frame: .zero)
        frameLayer.backgroundColor = Ink.accent.withAlphaComponent(0.18).cgColor
        frameLayer.borderColor = Ink.accent.cgColor
        frameLayer.borderWidth = 1.5
        frameLayer.cornerRadius = 5
        layer?.addSublayer(frameLayer)
        follow { [weak self] in
            _ = model.viewport
            self?.placeFrame()
        }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        placeFrame()
    }

    private func placeFrame() {
        let (view, duration) = (model.viewport, source.envelope.duration)
        guard duration > 0 else { return }
        Self.still {
            frameLayer.frame = CGRect(x: view.start / duration * bounds.width + 1, y: 1,
                                      width: max(6, view.length / duration * bounds.width) - 2, height: bounds.height - 2)
        }
    }

    override func draw(_ rect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, bounds.width > 1 else { return }
        context.setFillColor(Ink.well.cgColor)
        context.fill(bounds)
        // Thin bars, as in the icon. The highest one fills the height.
        let step: CGFloat = 3
        let count = Int(bounds.width / step)
        let heights = source.envelope.columns(from: 0, step: source.envelope.duration / Double(count), count: count).map(\.peak)
        let highest = max(heights.max() ?? 1, 0.05)
        context.setFillColor(CGColor(gray: 1, alpha: 0.42))
        context.fill(heights.enumerated().map { index, value in
            let height = max(1, CGFloat(pow(value / highest, 0.8)) * (bounds.height - 6))
            return CGRect(x: CGFloat(index) * step, y: (bounds.height - height) / 2, width: 2, height: height)
        })
    }

    override func mouseDown(with event: NSEvent) { go(event) }
    override func mouseDragged(with event: NSEvent) { go(event) }

    private func go(_ event: NSEvent) {
        model.center(on: convert(event.locationInWindow, from: nil).x / max(bounds.width, 1) * source.envelope.duration)
    }
}

/// A menu item that runs a closure.
private final class MenuAction: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, isEnabled: Bool = true, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
        self.isEnabled = isEnabled
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    @objc private func choose() { run() }
}
