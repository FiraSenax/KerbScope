// Lay out the installer artwork in Finder points. dmgbuild combines both resolutions.
import AppKit

let wallpaper = NSImage(byReferencingFile: "Resources/Installer/Aurora.png")!
precondition(wallpaper.isValid)
let width = 672, height = 378

for scale in 1...2 {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale,
                                  pixelsHigh: height * scale, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    wallpaper.draw(in: NSRect(origin: .zero, size: bitmap.size))

    func centered(_ string: String, at y: CGFloat, size: CGFloat, weight: NSFont.Weight) {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let text = NSAttributedString(string: string, attributes: [
            .font: font, .foregroundColor: NSColor.white,
        ])
        text.draw(at: NSPoint(x: (bitmap.size.width - text.size().width) / 2, y: y))
    }
    centered("KerbSwitch", at: 313, size: 34, weight: .bold)
    centered("Drag KerbSwitch to Applications to install.", at: 288, size: 15, weight: .medium)

    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 300, y: 191))
    arrow.line(to: NSPoint(x: 372, y: 191))
    arrow.move(to: NSPoint(x: 353, y: 210))
    arrow.line(to: NSPoint(x: 372, y: 191))
    arrow.line(to: NSPoint(x: 353, y: 172))
    arrow.lineWidth = 6
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    NSColor(srgbRed: 0.07, green: 0.17, blue: 0.44, alpha: 0.86).setStroke()
    arrow.stroke()

    NSGraphicsContext.restoreGraphicsState()
    let filename = scale == 1 ? "build/Installer.png" : "build/Installer@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: filename))
}
