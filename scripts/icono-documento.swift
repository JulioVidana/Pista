// Dibuja Resources/Proyecto.icns, el icono de los proyectos .pista. Uso: swift scripts/icono-documento.swift
import AppKit

let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Proyecto-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = graphics
    let context = graphics.cgContext
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)

    let page = CGRect(x: 172, y: 72, width: 680, height: 880)
    let fold: CGFloat = 200
    let outline = CGMutablePath()
    outline.move(to: CGPoint(x: page.minX, y: page.midY))
    outline.addArc(tangent1End: CGPoint(x: page.minX, y: page.maxY), tangent2End: CGPoint(x: page.midX, y: page.maxY), radius: 56)
    outline.addLine(to: CGPoint(x: page.maxX - fold, y: page.maxY))
    outline.addLine(to: CGPoint(x: page.maxX, y: page.maxY - fold))
    outline.addArc(tangent1End: CGPoint(x: page.maxX, y: page.minY), tangent2End: CGPoint(x: page.midX, y: page.minY), radius: 56)
    outline.addArc(tangent1End: CGPoint(x: page.minX, y: page.minY), tangent2End: CGPoint(x: page.minX, y: page.midY), radius: 56)
    outline.closeSubpath()

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10 * CGFloat(pixels) / 1024), blur: 28 * CGFloat(pixels) / 1024, color: CGColor(gray: 0, alpha: 0.4))
    context.setFillColor(CGColor(srgbRed: 0.965, green: 0.965, blue: 0.985, alpha: 1))
    context.addPath(outline)
    context.fillPath()
    context.restoreGState()

    let corner = CGMutablePath()
    corner.addLines(between: [CGPoint(x: page.maxX - fold, y: page.maxY), CGPoint(x: page.maxX, y: page.maxY - fold), CGPoint(x: page.maxX - fold, y: page.maxY - fold)])
    corner.closeSubpath()
    context.setFillColor(CGColor(srgbRed: 0.78, green: 0.78, blue: 0.9, alpha: 1))
    context.addPath(corner)
    context.fillPath()

    // The sign of the app: the bars of a wave with a cut in the middle.
    for (index, height) in [0.36, 0.72, 1, 0.72, 0.36].enumerated() {
        let bar = CGRect(x: 262 + CGFloat(index) * 105, y: 460 - 200 * height, width: 80, height: 400 * height)
        context.setFillColor(index == 2 ? CGColor(srgbRed: 1, green: 0.45, blue: 0.38, alpha: 1) : CGColor(srgbRed: 0.38, green: 0.36, blue: 0.93, alpha: 1))
        context.addPath(CGPath(roundedRect: bar, cornerWidth: 40, cornerHeight: 40, transform: nil))
        context.fillPath()
    }
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: folder.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: folder.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", folder.path, "-o", "Resources/Proyecto.icns"]
try process.run()
process.waitUntilExit()
exit(process.terminationStatus)
