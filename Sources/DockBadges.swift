import AppKit
import ApplicationServices

/// NSRunningApplication equality identifies a launch even when a PID is reused.
/// Tests use a stand-in identity without opening or querying any application.
typealias BadgeState = LaunchBadgeState<NSRunningApplication>

struct LaunchBadgeState<Launch: Equatable> {
    static var weChat: String { "com.tencent.xinWeChat" }
    private(set) var owners = [String: pid_t]()
    private(set) var usesWeChatDock = false
    private(set) var launches = [String: Launch]()
    var weChatLaunch: Launch? { launches[Self.weChat] }
    private var confirmed: (pid: pid_t, launch: Launch)?
    private var dock = [String: String]()
    private var menu: String?

    var values: [String: String] {
        var result = dock
        if !usesWeChatDock, let menu { result[Self.weChat] = menu }
        return result
    }

    mutating func watch(_ requested: [String: pid_t], weChatLaunch launch: Launch? = nil) {
        watch(requested, launches: launch.map { [Self.weChat: $0] } ?? [:])
    }

    mutating func watch(_ requested: [String: pid_t], launches observed: [String: Launch]) {
        let current = requested.filter { BadgeTotal.eligible($0.key) && $0.value > 0 }
        let pid = current[Self.weChat]
        let active = pid == nil ? nil : observed[Self.weChat]
        if owners[Self.weChat] != pid || weChatLaunch != active {
            menu = nil
            dock[Self.weChat] = nil
            // A pin or pause clears every count. Remember only that this
            // exact launch had a confirmed Dock source, never its last value.
            usesWeChatDock = active != nil && confirmed?.pid == pid && confirmed?.launch == active
            if pid != nil && !usesWeChatDock { confirmed = nil }
        }
        // A recycled PID can belong to a new instance of any messaging app.
        dock = dock.filter {
            current[$0.key] != nil && current[$0.key] == owners[$0.key] && launches[$0.key] == observed[$0.key]
        }
        owners = current
        launches = observed.filter { current[$0.key] != nil }
    }

    mutating func receiveDock(_ values: [String: String], from source: [String: pid_t]) {
        guard source == owners else { return }
        dock = BadgeTotal.counts(values.filter { owners[$0.key] != nil })
        if dock[Self.weChat] != nil, let pid = owners[Self.weChat] {
            // A real clear or an inaccessible tile must never resurrect a
            // numeric title that a hidden menu button may have stopped updating.
            usesWeChatDock = true
            confirmed = weChatLaunch.map { (pid, $0) }
            menu = nil
        }
    }

    mutating func receiveMenu(_ value: String?, from pid: pid_t) {
        guard owners[Self.weChat] == pid, !usesWeChatDock else { return }
        menu = value.flatMap(DockBadges.normalize)
    }
}

extension LaunchBadgeState where Launch == NSRunningApplication {
    mutating func watchRunningApps(_ requested: [String: NSRunningApplication]) {
        if confirmed?.launch.isTerminated == true { confirmed = nil }
        let verified = requested.filter { id, app in
            !app.isTerminated && app.bundleIdentifier == id
        }
        watch(verified.mapValues(\.processIdentifier), launches: verified)
    }
}

/// Only explicit positive counts cross back to the drawer.
@MainActor
final class DockBadges {
    private let onChange: ([String: String], [String: pid_t]) -> Void
    private let worker = DispatchQueue(label: "local.tuckbar.dock-badges", qos: .utility)
    private var ticket: Progress?
    private var next: DispatchWorkItem?
    private var lastSample: [String: String]?

    init(onChange: @escaping ([String: String], [String: pid_t]) -> Void) {
        self.onChange = onChange
    }

    nonisolated static func statusText(_ label: AnyObject) -> String? {
        if let text = label as? String { return text }
        guard let count = label as? NSNumber, CFGetTypeID(count) != CFBooleanGetTypeID() else { return nil }
        return count.stringValue
    }

    private struct Count: Equatable {
        let number: Int
        let plus: Bool

        init?(_ raw: String) {
            // A dot, task label, or progress value does not establish unread mail.
            guard raw.utf16.count <= 32 else { return nil }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: .widthInsensitive, locale: nil)
            plus = value.hasSuffix("+")
            let digits = plus ? value.dropLast() : value[...]
            guard (1...9).contains(digits.count), digits.utf8.allSatisfy({ (48...57).contains($0) }),
                  let count = Int(digits), count > 0 else { return nil }
            number = count
        }

