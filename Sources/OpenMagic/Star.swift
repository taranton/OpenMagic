import AppKit

/// The app's sign: the eight-petal star of Ukrainian embroidery, with a small spark beside it.
enum Star {
    /// Eight petals on the embroidery grid, in a square of `size` around `center`; `gap` is the thread between them.
    static func petals(center c: NSPoint, size: CGFloat, gap: CGFloat) -> NSBezierPath {
        let u = size / 4, path = NSBezierPath()
        for sx in [1.0, -1.0] {
            for sy in [1.0, -1.0] {
                for flip in [false, true] {
                    // One petal, moved away from the centre lines by half a gap.
                    let g = gap / 2 / u, d = g * 1.414
                    let shape: [(CGFloat, CGFloat)] = [(g, g + d), (1 , 1 + d), (1, 2), (g, 1 + g)]
                    for (i, p) in shape.enumerated() {
                        let (x, y) = flip ? (p.1, p.0) : p
                        let q = NSPoint(x: c.x + sx * x * u, y: c.y + sy * y * u)
                        if i == 0 { path.move(to: q) } else { path.line(to: q) }
                    }
                    path.close()
                }
            }
        }
        return path
    }

    /// A four-pointed spark.
    static func spark(center c: NSPoint, size: CGFloat) -> NSBezierPath {
        let r = size / 2, k = r * 0.16, path = NSBezierPath()
        path.move(to: NSPoint(x: c.x, y: c.y + r))
        for (e, a) in [((r, 0.0), (k, k)), ((0, -r), (k, -k)), ((-r, 0), (-k, -k)), ((0, r), (-k, k))] as [((CGFloat, CGFloat), (CGFloat, CGFloat))] {
            let m = NSPoint(x: c.x + a.0, y: c.y + a.1)
            path.curve(to: NSPoint(x: c.x + e.0, y: c.y + e.1), controlPoint1: m, controlPoint2: m)
        }
        path.close()
        return path
    }

    /// For the menu bar: one colour, macOS picks it for light and dark.
    static func menuBarIcon(_ label: String) -> NSImage {
        let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            petals(center: NSPoint(x: 8, y: 8), size: 15, gap: 0.9).fill()
            spark(center: NSPoint(x: 15.2, y: 15.2), size: 5.6).fill()
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = label
        return icon
    }
}
