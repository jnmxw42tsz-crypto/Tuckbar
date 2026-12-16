import AppKit
import ImageIO
import UniformTypeIdentifiers

// Artwork uses a 1024-point, top-left design grid. The drawing context is unflipped.
private func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: 1024 - y) }
private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
    NSRect(x: x, y: 1024 - y - h, width: w, height: h)
}

private func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

private func isolated(_ draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    draw()
}

private func gradient(_ stops: [(CGFloat, NSColor)]) -> NSGradient {
    let locations = stops.map { $0.0 }
    return NSGradient(colors: stops.map { $0.1 }, atLocations: locations, colorSpace: .sRGB)!
}

private func wash(_ center: NSPoint, _ radius: CGFloat, _ tint: NSColor) {
    let a = tint.alphaComponent
    gradient([(0, tint), (0.25, tint.withAlphaComponent(a * 0.844)),
              (0.50, tint.withAlphaComponent(a * 0.50)), (0.75, tint.withAlphaComponent(a * 0.156)),
              (1, tint.withAlphaComponent(0))])
        .draw(fromCenter: center, radius: 0, toCenter: center, radius: radius, options: [])
}

private func shade(_ shape: NSBezierPath, _ start: NSPoint, _ end: NSPoint, _ stops: [(CGFloat, NSColor)]) {
    isolated {
        shape.addClip()
        gradient(stops).draw(from: start, to: end, options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
    }
}

private func edge(_ shape: NSBezierPath, _ tint: NSColor, _ width: CGFloat) {
    tint.setStroke()
    shape.lineWidth = width
    shape.stroke()
}

private func shadow(_ shape: NSBezierPath, drop: CGFloat, blur: CGFloat, tint: NSColor) {
    isolated {
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -drop)
        shadow.shadowBlurRadius = blur
        shadow.shadowColor = tint
        shadow.set()
        NSColor.black.setFill()
        shape.fill()
    }
}

// A three-curve corner eases into the straight edges of the tile.
private func tileShape() -> NSBezierPath {
    let path = NSBezierPath()
    path.move(to: point(374, 100))
    for corner in 0..<4 {
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            switch corner {
            case 0: return point(x, y)
            case 1: return point(1024 - y, x)
            case 2: return point(1024 - x, 1024 - y)
            default: return point(y, 1024 - x)
            }
        }
        path.line(to: p(650, 100))
        path.curve(to: p(819, 122), controlPoint1: p(732, 100), controlPoint2: p(778, 100))
        path.curve(to: p(902, 205), controlPoint1: p(855, 141), controlPoint2: p(883, 169))
        path.curve(to: p(924, 374), controlPoint1: p(924, 246), controlPoint2: p(924, 292))
    }
    path.close()
    return path
}

private func tile() {
    let base = tileShape()
    shadow(base, drop: 15, blur: 26, tint: color(0x041B25, 0.24))
    shadow(base, drop: 3, blur: 5, tint: color(0x002632, 0.15))
    shade(base, point(355, 100), point(668, 923), [
        (0, color(0x10D7CA)), (0.40, color(0x06B2B7)), (0.75, color(0x03879E)), (1, color(0x005575))
    ])
    isolated {
        base.addClip()
        wash(point(244, 75), 520, color(0xC9FFDC, 0.78))
        wash(point(929, 499), 530, color(0x004B85, 0.45))
        wash(point(244, 965), 606, color(0x00FFE2, 0.40))
        wash(point(860, 128), 350, color(0x66FFE9, 0.40))
        wash(point(737, 941), 350, color(0x01CCFF, 0.25))
        edge(base, color(0x8CF6FF, 0.12), 15)
        edge(base, color(0xD6FFFF, 0.40), 9)
        let rim = tileShape()
        rim.transform(using: AffineTransform(translationByX: 0, byY: -5))
        edge(rim, color(0xE8FFFB, 0.40), 5)
    }
}

private func pearl(_ x: CGFloat) {
    let ball = NSBezierPath(ovalIn: rect(x - 65, 308, 130, 130))
    shadow(ball, drop: 17, blur: 22, tint: color(0x00465D, 0.54))
    shadow(ball, drop: 5, blur: 6, tint: color(0x034963, 0.35))
    isolated {
        ball.addClip()
        let center = point(x - 12, 343)
        gradient([(0, color(0xFFFFFF)), (0.53, color(0xFAFFFF)), (0.83, color(0xE2F8FF)),
                  (0.94, color(0xBADFEE)), (1, color(0xD4FFFF))])
            .draw(fromCenter: center, radius: 0, toCenter: point(x, 373), radius: 65,
                  options: [.drawsAfterEndingLocation])
        edge(ball, color(0xFFFFFF, 0.65), 4)
    }
}

