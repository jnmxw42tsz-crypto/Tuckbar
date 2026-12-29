import AppKit

@main
@MainActor
enum StatusGlyphTests {
    // These bundles contain only a property list and synthetic PNGs. Never
    // look up an installed app or ask it to publish a menu bar item.
    static func main() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("TuckbarGlyphs-\(UUID())")
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }

        func fixture(_ id: String, under directory: URL? = nil) throws -> URL {
            let url = (directory ?? root).appendingPathComponent("\(id).app")
            let contents = url.appendingPathComponent("Contents")
            try files.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            return url
        }

        func draw(_ name: String, in app: URL, side: Int = 24, inset: CGFloat = 4,
                  color: CGColor = CGColor(gray: 0, alpha: 1), verticalInset: CGFloat? = nil,
                  directory: URL? = nil, detail: CGRect? = nil) throws {
            let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                    bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let bounds = CGRect(x: 0, y: 0, width: side, height: side)
            context.clear(bounds)
            let ink = bounds.insetBy(dx: inset, dy: verticalInset ?? inset)
            context.setFillColor(color)
            if !ink.isEmpty { context.fill(ink) }
            if let detail { context.fill(detail) }
            let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
            let data = bitmap.representation(using: .png, properties: [:])!
            let folder = directory ?? app.appendingPathComponent("Contents/Resources")
            try data.write(to: folder.appendingPathComponent("\(name).png"))
        }

        var checks = 0
        func check(_ result: Bool, _ message: String) {
            precondition(result, message)
            checks += 1
        }
        let owner = "example.generic"
        let generic = try fixture(owner)
        try draw("StatusItemTemplate", in: generic)
        check(StatusGlyph.load(for: owner, in: generic)?.isTemplate == true, "Use a valid status silhouette")
        check(StatusGlyph.load(for: "example.other", in: generic) == nil, "Reject a mismatched owner")

        for (name, side, inset) in [("opaque", 24, 0), ("blank", 24, 12), ("oversized", 96, 8)] {
            let id = "example.\(name)"
            let app = try fixture(id)
            try draw("StatusItemTemplate", in: app, side: side, inset: CGFloat(inset))
            check(StatusGlyph.load(for: id, in: app) == nil, "Reject \(name) generic artwork")
        }

        let id = "com.openai.codex"
        let app = try fixture(id)
        try draw("StatusItemTemplate", in: app)
        try draw("chatgptTemplate", in: app, side: 18)
        let glyph = StatusGlyph.load(for: id, in: app)
        check(glyph?.isTemplate == true && glyph?.size.width == 18, "Prefer the owner's chatgptTemplate")

        let unknown = try fixture("example.other")
        try draw("AppIcon", in: unknown)
        check(StatusGlyph.load(for: "example.other", in: unknown) == nil, "Leave app icon fallback to the caller")

        let blue = CGColor(red: 0.08, green: 0.35, blue: 0.94, alpha: 1)
        let parent = try fixture("example.parent")
        try draw("tray_icon@2x", in: parent, side: 40, color: blue)
        let folder = parent.appendingPathComponent("Contents/Library/LoginItems")
        let helper = try fixture("example.parent.helper", under: folder)
        let inherited = StatusGlyph.resolve(for: "example.parent.helper", in: helper)
        check(inherited.parent?.path == parent.resolvingSymlinksInPath().path, "Use the actual enclosing app")
        check(inherited.image?.isTemplate == false && inherited.image?.size.width == 20,
              "Preserve an enclosing app's colored Retina artwork")
        let pixels = inherited.image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let center = pixels.flatMap { NSBitmapImageRep(cgImage: $0).colorAt(x: 20, y: 20)?.usingColorSpace(.deviceRGB) }
        check((center?.blueComponent ?? 0) > 0.7 && (center?.redComponent ?? 1) < 0.3,
              "The colored glyph keeps its original blue pixels")
        check(StatusGlyph.load(for: "example.other", in: helper) == nil, "Wrong helper ID cannot inherit an app mark")
        let specific = try fixture("example.parent.special", under: folder)
        try draw("statusBarIcon", in: specific, side: 16)
        let ownMark = StatusGlyph.load(for: "example.parent.special", in: specific)
        check(ownMark?.isTemplate == true && ownMark?.size.width == 16, "A helper's own neutral glyph wins")

        let opaque = try fixture("example.tile")
        try draw("TrayIcon", in: opaque, inset: 0, color: blue)
        check(StatusGlyph.load(for: "example.tile", in: opaque) == nil, "Reject an opaque colored tile")
        let stale = try fixture("example.states")
        for name in ["tray_icon_unread", "MenuBarIconConnected", "TrayIconRecording", "StatusIconRedDot"] {
            try draw(name, in: stale, color: blue)
        }
        check(StatusGlyph.load(for: "example.states", in: stale) == nil, "Do not fabricate an app state")
        let competing = try fixture("example.ambiguous")
        try draw("TrayIcon", in: competing)
        try draw("StatusBarIcon", in: competing, inset: 7)
        check(StatusGlyph.load(for: "example.ambiguous", in: competing) == nil, "Reject different plausible marks")
        let mapped = try fixture("com.youdao.YoudaoDict")
        try draw("TrayIconTemplate", in: mapped, side: 22)
        check(StatusGlyph.load(for: "com.youdao.YoudaoDict", in: mapped)?.size.width == 22,
              "Missing vendor artwork falls through to a neutral template")
        let linked = try fixture("example.link")
        try files.createSymbolicLink(at: linked.appendingPathComponent("Contents/Resources/TrayIcon.png"),
                                     withDestinationURL: parent.appendingPathComponent("Contents/Resources/tray_icon@2x.png"))
        check(StatusGlyph.load(for: "example.link", in: linked) == nil, "Never follow a resource outside the bundle")
        let unrelated = try fixture("example.unrelated", under: parent.appendingPathComponent("Contents/Resources"))
        check(StatusGlyph.load(for: "example.unrelated", in: unrelated) == nil,
              "Arbitrary nested apps in resources are not login helpers")

        for ext in ["tif", "tiff", "pdf"] {
            let id = "example.type." + ext
            let file = try fixture(id)
            try draw("TrayIcon", in: file)
            let stem = file.appendingPathComponent("Contents/Resources/TrayIcon")
            try files.moveItem(at: stem.appendingPathExtension("png"), to: stem.appendingPathExtension(ext))
            check(StatusGlyph.load(for: id, in: file) == nil, "Require the declared \(ext) image format")
        }
        for (index, name) in ["en.lproj/TrayIcon.png", "TrayIcon.jpg", "TrayIcon.icns", "TrayIcon.gif",
                              "TrayIcon.jpeg"].enumerated() {
            let id = "example.loose.\(index)"
            let file = try fixture(id)
            let folder = file.appendingPathComponent("Contents/Resources")
            try Data([0, 1, 2, 3]).write(to: folder.appendingPathComponent("Assets.car"))
            let alias = folder.appendingPathComponent(name)
            try files.createDirectory(at: alias.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.createSymbolicLink(at: alias, withDestinationURL:
                parent.appendingPathComponent("Contents/Resources/tray_icon@2x.png"))
            check(StatusGlyph.load(for: id, in: file) == nil, "Do not load loose linked artwork as a catalog symbol")
        }

        // The fallback uses a neutral share-extension mask. Permanently
        // baking a colored indicator into it would survive a live clear.
        let weChatID = "com.tencent.xinWeChat"
        let weChat = try fixture(weChatID)
        let share = weChat.appendingPathComponent("Contents/PlugIns/WeChatMacShare.appex/Contents")
        let resources = share.appendingPathComponent("Resources")
        try files.createDirectory(at: resources, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": weChatID + ".WeChatMacShare", "CFBundlePackageType": "XPC!"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: share.appendingPathComponent("Info.plist"))
        let logo = resources.appendingPathComponent("WeChatLogo.tiff")
        let context = CGContext(data: nil, width: 68, height: 56, bitsPerComponent: 8, bytesPerRow: 68 * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(gray: 0, alpha: 0.3)
        context.fill(CGRect(x: 8, y: 8, width: 42, height: 40))
        try NSBitmapImageRep(cgImage: context.makeImage()!).tiffRepresentation!.write(to: logo)
        let neutral = StatusGlyph.load(for: weChatID, in: weChat)
        check(neutral?.isTemplate == true && neutral?.size == NSSize(width: 34, height: 28),
              "Keep the neutral WeChat fallback legible.")
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fillEllipse(in: CGRect(x: 49, y: 39, width: 12, height: 12))
        try NSBitmapImageRep(cgImage: context.makeImage()!).tiffRepresentation!.write(to: logo)
        check(StatusGlyph.load(for: weChatID, in: weChat) == nil,
              "A red dot in a static WeChat resource cannot attest to live activity.")

        let vpnID = "org.ikuuu.vpn"
        let vpn = try fixture(vpnID)
        let embedded = vpn.appendingPathComponent(
            "Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/assets/images")
        try files.createDirectory(at: embedded, withIntermediateDirectories: true)
        try draw("icon_black", in: vpn, side: 550, inset: 60, verticalInset: 145, directory: embedded)
        check(StatusGlyph.load(for: vpnID, in: vpn) == nil, "One appearance cannot establish a neutral wordmark")
        let white = CGColor(gray: 1, alpha: 1)
        try draw("icon_white", in: vpn, side: 550, inset: 120, color: white, verticalInset: 145, directory: embedded)
        check(StatusGlyph.load(for: vpnID, in: vpn) == nil, "Reject mismatched appearance masks")
        try draw("icon_white", in: vpn, side: 550, inset: 60, color: white, verticalInset: 145, directory: embedded)
        let wordmark = StatusGlyph.load(for: vpnID, in: vpn)
        check(wordmark?.isTemplate == true && wordmark?.size.width == 22 && (wordmark?.size.height ?? 22) < 20,
              "Use a confirmed neutral mask with both margins trimmed")
        let rep = wordmark?.representations.first as? NSBitmapImageRep
        check(rep?.pixelsWide == 474 && rep?.pixelsHigh == 304,
              "Keep the original 430×260 pixels of ink and 22 transparent pixels on every side")
        check(rep?.colorAt(x: 21, y: 152)?.alphaComponent == 0 && rep?.colorAt(x: 22, y: 152)?.alphaComponent == 1 &&
              rep?.colorAt(x: 451, y: 152)?.alphaComponent == 1 && rep?.colorAt(x: 452, y: 152)?.alphaComponent == 0,
              "Trim the empty canvas without discarding either edge of the mark")
        let detail = CGRect(x: 31, y: 274, width: 1, height: 2)
        try draw("icon_black", in: vpn, side: 550, inset: 60, verticalInset: 145, directory: embedded, detail: detail)
        check(StatusGlyph.load(for: vpnID, in: vpn) == nil, "Even a one-pixel discrepancy invalidates the pair")
        try draw("icon_white", in: vpn, side: 550, inset: 60, color: white, verticalInset: 145,
                 directory: embedded, detail: detail)
        let fine = StatusGlyph.load(for: vpnID, in: vpn)?.representations.first as? NSBitmapImageRep
        check(fine?.pixelsWide == 532 && fine?.colorAt(x: 22, y: 152)?.alphaComponent == 1,
              "A one-pixel stroke outside the sampled bounds survives the crop")
        try draw("icon_black", in: vpn, side: 550, inset: 60, color: blue, verticalInset: 145, directory: embedded)
        check(StatusGlyph.load(for: vpnID, in: vpn) == nil, "Never turn a colored indicator into a static VPN mark")
        try files.removeItem(at: embedded.appendingPathComponent("icon_black.png"))
        try files.createSymbolicLink(at: embedded.appendingPathComponent("icon_black.png"),
                                     withDestinationURL: parent.appendingPathComponent("Contents/Resources/tray_icon@2x.png"))
        check(StatusGlyph.load(for: vpnID, in: vpn) == nil, "A vendor-specific asset must also remain in its bundle")
        print("Status glyphs passed \(checks) checks.")
    }
}
