import AppKit

@main
@MainActor
enum MarkTests {
    // Draw straight into an RGBA buffer. No application, screen or window is needed.
    private static func pixels(_ image: NSImage, scale: Int) -> [UInt8] {
        let width = Int(image.size.width) * scale, height = Int(image.size.height) * scale
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                            CGBitmapInfo.byteOrder32Big.rawValue)!
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(origin: .zero, size: image.size))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: bytes, count: width * height * 4))
    }

    static func main() {
        var checks = 0
        func check(_ result: Bool, _ message: String) {
            precondition(result, message)
            checks += 1
        }
        let invalid: [String?] = [nil, "", " ", "•", "●", "🔴", "0", "0+", "００", "-1", "+3",
                                  "2++", "15%", "1/3", "Syncing", "2 min", "99999999999999999999"]
        for scale in [1, 2] {
            let plain = TuckbarMark.menuImage()
            let baseline = pixels(plain, scale: scale)
            check(plain.isTemplate && baseline.contains(255), "Plain tray should be visible")
            for dark in [false, true] {
                let mode = "\(scale)× \(dark ? "dark" : "light")"
                for badge in invalid {
                    let image = TuckbarMark.menuImage(badge: badge, dark: dark)
                    check(image.isTemplate && image.size == plain.size && pixels(image, scale: scale) == baseline,
                          "Expected plain tray for \(badge ?? "nil") at \(mode)")
                }
                var samples = [String: [UInt8]]()
                for badge in ["1", "2", "9+", "10", "99", "98+", "99+"] {
                    let image = TuckbarMark.menuImage(badge: badge, dark: dark)
                    let bytes = pixels(image, scale: scale)
                    let width = Int(image.size.width) * scale
                    let split = Int(plain.size.width) * scale
                    let opaque = stride(from: 0, to: bytes.count, by: 4).filter { bytes[$0 + 3] > 220 }
                    let tray = opaque.contains {
                        ($0 / 4) % width < split && (dark ? bytes[$0 + 1] > 200 : bytes[$0 + 1] < 60)
                    }
                    check(tray, "Wrong tray contrast for \(badge) at \(mode)")
                    // Inspect only the badge, since the tray itself is white in dark mode.
                    let area = opaque.filter { ($0 / 4) % width >= split }
                    let red = area.contains { bytes[$0] > 160 && bytes[$0 + 1] < 100 }
                    let white = area.filter { bytes[$0 + 1] > 160 && bytes[$0 + 2] > 160 }
                    check(!image.isTemplate && red && white.count >= 5 * scale * scale,
                          "Missing red badge or white count for \(badge) at \(mode)")
                    samples[badge] = bytes
                }
                check(Set(samples.values).count == samples.count, "Different counts must look different at \(mode)")
                for (input, expected) in [("100", "99+"), ("500+", "99+"), ("９＋", "9+")] {
                    let image = TuckbarMark.menuImage(badge: input, dark: dark)
                    check(pixels(image, scale: scale) == samples[expected], "Expected \(expected) for \(input) at \(mode)")
                }
            }
        }
        print("Menu bar mark passed \(checks) checks.")
    }
}
