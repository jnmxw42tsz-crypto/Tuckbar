import AppKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum StatusGlyph {
    static func load(for identifier: String, in url: URL) -> NSImage? {
        resolve(for: identifier, in: url).image
    }

    /// A helper's own mark wins. Only use the enclosing application's artwork
    /// when both bundles can be identified at their actual filesystem paths.
    static func resolve(for identifier: String, in url: URL) -> (image: NSImage?, parent: URL?) {
        guard !identifier.isEmpty, let owner = application(at: url),
              owner.bundleIdentifier == identifier else { return (nil, nil) }
        let parent = enclosingApplication(of: owner.bundleURL)
        let image = glyph(in: owner) ?? parent.flatMap { glyph(in: $0) }
        return (image, parent?.bundleURL)
    }

    private static func application(at url: URL) -> Bundle? {
        guard url.isFileURL, url.pathExtension == "app",
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { return nil }
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        guard regular(root.appendingPathComponent("Contents/Info.plist"), within: root),
              let bundle = Bundle(url: root), let id = bundle.bundleIdentifier, !id.isEmpty else { return nil }
        return bundle
    }

    private static func enclosingApplication(of child: URL) -> Bundle? {
        var cursor = child.deletingLastPathComponent()
        while cursor.pathComponents.count > 1 {
            let enclosing = cursor.deletingLastPathComponent()
            if enclosing.pathExtension == "app" {
                guard cursor.lastPathComponent == "Contents" else { return nil }
                let relative = child.pathComponents.dropFirst(cursor.pathComponents.count)
                guard let folder = relative.first,
                      ["Helpers", "Library", "Frameworks", "PlugIns", "MacOS", "XPCServices"].contains(folder)
                else { return nil }
                return application(at: enclosing)
            }
            cursor = enclosing
        }
        return nil
    }

    /// Refuse links out of the verified bundle, including linked intermediate
    /// directories. No executable code is loaded from the owner.
    private static func regular(_ file: URL, within root: URL) -> Bool {
        let path = file.standardizedFileURL
        guard path.path.hasPrefix(root.path + "/"), path.resolvingSymlinksInPath().path == path.path,
              let values = try? path.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0 else { return false }
        return true
    }

    private static func glyph(in bundle: Bundle) -> NSImage? {
        guard let identifier = bundle.bundleIdentifier, let resources = bundle.resourceURL,
              resources.path.hasPrefix(bundle.bundleURL.path + "/"),
              resources.resolvingSymlinksInPath().path == resources.path else { return nil }
        let catalog = resources.appendingPathComponent("Assets.car")
        let hasCatalog = regular(catalog, within: resources)

        // Restrict loose images to the resource root. Exact basenames exclude
        // unread, busy, disconnected, and other state-specific variants.
        let known: String?
        switch identifier {
        case "com.openai.codex", "com.openai.chat": known = "chatgptTemplate"
        case "com.youdao.YoudaoDict": known = "logo_mac"
        case "com.macpaw.CleanMyMac5.Menu": known = "MenuBarIcon"
        case "com.netease.uuremote": known = "StatusIcon"
        case "com.nektony.App-Cleaner-SIII-UIHelper": known = "helper_status_icon"
        default: known = nil
        }
        let names = Set(templateNames + neutralNames + [known].compactMap { $0 })
        var files: [String: [(url: URL, scale: Int)]] = [:]
        let found = (try? FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil,
                                                                   options: .skipsHiddenFiles)) ?? []
        for file in found where ["png", "pdf", "tiff", "tif"].contains(file.pathExtension.lowercased()) {
            var name = file.deletingPathExtension().lastPathComponent
            let scale = name.hasSuffix("@3x") ? 3 : name.hasSuffix("@2x") ? 2 : 1
            if scale > 1 { name.removeLast(3) }
            guard names.contains(name) else { continue }
            files[name, default: []].append((file, scale))
        }

        func resource(_ name: String) -> NSImage? {
            if let choices = files[name] {
                guard let best = choices.max(by: { $0.scale < $1.scale }),
                      choices.filter({ $0.scale == best.scale }).count == 1,
                      regular(best.url, within: resources),
                      let size = try? best.url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      size <= 2_000_000 else { return nil }
                let ext = best.url.pathExtension.lowercased()
                if ext == "png" || ext == "tif" || ext == "tiff" {
                    let type: UTType = ext == "png" ? .png : .tiff
                    guard let source = CGImageSourceCreateWithURL(best.url as CFURL, nil),
                          CGImageSourceGetType(source) as String? == type.identifier,
                          CGImageSourceGetCount(source) == 1,
                          let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                          let w = info[kCGImagePropertyPixelWidth] as? Int,
                          let h = info[kCGImagePropertyPixelHeight] as? Int,
                          (1...512).contains(w), (1...512).contains(h),
                          let pixels = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
                    return NSImage(cgImage: pixels, size: NSSize(width: CGFloat(w) / CGFloat(best.scale),
                                                               height: CGFloat(h) / CGFloat(best.scale)))
                }
                guard ext == "pdf", let pdf = try? Data(contentsOf: best.url), pdf.starts(with: "%PDF-".utf8),
                      let provider = CGDataProvider(data: pdf as CFData), let document = CGPDFDocument(provider),
                      document.numberOfPages == 1, let page = document.page(at: 1) else { return nil }
                let bounds = page.getBoxRect(.mediaBox)
                guard (1...512).contains(bounds.width), (1...512).contains(bounds.height) else { return nil }
                return NSImage(data: pdf)
            }
            // AppKit also searches localized loose files and other formats
            // when asked for a catalog image. Such files must not bypass the
            // explicit path and type checks above, even via a symlink.
            guard hasCatalog, bundle.urlForImageResource(name) == nil else { return nil }
            return bundle.image(forResource: name)
        }

        if let known, let image = resource(known), let mark = validated(image, named: known, vendor: true) {
            return mark.image
        }
        for group in [templateNames, neutralNames] {
            var selected: Mark?
            for key in group {
                guard let icon = resource(key), let mark = validated(icon, named: key) else { continue }
                if let selected, selected.sample != mark.sample { return nil }
                selected = mark
            }
            if let selected { return selected.image }
        }

        // A documented, neutral vendor mark is preferable to an app tile when
        // the app doesn't ship a dedicated menu bar resource.
        if identifier == "org.ikuuu.vpn" { return iKuuuMark(in: bundle) }
        if identifier == "com.google.antigravity",
           let file = bundle.url(forResource: "icon", withExtension: "ico", subdirectory: "app.asar.unpacked"),
           regular(file, within: resources), let mark = rendition(at: file, type: .ico, width: 40, height: 40) {
            return validated(NSImage(cgImage: mark, size: NSSize(width: 20, height: 20)), named: "icon")?.image
        }
        if identifier == "com.tencent.xinWeChat", let plugins = bundle.builtInPlugInsURL {
            let url = plugins.appendingPathComponent("WeChatMacShare.appex")
            guard regular(url.appendingPathComponent("Contents/Info.plist"), within: bundle.bundleURL),
                  let share = Bundle(url: url), share.bundleIdentifier == "com.tencent.xinWeChat.WeChatMacShare",
                  let file = share.url(forResource: "WeChatLogo", withExtension: "tiff"),
                  regular(file, within: url), let logo = rendition(at: file, type: .tiff, width: 68, height: 56),
                  let image = weChatMark(logo) else { return nil }
            return validated(image, named: "WeChatLogo")?.image
        }
        return nil
    }

    // The Flutter app ships its neutral wordmark separately from the app
    // icon. Verify the two appearance variants agree before using the mask.
    // Neither variant encodes a connection state.
    private static func iKuuuMark(in bundle: Bundle) -> NSImage? {
        let folder = bundle.bundleURL.appendingPathComponent(
            "Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/assets/images")
        func variant(_ name: String) -> (pixels: CGImage, sample: Data)? {
            let file = folder.appendingPathComponent(name + ".png")
            guard regular(file, within: bundle.bundleURL),
                  let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 2_000_000,
                  let pixels = rendition(at: file, type: .png, width: 550, height: 550),
                  let mark = validated(NSImage(cgImage: pixels, size: NSSize(width: 22, height: 22)), named: name)
            else { return nil }
            return (pixels, mark.sample)
        }
        guard let black = variant("icon_black"), let white = variant("icon_white") else { return nil }
        var ink = CGRect.null
        for offset in stride(from: 0, to: black.sample.count, by: 4) {
            let alpha = black.sample[offset + 3]
            guard white.sample[offset + 3] == alpha else { return nil }
            if alpha < 8 { continue }
            for channel in offset..<(offset + 3) {
                guard black.sample[channel] < 4, abs(Int(white.sample[channel]) - Int(alpha)) < 4 else { return nil }
            }
            let index = offset / 4
            ink = ink.union(CGRect(x: index % 24, y: index / 24, width: 1, height: 1))
        }
        guard !ink.isEmpty, (1.25...2.1).contains(ink.width / ink.height) else { return nil }
        let source = black.pixels
        // The 24px samples can miss fine strokes. Measure the actual mask
        // before trimming both axes, leaving roughly one point of padding.
        guard let mask = CGContext(data: nil, width: source.width, height: source.height, bitsPerComponent: 8,
                                   bytesPerRow: source.width, space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue),
              let bytes = mask.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        defer { withExtendedLifetime(mask) {} }
        let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        mask.draw(source, in: bounds)
        let firstMask = Data(bytes: bytes, count: mask.bytesPerRow * source.height)
        mask.clear(bounds)
        mask.draw(white.pixels, in: bounds)
        guard firstMask == Data(bytes: bytes, count: mask.bytesPerRow * source.height) else { return nil }
        var marginX = source.width / 2, marginY = source.height / 2
        for y in 0..<source.height {
            let row = UnsafeBufferPointer(start: bytes.advanced(by: y * mask.bytesPerRow), count: source.width)
            guard let first = row.firstIndex(where: { $0 != 0 }),
                  let last = row.lastIndex(where: { $0 != 0 }) else { continue }
            marginX = min(marginX, first, source.width - last - 1)
            marginY = min(marginY, y, source.height - y - 1)
        }
        let padding = source.width / 25
        let crop = bounds.insetBy(dx: CGFloat(max(0, marginX - padding)), dy: CGFloat(max(0, marginY - padding)))
        guard let pixels = source.cropping(to: crop) else { return nil }
        let rep = NSBitmapImageRep(cgImage: pixels)
        rep.size = NSSize(width: 22, height: 22 * crop.height / crop.width)
        let mark = NSImage(size: rep.size)
        mark.addRepresentation(rep)
        mark.isTemplate = true
        return mark
    }

    private static let stems = ["StatusItem", "StatusItemIcon", "StatusBarIcon", "StatusIcon",
                                "MenuBarIcon", "MenuBar", "TrayIcon", "Tray", "StatusBar", "MenuExtraIcon"]
    private static let templateNames = stems.flatMap { stem in
        [stem + "Template", stem.prefix(1).lowercased() + stem.dropFirst() + "Template"]
    }
    private static let neutralNames = stems.flatMap { stem in
        [stem, stem.prefix(1).lowercased() + stem.dropFirst()]
    } + ["status_item", "status_item_icon", "status_bar_icon", "status_icon", "statusbar_icon",
         "menu_bar_icon", "menubar_icon", "tray_icon", "tray-icon", "menubar", "trayicon"]

    private struct Mark {
        let image: NSImage
        let sample: Data
    }

    /// Compare tiny previews only on a cache miss. Keep real color for a
    /// standalone colored mark. Monochrome masks follow the row's tint.
    private static func validated(_ image: NSImage, named name: String, vendor: Bool = false) -> Mark? {
        let limit: CGFloat = vendor ? 256 : 64
        guard (8...limit).contains(image.size.width), (8...limit).contains(image.size.height),
              (0.45...2.2).contains(image.size.width / image.size.height), image.isValid,
              let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: 24, height: 24, bitsPerComponent: 8,
                                      bytesPerRow: 96, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                          CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: 24, height: 24)
        context.clear(rect)
        context.draw(source, in: rect)
        var clear = 0, solid = 0, color = 0
        for offset in stride(from: 0, to: 24 * 96, by: 4) {
            let alpha = bytes[offset + 3]
            if alpha < 64 { clear += 1 }
            guard alpha > 128 else { continue }
            solid += 1
            let r = bytes[offset], g = bytes[offset + 1], b = bytes[offset + 2]
            if max(r, g, b) - min(r, g, b) > 15 { color += 1 }
        }
        guard clear >= 24, solid >= 6, let mark = image.copy() as? NSImage else { return nil }
        mark.isTemplate = name.hasSuffix("Template") || image.isTemplate || color < 3
        let sample = withExtendedLifetime(context) { Data(bytes: bytes, count: 24 * 96) }
        return Mark(image: mark, sample: sample)
    }

    // Decode just the small Retina representation of these multi-size files.
    private static func rendition(at file: URL, type: UTType, width: Int, height: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              CGImageSourceGetType(source) as String? == type.identifier,
              type != .png || CGImageSourceGetCount(source) == 1 else { return nil }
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
        // A changed resource with a colored status accent would leave a
        // permanent notification on the fallback, even after a live clear.
        var peak = 0
        for i in offsets {
            let r = bytes[i - 3], g = bytes[i - 2], b = bytes[i - 1]
            guard max(r, g, b) - min(r, g, b) <= 4 else { return nil }
            peak = max(peak, Int(bytes[i]))
        }
        guard peak > 0 else { return nil }
        for i in offsets { bytes[i] = UInt8(Int(bytes[i]) * 255 / peak) }
        guard let mask = context.makeImage() else { return nil }
        return NSImage(cgImage: mask, size: NSSize(width: 34, height: 28))
    }
}
