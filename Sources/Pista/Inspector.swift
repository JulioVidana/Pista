import PistaCore
import SwiftUI

/// Settings of the selected song and of the sound shared by all of them.
struct Inspector: View {
    @Bindable var model: StudioModel
    let ffmpeg: FFmpeg?

    var body: some View {
        // Side by side, so that the tone knobs are in view without scrolling.
        HStack(alignment: .top, spacing: 10) {
            column(width: 272) {
                if let clip = model.settledClip {
                    song(clip)
                    Theme.line.frame(height: 1)
                }
                comparison
            }
            column(width: 262) { sound }
        }
        .disabled(model.queue.isRunning)
    }

    private func column(width: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12, content: content).padding(12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: width)
        .panel()
    }

    private func song(_ clip: Clip) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Esta canción").font(Theme.Fonts.title)
            TimeField(label: "Inicio", time: clip.start) { time in model.edit("start") { $0.setStart(clip.id, to: time) } }
            TimeField(label: "Final", time: clip.end) { time in model.edit("end") { $0.setEnd(clip.id, to: time) } }
            slider("Entrada gradual", value: clip.fadeIn, in: 0...min(10, max(0.1, clip.length)), unit: "s") { value in
                model.edit("fadeIn") { $0.setFades(clip.id, fadeIn: value) }
            }
            slider("Salida gradual", value: clip.fadeOut, in: 0...min(10, max(0.1, clip.length)), unit: "s") { value in
                model.edit("fadeOut") { $0.setFades(clip.id, fadeOut: value) }
            }
            slider("Ajuste de volumen", value: clip.trim, in: -6...6, unit: "dB") { value in
                model.edit("trim") { $0.update(clip.id) { $0.trim = (value * 2).rounded() / 2 } }
            }
            .disabled(!model.settings.enabled)
            .help("Más fuerte o más suave que las demás")
        }
    }

    private func slider(
        _ title: String, value: Double, in range: ClosedRange<Double>, unit: String, change: @escaping (Double) -> Void
    ) -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.secondary).lineLimit(1).frame(width: 112, alignment: .leading)
            FineSlider(title: title, value: Binding(get: { value }, set: change), range: range, step: 0.5, unit: unit, onEnd: model.endEdit)
            Text("\(value.formatted(.number.precision(.fractionLength(1)))) \(unit)").monospacedDigit().frame(width: 52, alignment: .trailing)
        }
        .font(Theme.Fonts.label)
    }

    private var sound: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Sonido de todas").font(Theme.Fonts.title).fixedSize()
                Spacer()
                Menu("Ajustes listos") {
                    ForEach(MasterPreset.allCases) { preset in
                        Button(preset.rawValue) { model.settings = preset.apply(to: model.settings) }
                    }
                }
                .menuStyle(.button).buttonStyle(.app).fixedSize()
            }
            Toggle("Emparejar y mejorar", isOn: $model.settings.enabled).toggleStyle(.switch).controlSize(.small)
            Group {
                HStack {
                    Spacer()
                    Knob(title: "Cuerpo", help: "Más graves y menos sonido encajonado.", value: $model.settings.body)
                    Spacer()
                    Knob(title: "Brillo", help: "Más claridad en los agudos.", value: $model.settings.air)
                    Spacer()
                    Knob(title: "Compresión", help: "Acerca lo suave a lo fuerte.", value: $model.settings.compression)
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Volumen final").foregroundStyle(Theme.secondary)
                        Spacer()
                        Text("\(model.settings.target.formatted(.number.precision(.fractionLength(1)))) LUFS").monospacedDigit()
                    }
                    HStack(spacing: 6) {
                        Text("Suave").font(Theme.Fonts.caption).foregroundStyle(Theme.secondary)
                        FineSlider(title: "Volumen final", value: $model.settings.target,
                                   range: min(-20, model.settings.target)...max(-7, model.settings.target), step: 0.5, unit: "LUFS")
                        Text("Fuerte").font(Theme.Fonts.caption).foregroundStyle(Theme.secondary)
                    }
                    Button("Igualar a otro audio…") {
                        if let ffmpeg, let file = AudioPicker.choose(multiple: false).first { model.matchReference(file, ffmpeg: ffmpeg) }
                    }
                    .buttonStyle(.app).disabled(ffmpeg == nil)
                    .help("Mide un audio que ya te gusta y usa su volumen")
                    if let name = model.referenceName {
                        Text("Último audio medido: \(name)").font(Theme.Fonts.caption).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                }
                .font(Theme.Fonts.label)
            }
            .disabled(!model.settings.enabled)
            .opacity(model.settings.enabled ? 1 : 0.45)
        }
    }

    @ViewBuilder private var comparison: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Antes y después").font(Theme.Fonts.title)
            if let result = model.preview?.result {
                Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                    GridRow {
                        Text("")
                        Text("Original").foregroundStyle(Theme.secondary)
                        Text("Resultado").foregroundStyle(Theme.accent)
                    }
                    GridRow {
                        Text("Volumen (LUFS)").foregroundStyle(Theme.secondary).gridColumnAlignment(.leading)
                        Text(result.before.text)
                        Text(result.after.text)
                    }
                    GridRow {
                        Text("Pico (dB)").foregroundStyle(Theme.secondary)
                        peak(result.before)
                        peak(result.after)
                    }
                }
                .font(Theme.Fonts.label).monospacedDigit()
                if let request = model.previewRequest, request.settings.enabled,
                   result.isCapped, !model.isRendering {
                    Label("Quedó más baja que el objetivo porque subirla más la distorsionaría.", systemImage: "info.circle")
                        .font(Theme.Fonts.caption).foregroundStyle(Theme.coral)
                }
            } else if model.isRendering {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Preparando el resultado…").font(Theme.Fonts.label).foregroundStyle(Theme.secondary)
                }
            } else {
                Text("Elige «Resultado» arriba para prepararlo y compararlo.").font(Theme.Fonts.label).foregroundStyle(Theme.secondary)
            }
        }
    }

    private func peak(_ loudness: Loudness) -> some View {
        Text(loudness.peak.map { $0.formatted(.number.precision(.fractionLength(1))) } ?? "–")
            .foregroundStyle((loudness.peak ?? -60) > -0.1 ? Theme.coral : Theme.text)
    }
}
