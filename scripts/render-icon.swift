// Lay out the artwork on the macOS icon grid so Finder uses the full tile.
import AppKit

let artwork = NSImage(byReferencingFile: "Resources/AppIcon.png")!
precondition(artwork.isValid)
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let outline = NSBezierPath(roundedRect: tile, xRadius: 185.4, yRadius: 185.4)

for size in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let pixels = size * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        image.size = NSSize(width: size, height: size)
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: image)!
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        let factor = CGFloat(size) / 1024
        context.cgContext.scaleBy(x: factor, y: factor)
        outline.addClip()
        NSColor(srgbRed: 0.045, green: 0.065, blue: 0.18, alpha: 1).setFill()
        tile.fill()
        // The source includes transparent margins around its own rounded tile.
        artwork.draw(in: tile.insetBy(dx: -38, dy: -38))
        NSGraphicsContext.restoreGraphicsState()

        let suffix = scale == 1 ? "" : "@2x"
        let name = "build/AppIcon.iconset/icon_\(size)x\(size)\(suffix).png"
        try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: name))
    }
}
