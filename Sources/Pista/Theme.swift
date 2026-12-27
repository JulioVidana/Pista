import AppKit
import PistaCore
import SwiftUI

/// The whole look of the app: graphite surfaces, the indigo of the icon, and coral for the playhead and for what needs attention.
enum Theme {
    // Surfaces, from the deepest to the closest.
    static let well = Color(nsColor: Ink.well)
    static let window = Color(nsColor: Ink.window)
    static let panel = Color(nsColor: Ink.panel)
    static let raised = Color(nsColor: Ink.raised)
    static let line = Color.white.opacity(0.08)

    // Text. The dimmest one still has a contrast of 4.5 to 1 on a panel.
    static let text = Color(white: 0.93)
    static let secondary = Color(white: 0.66)
    static let tertiary = Color(white: 0.56)

    static let accent = Color(nsColor: Ink.accent)
    static let coral = Color(nsColor: Ink.coral)

    static func color(_ lane: Lane) -> Color { Color(nsColor: Ink.color(lane)) }
    static func clipColor(_ index: Int) -> Color { Color(nsColor: Ink.clip(index)) }

    /// Distances between things, in steps of 4.
    enum Space {
        static let small: CGFloat = 4
        static let medium: CGFloat = 8
        static let large: CGFloat = 12
        static let huge: CGFloat = 24
    }

    enum Radius {
        static let control: CGFloat = 6
        static let panel: CGFloat = 10
    }

    enum Fonts {
        static let display = Font.system(size: 22, weight: .semibold)
        static let title = Font.system(size: 13, weight: .semibold)
        static let body = Font.system(size: 13)
        static let label = Font.system(size: 12)
        static let caption = Font.system(size: 11)
    }
}

/// The same colours for what is drawn by hand.
enum Ink {
    static let well = NSColor(srgbRed: 0.055, green: 0.057, blue: 0.068, alpha: 1)
    static let window = NSColor(srgbRed: 0.086, green: 0.088, blue: 0.102, alpha: 1)
    static let panel = NSColor(srgbRed: 0.122, green: 0.125, blue: 0.143, alpha: 1)
    static let raised = NSColor(srgbRed: 0.18, green: 0.184, blue: 0.21, alpha: 1)
    static let accent = NSColor(srgbRed: 0.49, green: 0.48, blue: 1, alpha: 1)
    static let coral = NSColor(srgbRed: 1, green: 0.45, blue: 0.38, alpha: 1)
    static let text = NSColor(white: 0.93, alpha: 1)
    static let secondary = NSColor(white: 0.66, alpha: 1)

    /// Neighbours of the indigo, far enough apart to tell one song from the next.
    private static let clips = [
        NSColor(srgbRed: 0.49, green: 0.50, blue: 1, alpha: 1),
        NSColor(srgbRed: 0.38, green: 0.66, blue: 0.90, alpha: 1),
        NSColor(srgbRed: 0.69, green: 0.55, blue: 0.93, alpha: 1),
        NSColor(srgbRed: 0.42, green: 0.71, blue: 0.75, alpha: 1),
    ]

    static func clip(_ index: Int) -> NSColor { clips[index % clips.count] }

    /// Each lane always has the same colour, whatever the others are.
    static func color(_ lane: Lane) -> NSColor {
        switch lane {
        case .vocals: accent
        case .drums: NSColor(srgbRed: 0.95, green: 0.72, blue: 0.38, alpha: 1)
        case .bass: NSColor(srgbRed: 0.38, green: 0.77, blue: 0.65, alpha: 1)
        case .guitar: NSColor(srgbRed: 0.89, green: 0.56, blue: 0.74, alpha: 1)
        case .piano, .instrumental: NSColor(srgbRed: 0.38, green: 0.68, blue: 0.92, alpha: 1)
        case .other: NSColor(srgbRed: 0.66, green: 0.67, blue: 0.75, alpha: 1)
        }
    }
}

private struct Panel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel).strokeBorder(Theme.line))
    }
}

extension View {
    func panel() -> some View { modifier(Panel()) }
}

enum Clock {
    /// `1:02:03.45`, or `2:03.45` under an hour.
    static func text(_ seconds: Double) -> String {
        let hundredths = Int((max(0, seconds) * 100).rounded())
        let (hours, minutes, rest) = (hundredths / 360_000, hundredths / 6000 % 60, hundredths % 6000)
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        let tail = "\(two(rest / 100)).\(two(rest % 100))"
        return hours > 0 ? "\(hours):\(two(minutes)):\(tail)" : "\(minutes):\(tail)"
    }

    /// Reads `83.5`, `1:23.5` or `1:02:03`.
    static func seconds(_ text: String) -> Double? {
        let parts = text.replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
        let values = parts.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard (1...3).contains(parts.count), values.count == parts.count, values.allSatisfy({ $0 >= 0 && $0.isFinite }) else { return nil }
        return values.reduce(0) { $0 * 60 + $1 }
    }
}

extension Loudness {
    var text: String { integrated.map { $0.formatted(.number.precision(.fractionLength(1))) } ?? "–" }
}