private func drawer() {
    let body = NSBezierPath()
    body.move(to: point(226, 500))
    body.curve(to: point(316, 500), controlPoint1: point(226, 440), controlPoint2: point(316, 440))
    body.line(to: point(316, 521))
    body.curve(to: point(371, 576), controlPoint1: point(316, 563), controlPoint2: point(329, 576))
    body.line(to: point(653, 576))
    body.curve(to: point(708, 521), controlPoint1: point(695, 576), controlPoint2: point(708, 563))
    body.line(to: point(708, 500))
    body.curve(to: point(798, 500), controlPoint1: point(708, 440), controlPoint2: point(798, 440))
    body.line(to: point(798, 565))
    body.curve(to: point(649, 714), controlPoint1: point(798, 673), controlPoint2: point(757, 714))
    body.line(to: point(375, 714))
    body.curve(to: point(226, 565), controlPoint1: point(267, 714), controlPoint2: point(226, 673))
    body.close()
    shadow(body, drop: 24, blur: 32, tint: color(0x00324D, 0.40))
    shadow(body, drop: 6, blur: 9, tint: color(0x004157, 0.27))
    shade(body, point(512, 455), point(512, 714), [
        (0, color(0xFFFFFF)), (0.29, color(0xD8F1F6)), (0.48, color(0xFFFFFF)), (0.80, color(0xE8F7FC)),
        (0.95, color(0xB9DDED)), (1, color(0xD1FAFF))
    ])
    isolated {
        body.addClip()
        wash(point(235, 520), 132, color(0xFFFFFF, 0.79))
        wash(point(775, 610), 145, color(0x89C8E0, 0.29))
        edge(body, color(0xFFFFFF, 0.74), 6)
    }

    let handle = NSBezierPath(roundedRect: rect(449, 628, 126, 24), xRadius: 12, yRadius: 12)
    edge(handle, color(0xFFFFFF, 0.9), 6)
    shade(handle, point(512, 628), point(512, 652),
          [(0, color(0x065D72)), (0.31, color(0x068FA4)), (1, color(0x0DB4BC))])
}

private func bitmap(_ pixels: Int, draw: () -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let graphics = NSGraphicsContext(bitmapImageRep: rep)!
    isolated {
        NSGraphicsContext.current = graphics
        graphics.imageInterpolation = .high
        draw()
    }
    return rep
}

private func writeIconset(at folder: URL, icns: URL?) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let sizes = [16, 32, 128, 256, 512]
    let destination = try icns.map { url -> CGImageDestination in
        guard let target = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.icns.identifier as CFString, sizes.count * 2, nil
        ) else { throw CocoaError(.fileWriteUnknown) }
        return target
    }
    var current = bitmap(1024) {
        tile()
        for x: CGFloat in [332, 512, 692] { pearl(x) }
        drawer()
    }
    for size in [1024, 512, 256, 128, 64, 32, 16] {
        if size != 1024 {
            let source = current
            current = bitmap(size) {
                source.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
            }
        }
        let png = current.representation(using: .png, properties: [:])!
        for scale in [1, 2] where sizes.contains(size / scale) {
            let side = size / scale
            let name = "icon_\(side)x\(side)\(scale == 1 ? "" : "@2x").png"
            try png.write(to: folder.appendingPathComponent(name), options: .atomic)
            if let destination {
                // The DPI disambiguates Retina and standard images of the same pixel size.
                let properties = [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale]
                CGImageDestinationAddImage(destination, current.cgImage!, properties as CFDictionary)
            }
        }
    }
    if let destination, !CGImageDestinationFinalize(destination) { throw CocoaError(.fileWriteUnknown) }
}

guard (2...3).contains(CommandLine.arguments.count) else {
    FileHandle.standardError.write(Data("Usage: MakeIcon Tuckbar.iconset [Tuckbar.icns]\n".utf8))
    exit(64)
}
try writeIconset(at: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true),
                 icns: CommandLine.arguments.count == 3 ? URL(fileURLWithPath: CommandLine.arguments[2]) : nil)
