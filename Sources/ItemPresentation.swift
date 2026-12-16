import AppKit
import UniformTypeIdentifiers

private let usesChinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true

func L(_ english: String, _ chinese: String) -> String {
    usesChinese ? chinese : english
}

struct DrawerEntry {
    let item: MenuItemRef
    let icon: NSImage
    let title: String
    let ordinal: Int?
}

extension MenuItemRef {
    var isSystem: Bool { bundleID.hasPrefix("com.apple.menuextra.") }
}

@MainActor
enum ItemPresentation {
    // Only application artwork and native identity are retained. Labels and
    // accessibility elements always come from the current menu snapshot.
    private struct Owner {
        let app: NSRunningApplication
        let source: URL?
        let icon: NSImage
        let parentName: String?
    }

    private static var owners: [pid_t: Owner] = [:]
    private static let fallback = NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()

    static func prime(_ items: [MenuItemRef]) {
        owners = owners.filter { !$0.value.app.isTerminated }
        var seen = Set<pid_t>()
        for item in items where !item.isSystem && seen.insert(item.pid).inserted {
            guard let app = NSRunningApplication(processIdentifier: item.pid), !app.isTerminated,
                  app.bundleIdentifier == item.bundleID else {
                owners.removeValue(forKey: item.pid)
                continue
            }
            // A relaunch can reuse both the process number and bundle ID.
            if owners[item.pid]?.app.isEqual(app) == true { continue }
            owners.removeValue(forKey: item.pid)
            let bundle = app.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundleID)
            let parent = bundle.flatMap(containingApp)
            let source = (parent ?? bundle)?.standardizedFileURL
            let glyph = bundle.flatMap { StatusGlyph.load(for: item.bundleID, in: $0) }
            let shared = source.flatMap { url in owners.values.first { $0.source == url && !$0.icon.isTemplate }?.icon }
            let icon = glyph ?? shared ?? loadIcon(app, source: source, nested: parent != nil)
            let parentName = parent.map { url in
                let name = FileManager.default.displayName(atPath: url.path)
                return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
            }
            owners[item.pid] = Owner(app: app, source: source, icon: icon, parentName: parentName)
        }
    }

    // The fallback prompt needs the owner’s name alone, without live status text.
    static func displayName(for item: MenuItemRef) -> String {
        if !item.isSystem { prime([item]) }
        return appInfo(for: item).name
    }

    static func row(_ items: [MenuItemRef]) -> [DrawerEntry] {
        prime(items)
        let counts = items.reduce(into: [String: Int]()) { $0[$1.bundleID, default: 0] += 1 }
        var index: [String: Int] = [:]
        return items.map { item in
            let display = appInfo(for: item)
            index[item.bundleID, default: 0] += 1
            let ordinal = counts[item.bundleID, default: 0] > 1 ? index[item.bundleID] : nil
            var name = display.name
            if let ordinal { name += " \(ordinal)" }
            if !item.isSystem && !item.detail.isEmpty && item.detail != name && item.detail != display.name {
                name += " · \(item.detail)"
            }
            return DrawerEntry(item: item, icon: display.icon, title: name, ordinal: ordinal)
        }
    }

    private static func containingApp(_ url: URL) -> URL? {
        guard let marker = url.path.range(of: ".app/Contents/") else { return nil }
        return URL(fileURLWithPath: String(url.path[..<marker.lowerBound]) + ".app", isDirectory: true)
    }

    private static func loadIcon(_ app: NSRunningApplication, source: URL?, nested: Bool) -> NSImage {
        if !nested, let icon = usable(app.icon) { return icon }
        if let source {
            if let icon = usable(NSWorkspace.shared.icon(forFile: source.path)) { return icon }
            // A helper's own icon can be blank or generic even when its parent
            // contains a complete application icon.
            if let bundle = Bundle(url: source) {
                let file = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String
                let asset = bundle.object(forInfoDictionaryKey: "CFBundleIconName") as? String
                for name in [file, asset, "AppIcon"].compactMap({ $0 }) {
                    if let icon = bundle.image(forResource: name), icon.isValid { return icon }
                }
            }
        }
        if nested, let icon = usable(app.icon) { return icon }
        return fallback
    }

    // Workspace can return a valid image containing the generic app glyph.
    // Compare only a small rendering on cache misses, never a full multi-size TIFF.
    private static let generic = sample(NSWorkspace.shared.icon(for: .applicationBundle))

    private static func usable(_ icon: NSImage?) -> NSImage? {
        guard let icon, icon.isValid, let pixels = sample(icon),
              pixels != generic, pixels.contains(where: { $0 != 0 }) else { return nil }
        return icon
    }

    private static func sample(_ image: NSImage) -> Data? {
        var rect = CGRect(x: 0, y: 0, width: 16, height: 16)
        guard let source = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let bitmap = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8,
                                    bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = bitmap.data else { return nil }
        defer { withExtendedLifetime(bitmap) {} }
        bitmap.draw(source, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        return Data(bytes: bytes, count: 16 * 64)
    }

    private static func appInfo(for item: MenuItemRef) -> (name: String, icon: NSImage) {
        if !item.isSystem {
            guard let owner = owners[item.pid], owner.app.bundleIdentifier == item.bundleID else {
                return (item.name, fallback)
            }
            return (owner.parentName ?? item.name, owner.icon)
        }
        let id = String(item.bundleID.dropFirst("com.apple.menuextra.".count)).lowercased()
        let label = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = label.isEmpty || label.hasPrefix("com.apple.") || label.lowercased() == id ||
                  label.lowercased().contains("bentobox")
        let symbol: String
        let name: String
        switch id {
        case "focus", "focusmode":
            symbol = "moon.fill"
            name = L("Focus", "专注模式")
        case "nowplaying":
            symbol = "play.circle.fill"
            name = L("Now Playing", "正在播放")
        case "timemachine":
            symbol = "clock.arrow.circlepath"
            name = L("Time Machine", "时间机器")
        case "spotlight":
            symbol = "magnifyingglass"
            name = L("Spotlight", "聚焦搜索")
        case "controlcenter":
            symbol = "switch.2"
            name = L("Control Center", "控制中心")
        case _ where id.hasPrefix("controlcenter-"):
            symbol = "switch.2"
            name = raw ? L("Control Center widget", "控制中心小组件") : label
        default:
            symbol = "menubar.rectangle"
            name = raw ? L("Menu bar control", "菜单栏控制项") : label
        }
        return (name, NSImage(systemSymbolName: symbol, accessibilityDescription: name) ?? fallback)
    }
}
