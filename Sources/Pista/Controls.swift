import SwiftUI

/// Rotary control from 0 to 1. Drag up or down to turn it; double-click to reset.
struct Knob: View {
    let title: String
    let help: String
    @Binding var value: Double

    @State private var initial: Double?

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                arc(1).stroke(Theme.well, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                arc(value).stroke(Theme.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                Circle()
                    .fill(Theme.raised)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.1)))
                    .padding(9)
                Capsule().fill(.white).frame(width: 2.5, height: 10).offset(y: -13)
                    .rotationEffect(.degrees(-135 + 270 * value))
            }
            .frame(width: 58, height: 58)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    let start = initial ?? value
                    initial = start
                    value = min(max(0, start - drag.translation.height / 140), 1)
                }
                .onEnded { _ in initial = nil })
            .onTapGesture(count: 2) { value = 0 }
            Text(title).font(Theme.Fonts.caption)
            Text("\(Int((value * 100).rounded()))").font(Theme.Fonts.caption).monospacedDigit().foregroundStyle(Theme.secondary)
        }
        .help(help + " Arrastra hacia arriba o abajo; doble clic para ponerlo en cero.")
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue("\(Int((value * 100).rounded())) por ciento")
        .accessibilityAdjustableAction { direction in
            value = min(max(0, value + (direction == .increment ? 0.05 : -0.05)), 1)
        }
    }

    private func arc(_ amount: Double) -> some Shape {
        Circle().inset(by: 3).trim(from: 0, to: 0.75 * amount).rotation(.degrees(135))
    }
}

/// Horizontal slider. The thumb of the system one is sometimes not drawn when a popover opens on macOS 26.
struct FineSlider: View {
    /// While true, the arrow keys belong to a slider and not to the transport.
    static private(set) var hasFocus = false

    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// How far one press of an arrow key goes.
    let step: Double
    var unit = ""
    var onEnd: () -> Void = {}

    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFocused: Bool

    private static let thumb: CGFloat = 14

    var body: some View {
        GeometryReader { geometry in
            let travel = max(geometry.size.width - Self.thumb, 1)
            let position = (clamped(value) - range.lowerBound) / (range.upperBound - range.lowerBound) * travel
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.16)).frame(height: 4)
                Capsule().fill(Theme.accent).frame(width: position + Self.thumb / 2, height: 4)
                Circle().fill(Color(white: 0.93)).frame(width: Self.thumb, height: Self.thumb)
                    .overlay(Circle().strokeBorder(Theme.accent, lineWidth: isFocused ? 3 : 0))
                    .shadow(color: .black.opacity(0.5), radius: 1.5, y: 1)
                    .offset(x: position)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    value = clamped(range.lowerBound + (drag.location.x - Self.thumb / 2) / travel * (range.upperBound - range.lowerBound))
                }
                .onEnded { _ in onEnd() })
        }
        .frame(height: 18)
        .opacity(isEnabled ? 1 : 0.45)
        .focusable(isEnabled, interactions: .activate)
        .focusEffectDisabled()
        .focused($isFocused)
        .onChange(of: isFocused) { _, focused in Self.hasFocus = focused }
        .onDisappear { if isFocused { Self.hasFocus = false } }
        .onMoveCommand { direction in
            switch direction {
            case .left, .down: move(-step)
            case .right, .up: move(step)
            @unknown default: break
            }
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue("\(value.formatted(.number.precision(.fractionLength(0...1)))) \(unit)")
        .accessibilityAdjustableAction { move($0 == .increment ? step : -step) }
    }

    private func clamped(_ value: Double) -> Double { min(max(value, range.lowerBound), range.upperBound) }

    private func move(_ amount: Double) {
        value = clamped(value + amount)
        onEnd()
    }
}

/// Text field for a time. It applies what was typed on Return or when it loses focus.
struct TimeField: View {
    let label: String
    let time: Double
    let change: (Double) -> Void

    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(label).font(Theme.Fonts.label).foregroundStyle(Theme.secondary)
            Spacer()
            TextField(label, text: $text)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .font(Theme.Fonts.label)
                .fieldBox(isFocused: isFocused, height: 24)
                .frame(width: 96)
                .focused($isFocused)
                .onSubmit(apply)
            Stepper(label, onIncrement: { change(time + 0.01) }, onDecrement: { change(time - 0.01) })
                .labelsHidden()
                .help("Mueve una centésima de segundo")
        }
        .onAppear { text = Clock.text(time) }
        .onChange(of: time) { _, new in text = Clock.text(new) }
        .onChange(of: isFocused) { _, focused in if !focused { apply() } }
    }

    private func apply() {
        if text != Clock.text(time), let typed = Clock.seconds(text) { change(typed) }
        text = Clock.text(time)
    }
}
