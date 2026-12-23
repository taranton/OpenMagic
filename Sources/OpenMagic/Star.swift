import AppKit

/// The app's sign: the eight-petal star of Ukrainian embroidery; where there is room, with a small spark beside it.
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

    /// The whole sign in a box of `side`. Small ones are the star alone, as large as fits.
    static func sign(in side: CGFloat, small: Bool) -> NSBezierPath {
        let c = side / 2
        if small { return petals(center: NSPoint(x: c, y: c), size: side * 0.68, gap: side * 0.03) }
        let path = petals(center: NSPoint(x: c - side * 0.03, y: c - side * 0.03), size: side * 0.6, gap: side * 0.022)
        path.append(spark(center: NSPoint(x: c + side * 0.29, y: c + side * 0.29), size: side * 0.2))
        return path
    }

    /// For the menu bar: one colour, macOS picks it for light and dark.
    static func menuBarIcon(_ label: String) -> NSImage {
        let icon = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { _ in
            NSColor.black.setFill()
            petals(center: NSPoint(x: 10, y: 10), size: 19, gap: 1).fill()
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = label
        return icon
    }
}
