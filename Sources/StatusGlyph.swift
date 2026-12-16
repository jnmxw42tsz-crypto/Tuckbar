import AppKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum StatusGlyph {
    // Read the owner’s resources directly. Login helpers can have a status
    // symbol of their own even when the app icon belongs to the parent.
    static func load(for identifier: String, in url: URL) -> NSImage? {
        guard url.isFileURL, url.pathExtension == "app", !identifier.isEmpty,
              let bundle = Bundle(url: url), bundle.bundleIdentifier == identifier else { return nil }

        let image: NSImage?
        switch identifier {
        case "com.openai.codex", "com.openai.chat":
            image = bundle.image(forResource: "chatgptTemplate") ?? nativeTemplate(in: bundle)
        case "com.youdao.YoudaoDict":
            image = bundle.image(forResource: "logo_mac")
        case "com.macpaw.CleanMyMac5.Menu":
            image = bundle.image(forResource: "MenuBarIcon")
        case "com.netease.uuremote":
            image = bundle.image(forResource: "StatusIcon")
        case "com.nektony.App-Cleaner-SIII-UIHelper":
            image = bundle.image(forResource: "helper_status_icon")
        case "com.google.antigravity":
            guard let file = bundle.url(forResource: "icon", withExtension: "ico",
                                        subdirectory: "app.asar.unpacked"),
                  let mark = rendition(at: file, type: .ico, width: 40, height: 40) else { return nil }
            image = NSImage(cgImage: mark, size: NSSize(width: 20, height: 20))
        case "com.tencent.xinWeChat":
            guard let plugins = bundle.builtInPlugInsURL,
                  let share = Bundle(url: plugins.appendingPathComponent("WeChatMacShare.appex")),
                  share.bundleIdentifier == "com.tencent.xinWeChat.WeChatMacShare",
                  let file = share.url(forResource: "WeChatLogo", withExtension: "tiff"),
                  let logo = rendition(at: file, type: .tiff, width: 68, height: 56) else { return nil }
            image = weChatMark(logo)
        default:
            image = nativeTemplate(in: bundle)
        }
        guard let image, image.isValid, let mark = image.copy() as? NSImage else { return nil }
        mark.isTemplate = true
        return mark
    }

    private static func nativeTemplate(in bundle: Bundle) -> NSImage? {
        for key in ["StatusItemTemplate", "StatusItemIconTemplate", "StatusBarIconTemplate",
                    "StatusIconTemplate", "MenuBarIconTemplate", "MenuBarTemplate",
                    "TrayIconTemplate", "TrayTemplate"] {
            for name in [key, key.prefix(1).lowercased() + key.dropFirst()] {
                guard let icon = bundle.image(forResource: name), icon.isTemplate, icon.isValid,
                      (8...64).contains(icon.size.width), (8...64).contains(icon.size.height),
                      hasSilhouette(icon) else { continue }
                return icon
            }
        }
        return nil
    }

    // The name alone can set isTemplate. Reject empty images and opaque tiles.
    private static func hasSilhouette(_ image: NSImage) -> Bool {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8,
                                      bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        defer { withExtendedLifetime(context) {} }
        context.draw(source, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        let alpha = stride(from: 3, to: 16 * 64, by: 4).lazy.map { bytes[$0] }
        return alpha.contains { $0 < 64 } && alpha.contains { $0 > 128 }
    }

    // Decode just the small Retina representation of these multi-size files.
    private static func rendition(at file: URL, type: UTType, width: Int, height: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              CGImageSourceGetType(source) as String? == type.identifier else { return nil }
        for i in 0..<CGImageSourceGetCount(source) {
            guard let info = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
                  info[kCGImagePropertyPixelWidth] as? Int == width,
                  info[kCGImagePropertyPixelHeight] as? Int == height else { continue }
            return CGImageSourceCreateImageAtIndex(source, i, nil)
        }
        return nil
    }

    // The share extension’s two-bubble mark is black at 30% opacity. Expand
    // its alpha range once in memory so it tints like the other menu symbols.
    private static func weChatMark(_ source: CGImage) -> NSImage? {
        guard let context = CGContext(data: nil, width: source.width, height: source.height,
                                      bitsPerComponent: 8, bytesPerRow: source.width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        let offsets = stride(from: 3, to: context.bytesPerRow * source.height, by: 4)
        guard let peak = offsets.lazy.map({ Int(bytes[$0]) }).max(), peak > 0 else { return nil }
        for i in offsets { bytes[i] = UInt8(Int(bytes[i]) * 255 / peak) }
        guard let mask = context.makeImage() else { return nil }
        return NSImage(cgImage: mask, size: NSSize(width: 34, height: 28))
    }
}
