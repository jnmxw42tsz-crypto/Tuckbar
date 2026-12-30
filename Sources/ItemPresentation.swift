import AppKit
import UniformTypeIdentifiers

private let usesChinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true

func L(_ english: String, _ chinese: String) -> String {
    usesChinese ? chinese : english
}

struct DrawerEntry {
    let item: MenuItemRef
    let icon: NSImage
    let isApplicationIcon: Bool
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
        let isApplicationIcon: Bool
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
            // An app can publish its first button before its icon or bundle
            // URL is ready. Retry placeholders without rescanning a bundle
            // we already checked for a dedicated menu symbol.
            if let cached = owners[item.pid], cached.app.isEqual(app),
               cached.source != nil || app.bundleURL == nil {
                guard cached.icon === fallback else { continue }
                let icon = loadIcon(app, source: cached.source, nested: cached.parentName != nil)
                if icon !== fallback {
                    owners[item.pid] = Owner(app: app, source: cached.source, icon: icon,
                                             isApplicationIcon: true, parentName: cached.parentName)
                }
                continue
            }
            owners.removeValue(forKey: item.pid)
            // Never load a static mark from a different installation that
            // happens to use the same bundle identifier as the running app.
            let bundle = app.bundleURL
            let artwork = bundle.map { StatusGlyph.resolve(for: item.bundleID, in: $0) }
            let parent = artwork?.parent
            let source = (parent ?? bundle)?.standardizedFileURL
            let glyph = artwork?.image
            // A colored status mark is not an application icon. Never let a
            // sibling helper inherit another helper's distinctive artwork.
            let shared = source.flatMap { url in owners.values.first { $0.source == url && $0.isApplicationIcon }?.icon }
            let icon = glyph ?? shared ?? loadIcon(app, source: source, nested: parent != nil)
            let parentName = parent.map { url in
                let name = FileManager.default.displayName(atPath: url.path)
                return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
            }
            owners[item.pid] = Owner(app: app, source: source, icon: icon,
                                     isApplicationIcon: glyph == nil && icon !== fallback, parentName: parentName)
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
            return DrawerEntry(item: item, icon: display.icon, isApplicationIcon: display.isApplicationIcon,
                               title: name, ordinal: ordinal)
        }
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

    private static func appInfo(for item: MenuItemRef) -> (name: String, icon: NSImage, isApplicationIcon: Bool) {
        if !item.isSystem {
            guard let owner = owners[item.pid], owner.app.bundleIdentifier == item.bundleID else {
                return (item.name, fallback, false)
            }
            return (owner.parentName ?? item.name, owner.icon, owner.isApplicationIcon)
        }
        let (name, symbol) = systemInfo(for: item)
        return (name, NSImage(systemSymbolName: symbol, accessibilityDescription: name) ?? fallback, false)
    }

    static func isCustomGroup(_ item: MenuItemRef) -> Bool {
        let prefix = "com.apple.menuextra.controlcenter-BentoBox-"
        guard item.identifier == item.bundleID, item.bundleID.hasPrefix(prefix) else { return false }
        let suffix = item.bundleID.dropFirst(prefix.count)
        guard let number = Int(suffix), number > 0 else { return false }
        return String(number) == suffix
    }

    static func systemInfo(for item: MenuItemRef) -> (name: String, symbol: String) {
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
        case _ where isCustomGroup(item):
            // The suffix identifies a group. Only its snapshot label suggests a symbol.
            let group = L("Control Center group", "控制中心分组")
            switch label.lowercased().replacingOccurrences(of: "×", with: "x") {
            case "circle.grid.2x2", "four circles in a 2x2 grid", "four circles in a 2 by 2 grid",
                 "2x2 网格中的四个圆圈", "2x2网格中的四个圆圈":
                symbol = "circle.grid.2x2"
                name = group + L(" (four circles)", "（四个圆圈）")
            default:
                symbol = "switch.2"
                name = raw ? group : group + " · " + label
            }
        case _ where id.hasPrefix("controlcenter-"):
            symbol = "switch.2"
            name = raw ? L("Control Center widget", "控制中心小组件") : label
        default:
            symbol = "menubar.rectangle"
            name = raw ? L("Menu bar control", "菜单栏控制项") : label
        }
        return (name, symbol)
    }
}
