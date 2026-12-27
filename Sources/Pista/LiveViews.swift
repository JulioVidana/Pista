import AppKit
import SwiftUI

/// Views that change many times a second. They follow the model by themselves, so SwiftUI does not lay out the window again each time.
class LiveView: NSView {
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ size: NSSize) {
        guard size != frame.size else { return }
        super.setFrameSize(size)
        needsDisplay = true
    }

    /// Runs `read` soon, and again after anything that it read has changed. It never runs right away: SwiftUI watches
    /// what is read while it makes a view, and would then update the view on its own every time.
    func follow(_ read: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard self != nil else { return }
            withObservationTracking(read) { [weak self] in
                // Called before the change, so it waits for the next turn to read the new value.
                MainActor.assumeIsolated { self?.follow(read) }
            }
        }
    }

    /// Moves layers without the animation they have by default.
    static func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

/// Position of the playhead, in large figures.
struct TimeDisplay: NSViewRepresentable {
    let time: @MainActor () -> Double

    func makeNSView(context: Context) -> NSView { Display(time) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Display: LiveView {
        private var text = ""
        private static let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 24, weight: .medium), .foregroundColor: Ink.text,
        ]

        init(_ time: @escaping @MainActor () -> Double) {
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.staticText)
            setAccessibilityLabel("Posición")
            follow { [weak self] in
                let text = Clock.text(time())
                guard let self, text != self.text else { return }
                self.text = text
                needsDisplay = true
            }
        }

        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 30) }
        override func accessibilityValue() -> Any? { text }
        override func draw(_ rect: NSRect) { (text as NSString).draw(at: NSPoint(x: 0, y: 0), withAttributes: Self.attributes) }
    }
}

/// Level meter from -48 to 0 dBFS, with a row for each channel.
struct LevelMeter: NSViewRepresentable {
    let levels: @MainActor () -> [StudioPlayer.Level]

    func makeNSView(context: Context) -> NSView { Meter(levels) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Meter: LiveView {
        private var levels: [StudioPlayer.Level] = []
        private static let barWidth: CGFloat = 3
        private static let gap: CGFloat = 2

        init(_ read: @escaping @MainActor () -> [StudioPlayer.Level]) {
            super.init(frame: .zero)
            follow { [weak self] in
                let levels = read()
                guard let self, levels != self.levels else { return }
                self.levels = levels
                needsDisplay = true
            }
        }

        /// Small bars, as in the icon. The last ones, close to clipping, are coral.
        override func draw(_ rect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            let height = (bounds.height - 4 * CGFloat(max(levels.count - 1, 0))) / CGFloat(max(levels.count, 1))
            let step = Self.barWidth + Self.gap
            let count = Int((bounds.width + Self.gap) / step)
            func bar(_ level: Float) -> Int { Int(CGFloat(min(max((level + 48) / 48, 0), 1)) * CGFloat(count)) }
            for (index, level) in levels.enumerated() {
                let (body, peak) = (bar(level.rms), bar(level.peak))
                var bars: (off: [CGRect], on: [CGRect], hot: [CGRect]) = ([], [], [])
                for position in 0..<count {
                    let frame = CGRect(x: CGFloat(position) * step, y: CGFloat(index) * (height + 4), width: Self.barWidth, height: height)
                    if position < body || (peak > 0 && position == peak - 1) {
                        if position >= count * 15 / 16 { bars.hot.append(frame) } else { bars.on.append(frame) }
                    } else {
                        bars.off.append(frame)
                    }
                }
                for (frames, color) in [(bars.off, Ink.raised), (bars.on, Ink.accent), (bars.hot, Ink.coral)] {
                    context.setFillColor(color.cgColor)
                    context.fill(frames)
                }
            }
        }
    }
}

/// Ticks and times, at a distance that suits the zoom.
@MainActor
enum TimeRuler {
    private static var texts: [String: CTLine] = [:]

    static func draw(_ context: CGContext, _ area: CGRect, _ visible: Range<Double>) {
        context.setFillColor(Ink.panel.cgColor)
        context.fill(area)
        let length = visible.upperBound - visible.lowerBound
        let steps: [Double] = [0.05, 0.1, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]
        let step = steps.first { $0 / length * area.width >= 76 } ?? 7200
        var (large, small): ([CGRect], [CGRect]) = ([], [])
        var tick = (visible.lowerBound / step).rounded(.down)
        while tick * step < visible.upperBound {
            let x = (tick * step - visible.lowerBound) / length * area.width
            large.append(CGRect(x: x, y: area.maxY - 10, width: 1, height: 10))
            for minor in 1..<5 { small.append(CGRect(x: x + CGFloat(minor) * step / 5 / length * area.width, y: area.maxY - 5, width: 1, height: 5)) }
            let text = step < 1 ? Clock.text(tick * step) : String(Clock.text(tick * step).dropLast(3))
            if x > -4 {
                context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                context.textPosition = CGPoint(x: x + 4, y: area.maxY - 12)
                CTLineDraw(line(text), context)
            }
            tick += 1
        }
        context.setFillColor(CGColor(gray: 1, alpha: 0.35))
        context.fill(large)
        context.setFillColor(CGColor(gray: 1, alpha: 0.18))
        context.fill(small)
    }

    private static func line(_ text: String) -> CTLine {
        if let known = texts[text] { return known }
        if texts.count > 600 { texts = [:] }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular), .foregroundColor: Ink.secondary,
        ]))
        texts[text] = line
        return line
    }
}
