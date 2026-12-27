// Draws the Mac app icon from docs/design/icon-light.svg. Run from the repo root: swift mac/make-icon.swift
// macOS doesn't round the corners of these for us, so the square is cut and inset here, to Apple's 824-in-1024 grid.
import AppKit

let art = NSImage(contentsOfFile: "docs/design/icon-light.svg")!
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let side = size * scale, unit = CGFloat(side) / 1024
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let frame = NSRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
        NSBezierPath(roundedRect: frame, xRadius: 185 * unit, yRadius: 185 * unit).addClip()
        art.draw(in: frame)
        NSGraphicsContext.current?.flushGraphics()
        try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: "mac/Navi/Assets.xcassets/AppIcon.appiconset/icon-\(side).png"))
    }
}
