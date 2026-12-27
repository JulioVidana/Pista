import Foundation

/// How the result should sound. The three tone controls go from 0 to 1.
public struct MasterSettings: Hashable, Codable, Sendable {
    public var enabled: Bool
    public var body: Double
    public var air: Double
    public var compression: Double
    /// Integrated loudness to reach, in LUFS.
    public var target: Double

    public init(enabled: Bool = true, body: Double = 0, air: Double = 0, compression: Double = 0, target: Double = -11) {
        self.enabled = enabled
        self.body = body
        self.air = air
        self.compression = compression
        self.target = target
    }

    var changesTone: Bool { body > 0 || air > 0 || compression > 0 }
}

public enum MasterPreset: String, CaseIterable, Identifiable, Sendable {
    case original = "Sin cambios"
    case level = "Volumen parejo"
    case body = "Con cuerpo"
    case pads = "Potente para pads"

    public var id: String { rawValue }

    public func apply(to settings: MasterSettings) -> MasterSettings {
        var result = settings
        result.enabled = self != .original
        switch self {
        case .original: break
        case .level: (result.body, result.air, result.compression) = (0, 0, 0)
        case .body: (result.body, result.air, result.compression) = (0.5, 0.5, 0.5)
        case .pads: (result.body, result.air, result.compression) = (0.8, 0.6, 0.8)
        }
        return result
    }
}

public struct Loudness: Hashable, Sendable {
    /// Integrated loudness in LUFS. Nil when the audio is silent or shorter than the 0.4 s that a reading needs.
    public var integrated: Double?
    /// True peak in dBFS. Nil for digital silence.
    public var peak: Double?

    public init(integrated: Double?, peak: Double?) {
        self.integrated = integrated
        self.peak = peak
    }

    /// Reads the summary that ffmpeg's `ebur128` filter prints at the end.
    public static func parse(_ log: String) -> Loudness? {
        guard let start = log.range(of: "Summary:", options: .backwards) else { return nil }
        let summary = log[start.upperBound...]
        guard let integrated = summary.firstMatch(of: /I:\s+(\S+) LUFS/), let peak = summary.firstMatch(of: /Peak:\s+(\S+) dBFS/)
        else { return nil }
        return Loudness(
            integrated: Double(integrated.1).flatMap { $0 > -70 ? $0 : nil },
            peak: Double(peak.1).flatMap { $0.isFinite ? $0 : nil })
    }
}

/// Loudness maths and ffmpeg filters. The app measures, sets a gain and lets a limiter catch only the peaks.
public enum Mastering {
    /// True peak that nothing goes above.
    public static let ceiling = -1.2
    /// The most a limiter may shave off a peak. More than this is where it starts to sound crushed.
    public static let maxLimiting = 6.0
    /// Level at which the tone stage works, so that quiet and loud sources are compressed alike.
    static let workingLevel = -18.0

    public static let measureFilter = "ebur128=peak=true:framelog=verbose"

    /// EQ and compression, or nil when every control is at zero.
    public static func toneFilter(_ settings: MasterSettings, source: Loudness) -> String? {
        guard settings.changesTone else { return nil }
        let gain = source.integrated.map { workingLevel - $0 } ?? 0
        return [
            "volume=\(decimal(gain))dB",
            "highpass=f=30",
            "bass=g=\(decimal(4 * settings.body)):f=100",
            "equalizer=f=300:t=q:w=1:g=\(decimal(-3 * settings.body))",
            "treble=g=\(decimal(3 * settings.air)):f=9000",
            "acompressor=threshold=0.125:ratio=\(decimal(1 + 2 * settings.compression)):attack=20:release=200:knee=4:makeup=1",
        ].joined(separator: ",")
    }

    /// Gain that takes `measured` to `target` without asking the limiter for more than `maxLimiting`.
    public static func gain(for measured: Loudness, target: Double) -> Double {
        guard let peak = measured.peak else { return 0 }
        // Too short to measure: bring its peak to the ceiling.
        guard let integrated = measured.integrated else { return ceiling - peak }
        return min(target - integrated, highestGain(for: measured))
    }

