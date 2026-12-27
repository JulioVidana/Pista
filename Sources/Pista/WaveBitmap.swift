import AppKit
import PistaCore

/// Draws mirrored waves pixel by pixel. A path with thousands of points takes many times longer.
struct WaveBitmap {
    typealias RGB = SIMD3<Float>

    /// How one column of pixels looks.
    struct Column {
        var background: RGB
        var color: RGB
        /// Heights to each side of the middle, in pixels.
        var peak: Float
        var body: Float
        /// Height of the original, left as a shadow behind the result.
        var shadow: Float = 0
    }

    static func rgb(_ color: NSColor, _ space: NSColorSpace) -> RGB {
        let color = color.usingColorSpace(space) ?? color.usingColorSpace(.sRGB)!
        return RGB(Float(color.redComponent), Float(color.greenComponent), Float(color.blueComponent))
    }

    static func image(_ columns: [Column], height: Int, _ space: NSColorSpace) -> CGImage? {
        let (width, half) = (columns.count, height / 2)
        guard width > 0, half > 0 else { return nil }
        let pixels = UnsafeMutablePointer<UInt32>.allocate(capacity: width * half * 2)
        fill(pixels, columns, half: half)
        guard let provider = CGDataProvider(
            dataInfo: nil, data: pixels, size: width * half * 8,
            releaseData: { _, data, _ in data.assumingMemoryBound(to: UInt32.self).deallocate() }
        ) else {
            pixels.deallocate()
            return nil
        }
        return CGImage(
            width: width, height: half * 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: space.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// From the middle out, each column has up to four flat colours: core, outline, shadow and background.
    /// They are filled row by row, sixteen pixels at a time, and then the few pixels on the edges are softened.
    private static func fill(_ pixels: UnsafeMutablePointer<UInt32>, _ columns: [Column], half: Int) {
        typealias Lanes = SIMD16<UInt32>
        let width = columns.count
        let blocks = (width + Lanes.scalarCount - 1) / Lanes.scalarCount
        var colors = [[Lanes]](repeating: [Lanes](repeating: .zero, count: blocks), count: 4)
        var ends = [[Lanes]](repeating: [Lanes](repeating: .zero, count: blocks), count: 3)
        for (index, column) in columns.enumerated() {
            let (block, lane) = (index / Lanes.scalarCount, index % Lanes.scalarCount)
            let heights = [column.body, min(column.peak, column.shadow), max(column.peak, column.shadow)]
            var end: UInt32 = 0
            for (zone, height) in heights.enumerated() {
                end = max(end, UInt32(min(max(height, 0), Float(half))))
                ends[zone][block][lane] = end
            }
            colors[0][block][lane] = pack(column.color)
            colors[1][block][lane] = pack(mix(column, at: 0, body: 0))
            colors[2][block][lane] = pack(column.peak >= column.shadow ? column.background + (column.color - column.background) * outline : shade(column))
            colors[3][block][lane] = pack(column.background)
        }

        var line = [Lanes](repeating: .zero, count: blocks)
        for row in 0..<half {
            let position = Lanes(repeating: UInt32(row))
            for block in 0..<blocks {
                var color = colors[3][block]
                color.replace(with: colors[2][block], where: position .< ends[2][block])
                color.replace(with: colors[1][block], where: position .< ends[1][block])
                color.replace(with: colors[0][block], where: position .< ends[0][block])
                line[block] = color
            }
            // The lower half is the mirror of the upper one.
            line.withUnsafeBytes { bytes in
                memcpy(pixels + (half - 1 - row) * width, bytes.baseAddress!, width * 4)
                memcpy(pixels + (half + row) * width, bytes.baseAddress!, width * 4)
            }
        }

        for (index, column) in columns.enumerated() {
            for height in [column.body, column.peak, column.shadow] where height > 0 && height < Float(half) {
                let row = Int(height)
                let color = pack(mix(column, at: Float(row), body: column.body))
                pixels[(half - 1 - row) * width + index] = color
                pixels[(half + row) * width + index] = color
            }
        }
    }

    private static let outline: Float = 0.42

    @inline(__always)
    private static func shade(_ column: Column) -> RGB { column.background + (RGB(repeating: 1) - column.background) * 0.16 }

    /// Colour of one pixel, by how much of it each layer covers.
    @inline(__always)
    private static func mix(_ column: Column, at row: Float, body: Float) -> RGB {
        func cover(_ height: Float) -> Float { min(max(height - row, 0), 1) }
        var color = column.background + (shade(column) - column.background) * cover(column.shadow)
        color += (column.color - color) * outline * cover(column.peak)
        return color + (column.color - color) * cover(body)
    }

    @inline(__always)
    private static func pack(_ color: RGB) -> UInt32 {
        let value = SIMD3<UInt32>((color * 255).rounded(.toNearestOrEven))
        return 0xFF00_0000 | value.x << 16 | value.y << 8 | value.z
    }

    /// Raises quiet passages a little; full scale stays full scale.
    static func height(_ value: Float, _ full: Float) -> Float { max(0.5, pow(value, 0.8) * full) }
}
