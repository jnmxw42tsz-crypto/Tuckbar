import AppKit
import CoreText

@MainActor
enum TuckbarMark {
    static func menuImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            drawTray(.black)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Tuckbar"
        return image
    }

    static func menuImage(badge: String?, dark: Bool) -> NSImage {
        guard let badge, badge.utf16.count <= 10 else { return menuImage() }
        let value = badge.folding(options: .widthInsensitive, locale: nil)
        let lowerBound = value.hasSuffix("+")
        let digits = lowerBound ? value.dropLast() : value[...]
        guard (1...9).contains(digits.utf8.count), digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let count = Int(digits), count > 0 else { return menuImage() }
        let label = String(min(99, count)) + (lowerBound || count > 99 ? "+" : "")

        let width = CGFloat(10 + 6 * label.count)
        let pill = NSRect(x: 20, y: 1, width: width, height: 16)
        let color = NSColor(srgbRed: dark ? 0.91 : 0.86, green: 0.14, blue: 0.2, alpha: 1)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: label, attributes: [.font: font, .foregroundColor: NSColor.white]
        ))
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let image = NSImage(size: NSSize(width: pill.maxX, height: 18), flipped: false) { _ in
            drawTray(dark ? .white : .black)
            color.setFill()
            let radius = pill.height / 2
            NSBezierPath(roundedRect: pill, xRadius: radius, yRadius: radius).fill()
            if let context = NSGraphicsContext.current?.cgContext {
                context.saveGState()
                // Center the visible digits on the display's pixel grid.
                let scale = max(1, abs(context.ctm.a))
                let x = ((pill.midX - bounds.midX) * scale).rounded() / scale
                let y = ((pill.midY - bounds.midY) * scale).rounded() / scale
                context.textMatrix = .identity
                context.textPosition = CGPoint(x: x, y: y)
                CTLineDraw(line, context)
                context.restoreGState()
            }
            return true
        }
        image.accessibilityDescription = "Tuckbar · \(label)"
        return image
    }

    private static func drawTray(_ ink: NSColor) {
        ink.set()
        for x: CGFloat in [3.5, 9, 14.5] {
            NSBezierPath(ovalIn: NSRect(x: x - 1.8, y: 10.2, width: 3.6, height: 3.6)).fill()
        }

        let tray = NSBezierPath()
        tray.move(to: NSPoint(x: 2, y: 7.5))
        tray.line(to: NSPoint(x: 2, y: 6.5))
        tray.curve(to: NSPoint(x: 4.5, y: 4),
                   controlPoint1: NSPoint(x: 2, y: 5.12),
                   controlPoint2: NSPoint(x: 3.12, y: 4))
        tray.line(to: NSPoint(x: 13.5, y: 4))
        tray.curve(to: NSPoint(x: 16, y: 6.5),
                   controlPoint1: NSPoint(x: 14.88, y: 4),
                   controlPoint2: NSPoint(x: 16, y: 5.12))
        tray.line(to: NSPoint(x: 16, y: 7.5))
        tray.lineCapStyle = .round
        tray.lineWidth = 2
        tray.stroke()
    }
}
