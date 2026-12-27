import PistaCore
import SwiftUI

// Controls shared by every screen. All of them show hover, pressed, focus and disabled states.

struct AppButtonStyle: ButtonStyle {
    enum Kind { case primary, normal, quiet }

    var kind = Kind.normal
    var isLarge = false
    /// For buttons that stay on, such as repeat.
    var isOn = false

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, style: self) }

    private struct Face: View {
        let configuration: Configuration
        let style: AppButtonStyle

        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reducesMotion
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(style.isLarge ? Theme.Fonts.title : Theme.Fonts.label.weight(.medium))
                .foregroundStyle(foreground)
                .lineLimit(1)
                .padding(.horizontal, style.kind == .quiet ? 5 : style.isLarge ? 16 : 10)
                .frame(minWidth: style.kind == .quiet ? 26 : nil, minHeight: style.isLarge ? 34 : 26)
                .background(background, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(style.kind == .normal ? Theme.line : .clear))
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.control))
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { isHovered = $0 }
                .animation(reducesMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        }

        private var foreground: Color {
            switch style.kind {
            // Dark on the indigo: its contrast is 6 to 1, and that of white is 3.6.
            case .primary: Color(nsColor: Ink.well)
            case .normal: Theme.text
            case .quiet: style.isOn ? Theme.accent : Theme.text
            }
        }

        private var background: Color {
            let isActive = isHovered && isEnabled
            return switch style.kind {
            case .primary: configuration.isPressed ? Theme.accent.mixed(with: .black, 0.2) : isActive ? Theme.accent.mixed(with: .white, 0.18) : Theme.accent
            case .normal: configuration.isPressed ? Theme.well : isActive ? Theme.raised.mixed(with: .white, 0.1) : Theme.raised
            case .quiet: configuration.isPressed ? Theme.well : isActive ? Theme.raised : style.isOn ? Theme.accent.opacity(0.16) : .clear
            }
        }
    }
}

extension ButtonStyle where Self == AppButtonStyle {
    static var app: AppButtonStyle { AppButtonStyle() }
    static var primary: AppButtonStyle { AppButtonStyle(kind: .primary) }
    static var quiet: AppButtonStyle { AppButtonStyle(kind: .quiet) }
    static func app(_ kind: AppButtonStyle.Kind, isLarge: Bool = false, isOn: Bool = false) -> AppButtonStyle {
        AppButtonStyle(kind: kind, isLarge: isLarge, isOn: isOn)
    }
}

extension Color {
    func mixed(with other: Color, _ amount: Double) -> Color {
        Color(nsColor: NSColor(self).blended(withFraction: amount, of: NSColor(other)) ?? NSColor(self))
    }
}

/// A choice between a few options that are all in view.
struct Segments<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let isSelected = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.label)
                        .font(Theme.Fonts.label.weight(.medium))
                        .foregroundStyle(isSelected ? Theme.text : Theme.secondary)
                        .padding(.horizontal, 10).frame(height: 22)
                        .background(isSelected ? Theme.raised.mixed(with: .white, 0.1) : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.Radius.control + 1))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control + 1).strokeBorder(Theme.line))
        .opacity(isEnabled ? 1 : 0.4)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// The dark box where something is typed.
struct FieldBox: ViewModifier {
    var isFocused: Bool
    var height: CGFloat = 26

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .padding(.horizontal, 8).frame(height: height)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control)
                .strokeBorder(isFocused ? Theme.accent : Theme.line, lineWidth: isFocused ? 2 : 1))
    }
}

extension View {
    func fieldBox(isFocused: Bool, height: CGFloat = 26) -> some View { modifier(FieldBox(isFocused: isFocused, height: height)) }
}

/// Every symbol of a row takes the same space, so that the buttons have the same height.
struct AppLabelStyle: LabelStyle {
    var showsTitle = true

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 12, weight: .medium)).frame(width: 16, height: 16)
            if showsTitle { configuration.title }
        }
    }
}

/// The sign of the app: the bars of a wave with a cut in the middle.
struct Mark: View {
    var color = Theme.accent

    private static let heights: [CGFloat] = [0.36, 0.72, 1, 0.72, 0.36]

    var body: some View {
        Canvas { context, size in
            let step = size.width / CGFloat(Self.heights.count)
            for (index, height) in Self.heights.enumerated() {
                let isCut = index == 2
                let bar = CGRect(x: (CGFloat(index) + 0.2) * step, y: size.height * (1 - height) / 2, width: step * 0.6, height: size.height * height)
                context.fill(Path(roundedRect: bar, cornerRadius: step * 0.3), with: .color(isCut ? Theme.coral : color))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Small drawing of a whole audio, made of bars.
struct WaveThumbnail: View {
    let wave: Data?
    var color = Theme.accent

    var body: some View {
        Canvas { context, size in
            let values = wave.map { [UInt8]($0) } ?? []
            let count = max(1, Int(size.width / 4))
            var path = Path()
            for index in 0..<count {
                let value = values.isEmpty ? 0 : CGFloat(values[index * values.count / count]) / 255
                let height = max(2, value * size.height)
                path.addRoundedRect(in: CGRect(x: CGFloat(index) * 4, y: (size.height - height) / 2, width: 2.5, height: height), cornerSize: CGSize(width: 1.2, height: 1.2))
            }
            context.fill(path, with: .color(color))
        }
        .accessibilityHidden(true)
    }
}

/// A line about something that needs attention, with what can be done about it.
struct Notice<Actions: View>: View {
    let symbol: String
    let text: String
    /// Coral is kept for what needs attention.
    var isProblem = true
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(isProblem ? Theme.coral : Theme.secondary)
            Text(text).font(Theme.Fonts.label).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            actions
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .panel()
    }
}
