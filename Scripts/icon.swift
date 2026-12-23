// Draws the app icon into an .iconset folder.
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let colors = [(0.24, 0.48, 1.00), (0.69, 0.36, 1.00), (1.00, 0.37, 0.66), (1.00, 0.62, 0.26)].map { NSColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: 1) }

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px), box = NSRect(x: s * 0.098, y: s * 0.098, width: s * 0.804, height: s * 0.804)
    NSGradient(colors: colors)!.draw(in: NSBezierPath(roundedRect: box, xRadius: s * 0.18, yRadius: s * 0.18), angle: -45)
    let symbol = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)!
        .withSymbolConfiguration(.init(pointSize: s * 0.42, weight: .semibold).applying(.init(paletteColors: [.white])))!
    symbol.draw(in: NSRect(x: (s - symbol.size.width) / 2, y: (s - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for p in [16, 32, 128, 256, 512] {
    try draw(p).write(to: out.appendingPathComponent("icon_\(p)x\(p).png"))
    try draw(p * 2).write(to: out.appendingPathComponent("icon_\(p)x\(p)@2x.png"))
}