    /// The limiter lowers loudness a little. This makes up for it, within the same bound.
    public static func corrected(_ gain: Double, measured: Loudness, limited: Loudness, target: Double) -> Double {
        guard let result = limited.integrated else { return gain }
        return min(gain + target - result, highestGain(for: measured))
    }

    public static func needsLimiter(_ gain: Double, measured: Loudness) -> Bool {
        gain + (measured.peak ?? -.infinity) > ceiling + 0.01
    }

    /// Whether `gain` is already the most the limiter can take.
    public static func isCapped(_ gain: Double, measured: Loudness) -> Bool {
        measured.integrated != nil && gain >= highestGain(for: measured) - 0.01
    }

    private static func highestGain(for measured: Loudness) -> Double {
        ceiling - (measured.peak ?? 0) + maxLimiting
    }

    /// Oversampled so that peaks between samples are caught too.
    public static func levelFilter(gain: Double) -> String {
        let limit = decimal(pow(10, ceiling / 20))
        return "volume=\(decimal(gain))dB,aresample=176400,alimiter=limit=\(limit):attack=5:release=80:level=disabled:latency=1,aresample=44100"
    }

    public static func gainFilter(_ gain: Double) -> String { "volume=\(decimal(gain))dB:precision=float" }

    static func decimal(_ value: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

/// One piece of audio to save.
public struct RenderRequest: Hashable, Sendable {
    public var source: URL
    public var range: Range<Double>
    public var name: String
    public var number: Int?
    public var album: String?
    public var format: AudioFormat
    public var fadeIn: Double
    public var fadeOut: Double
    public var settings: MasterSettings
    /// Fixed change of volume, in dB, for audio that is saved as it is.
    public var gain = 0.0

    public init(source: URL, range: Range<Double>, name: String = "", number: Int? = nil, album: String? = nil,
                format: AudioFormat = .wav, fadeIn: Double = 0, fadeOut: Double = 0, settings: MasterSettings) {
        self.source = source
        self.range = range
        self.name = name
        self.number = number
        self.album = album
        self.format = format
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.settings = settings
    }

    private var input: [String] {
        ["-ss", Mastering.decimal(range.lowerBound), "-t", Mastering.decimal(range.upperBound - range.lowerBound),
         "-i", source.path, "-map", "0:a:0"]
    }

    public func measureArguments(filters: [String]) -> [String] {
        ["-hide_banner", "-nostats", "-nostdin"] + input
            + ["-af", (filters + [Mastering.measureFilter]).joined(separator: ","), "-f", "null", "-"]
    }

    public func renderArguments(filters: [String], output: URL) -> [String] {
        // Very short fades avoid a click where a song is cut in the middle of the sound.
        let length = range.upperBound - range.lowerBound
        let (start, end) = (max(fadeIn, 0.003), max(fadeOut, 0.01))
        let fades = [
            "afade=t=in:d=\(Mastering.decimal(start))",
            "afade=t=out:st=\(Mastering.decimal(max(0, length - end))):d=\(Mastering.decimal(end))",
        ]
        var args = ["-v", "error", "-nostdin", "-y"] + input + ["-map_metadata", "-1", "-map_chapters", "-1"]
        switch format {
        case .wav:
            // 16-bit, 44.1 kHz and no tags: what Roland asks for on the SPD-SX.
            args += ["-af", (filters + fades + ["aresample=44100:osf=s16:dither_method=triangular"]).joined(separator: ","),
                     "-c:a", "pcm_s16le", "-fflags", "+bitexact", "-flags:a", "+bitexact"]
        case .mp3:
            args += ["-af", (filters + fades).joined(separator: ","), "-ar", "44100", "-c:a", "libmp3lame", "-b:a", "320k"] + tags
        case .m4a:
            // Apple's encoder: ffmpeg's own one can add false peaks several dB above the limit.
            args += ["-af", (filters + fades).joined(separator: ","), "-ar", "44100", "-c:a", "aac_at", "-b:a", "256k"] + tags
        }
        return args + [output.path]
    }

    private var tags: [String] {
        var tags = ["-metadata", "title=\(name)"]
        if let album { tags += ["-metadata", "album=\(album)"] }
        if let number { tags += ["-metadata", "track=\(number)"] }
        return tags
    }
}