        var display: String { number > 99 ? "99+" : String(number) + (plus ? "+" : "") }
    }

    nonisolated static func normalize(_ raw: String) -> String? { Count(raw)?.display }

    // The same verified menu button can supply its count in either field.
    // Compare before capping. A clear, dot or unrelated label cannot confirm
    // a conflicting number, even when both numbers would display as 99+.
    nonisolated static func weChatCount(title: String?, status: String?) -> String? {
        guard let status else { return title.flatMap(normalize) }
        guard let count = Count(status) else { return nil }
        if let title {
            guard title.utf16.count <= 32 else { return nil }
            let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.isEmpty || text == "WeChat" || text == "微信" || Count(text) == count else { return nil }
        }
        return count.display
    }

    func watch(_ owners: [String: pid_t], launches: [String: NSRunningApplication]) {
        stop()
        guard !owners.isEmpty else { return }
        let request = Progress(totalUnitCount: 1)
        ticket = request
        sample(DockReader(launches: launches), owners: owners, request: request, backoff: 2)
    }

    func stop() {
        next?.cancel()
        next = nil
        ticket?.cancel()
        ticket = nil
        lastSample = nil
    }

    // The Dock doesn't reliably announce badge changes. Schedule only after
    // the previous read completes, and slow down when no tile is accessible.
    private func sample(_ reader: DockReader, owners: [String: pid_t], request: Progress, backoff: Double) {
        worker.async { [weak self] in
            guard !request.isCancelled else { return }
            let values = reader.read(owners, request: request)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.ticket === request else { return }
                // On a lost connection after a positive reading, clear it
                // immediately and try once promptly before backing off.
                let retrySoon = values == nil && self.lastSample?.isEmpty == false
                let delay = retrySoon ? 0.4 : (values == nil ? backoff : 1.5)
                let retry = values == nil && !retrySoon ? min(backoff * 2, 16) : 2
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.ticket === request else { return }
                    self.sample(reader, owners: owners, request: request, backoff: retry)
                }
                self.next = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                let updated = values ?? [:]
                guard self.lastSample != updated else { return }
                self.lastSample = updated
                self.onChange(updated, owners)
            }
        }
    }
}

/// Confined to the serial worker. Cache only matched app tiles, never labels.
private final class DockReader: @unchecked Sendable {
    private let launches: [String: NSRunningApplication]
    private var tiles = [String: AXUIElement]()
    private var searchAfter: TimeInterval = 0
    private var dockPID: pid_t = 0

    init(launches: [String: NSRunningApplication]) { self.launches = launches }

    func read(_ requested: [String: pid_t], request: Progress) -> [String: String]? {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
                .first(where: { !$0.isTerminated }) else { return nil }
        if dockPID != dock.processIdentifier {
            dockPID = dock.processIdentifier
            tiles.removeAll()
        }
        var owners: [String: String] = [:]
        for (id, pid) in requested where BadgeTotal.eligible(id) {
            guard !request.isCancelled else { return nil }
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
                  app.isEqual(launches[id]), app.bundleIdentifier == id,
                  let url = app.bundleURL, url.isFileURL else { continue }
            owners[url.standardizedFileURL.path] = id
        }
        guard !owners.isEmpty else { return nil }
        let start = ProcessInfo.processInfo.systemUptime
        func active() -> Bool { !request.isCancelled && ProcessInfo.processInfo.systemUptime < start + 0.6 }
        func attribute(_ item: AXUIElement, _ key: String) -> AnyObject? {
            var pid: pid_t = 0
            var result: CFTypeRef?
            guard active(), AXUIElementGetPid(item, &pid) == .success, pid == dockPID,
                  AXUIElementSetMessagingTimeout(item, 0.08) == .success,
                  AXUIElementCopyAttributeValue(item, key as CFString, &result) == .success else { return nil }
            return result
        }
        var found: [String: AXUIElement] = [:]
        var values: [String: String] = [:]
        func inspect(_ tile: AXUIElement) {
            // Never query titles, or even a URL on a document or folder tile.
            guard attribute(tile, kAXSubroleAttribute) as? String == kAXApplicationDockItemSubrole,
                  let raw = attribute(tile, kAXURLAttribute),
                  let url = (raw as? URL) ?? (raw as? String).flatMap({ URL(string: $0) }),
                  url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { return }
            let path = url.standardizedFileURL.path
            guard let id = owners[path], found[path] == nil else { return }
            found[path] = tile
            if let label = attribute(tile, "AXStatusLabel"), let text = DockBadges.statusText(label) {
                values[id] = DockBadges.normalize(text)
            }
        }
        for tile in tiles.values where active() { inspect(tile) }
        // Recheck the identities even on cache hits. Rediscover only when a
        // target is missing or the Dock has replaced a previously known tile.
        if found.count < owners.count && (found.isEmpty || found.count < tiles.count || start >= searchAfter) {
            searchAfter = start + 8
            let root = AXUIElementCreateApplication(dockPID)
            for list in attribute(root, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                guard active(), found.count < owners.count else { break }
                guard attribute(list, kAXRoleAttribute) as? String == kAXListRole,
                      let children = attribute(list, kAXChildrenAttribute) as? [AXUIElement] else { continue }
                for tile in children {
                    guard active(), found.count < owners.count else { break }
                    inspect(tile)
                }
            }
        }
        tiles = found
        return found.isEmpty ? nil : values
    }

}
