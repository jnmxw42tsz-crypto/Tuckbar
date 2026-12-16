import AppKit
import ApplicationServices

/// On pre-host systems a status item is an insertion point, not an allowlist.
/// Keep the tray independent of the divider and prove the actual order before
/// extending it. On a future unrecognized host only the row is enabled.
@MainActor
final class ClassicBar: NSObject {
    private static let dividerName = "Tuckbar.Section"
    private static let slim: CGFloat = 14
    private static let manualKey = "ClassicDividerOffset"
    private let defaults: UserDefaults
    private let tray: NSStatusItem
    private let allowDivider: Bool
    private let canUpdate: () -> Bool
    private let publish: ([MenuItemRef], [MenuItemRef]) -> Void
    private let lostAccess: () -> Void
    private var pins = MenuBarPins()
    private var divider: NSStatusItem?
    private var pending: DispatchWorkItem?
    private var pendingAt: TimeInterval = 0
    private var verificationTimeout: DispatchWorkItem?
    private var token = 0
    private var active = false
    private var reading = false
    private var changed = false
    private var cursor = 0
    private var catalog: [MenuItemRef] = []
    private var folded: [MenuItemRef] = []
    private var edge: CGFloat?
    private var proposal: [MenuItemRef] = []
    private var retries = ClassicRetry()
    private var triedSavedOffset = false
    private var adjustOnResume = false
    private var startTime: TimeInterval = 0
    private var protectedCount = 0
    private var rightCount = 0
    private(set) var foldedCount = 0
    var isAdjusting: Bool { adjustOnResume && !active }

    init(mode: BarMode, tray: NSStatusItem, defaults: UserDefaults, canUpdate: @escaping () -> Bool,
         publish: @escaping ([MenuItemRef], [MenuItemRef]) -> Void, lostAccess: @escaping () -> Void) {
        self.defaults = defaults
        self.tray = tray
        allowDivider = mode == .classic
        self.canUpdate = canUpdate
        self.publish = publish
        self.lostAccess = lostAccess
    }

    func start(pins: MenuBarPins) {
        let adjusting = isAdjusting
        if adjusting, let screen = NSScreen.screens.first,
           let line = frame(divider, top: screen.frame.maxY),
           let offset = ClassicLayout.offset(screen: screen.frame, divider: line) {
            defaults.set(offset, forKey: Self.manualKey)
        }
        stop(keepDivider: adjusting)
        triedSavedOffset = adjusting
        self.pins = pins
        active = true
        startTime = ProcessInfo.processInfo.systemUptime
        schedule(after: 0.18)
    }

    func stop(keepDivider: Bool = false) {
        token &+= 1
        pending?.cancel()
        pending = nil
        reading = false
        active = false
        changed = false
        catalog = []
        retries = ClassicRetry()
        triedSavedOffset = false
        adjustOnResume = false
        releaseDivider(remove: !keepDivider)
    }

    func adjustDivider() {
        guard allowDivider else { return }
        stop(keepDivider: true)
        adjustOnResume = true
        if divider == nil {
            let offset = NSScreen.screens.first.flatMap { screen in
                frame(tray, top: screen.frame.maxY).flatMap {
                    ClassicLayout.position(before: $0, on: screen.frame)
                }
            }
            installDivider(position: offset)
        }
    }

    func resetDivider() {
        defaults.removeObject(forKey: Self.manualKey)
    }

    func refresh(protectNewOwner: Bool = false) {
        guard active else { return }
        // An owner change can also remove the obstacle which exhausted
        // placement retries. A periodic scan alone must not restart them.
        if retries.exhausted { retries = ClassicRetry() }
        if protectNewOwner {
            token &+= 1
            pending?.cancel()
            pending = nil
            reading = false
            changed = false
            releaseDivider(remove: true)
            retries = ClassicRetry()
        }
        if reading {
            changed = true
        } else {
            schedule(after: 0.4)
        }
    }

    private func schedule(after delay: TimeInterval) {
        guard active else { return }
        let due = ProcessInfo.processInfo.systemUptime + delay
        if pending != nil && pendingAt <= due { return }
        pending?.cancel()
        pendingAt = due
        let expected = token
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.active, expected == self.token else { return }
            self.pending = nil
            self.read()
        }
        pending = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }

    /// Observe exactly the same set of potential owners that discovery
    /// reads. In particular, a native meter may be a helper without an app URL.
    static func monitors(_ app: NSRunningApplication) -> Bool {
        let id = app.bundleIdentifier ?? ""
        return app.processIdentifier != getpid() && !app.isTerminated && !id.hasPrefix("com.apple.") &&
            (app.activationPolicy != .prohibited || app.bundleURL?.pathExtension == "app" ||
             BarPolicy.nativeMeter(id))
    }

    private func read() {
        guard AXIsProcessTrusted() else { lostAccess(); return }
        guard !reading else { return }
        guard canUpdate(), !NSEvent.modifierFlags.contains(.command) else {
            schedule(after: 0.6)
            return
        }
        reading = true
        let expected = token
        let known = Set(catalog.map(\.pid))
        // Control Center can host other apps' windows on macOS 26. Never
        // treat it as the source of their actions. Unmatched status windows
        // and the system's own menus form a protected boundary.
        let apps = NSWorkspace.shared.runningApplications.filter(Self.monitors)
        let ordered = ClassicLayout.rotated(apps, cursor: &cursor) {
            self.pins.keepsVisible($0.bundleIdentifier ?? "") || known.contains($0.processIdentifier)
        }
        let needWindows = allowDivider && retries.permitsAttempt()
        MenuAccess.read({
            let result = MenuItems.classicSnapshot(applications: ordered)
            return (result, needWindows ? Self.windowRects() : [])
        }) { [weak self] result, windows in
            guard let self, self.token == expected, self.active else { return }
            self.reading = false
            guard AXIsProcessTrusted() else { self.lostAccess(); return }
            let anotherPass = self.changed
            self.changed = false
            guard self.canUpdate(), !NSEvent.modifierFlags.contains(.command) else {
                self.schedule(after: 0.45)
                return
            }
            self.update(result, windows: windows, changed: anotherPass)
            if anotherPass { self.schedule(after: 0.45) }
        }
    }

    /// Only the level and rectangles of occupied status slots are examined.
    nonisolated private static func windowRects() -> [CGRect] {
        guard let values = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return [] }
        let level = Int(CGWindowLevelForKey(.statusWindow))
        return values.compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == level,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any] else { return nil }
            return CGRect(dictionaryRepresentation: bounds as CFDictionary)
        }
    }

    private func frame(_ item: NSStatusItem?, top: CGFloat) -> CGRect? {
        guard let item, item.isVisible, let button = item.button, let window = button.window else { return nil }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        guard rect.size.width > 0, rect.size.height > 0, !rect.isInfinite, top.isFinite,
              rect.minX.isFinite, rect.maxX.isFinite, rect.minY.isFinite, rect.maxY.isFinite else { return nil }
        return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }

    private func update(_ snapshot: ClassicMenuSnapshot, windows: [CGRect], changed: Bool) {
        let old = catalog.filter { $0.classic?.isCurrent(pid: $0.pid, id: $0.bundleID) == true }
        let unanswered = snapshot.unanswered.union(snapshot.unresolved)
        let reliable = snapshot.complete || (edge != nil && snapshot.completeExceptForUnplacedItems &&
            snapshot.items.allSatisfy { item in
                !item.frame.isEmpty || folded.contains { $0.sameElement(as: item) }
            })
        let incomplete = !reliable || old.contains { unanswered.contains($0.pid) }
        catalog = snapshot.items
        if incomplete {
            // One slow process must not erase the rest of the row. Classic
            // clicks always revalidate the live owner before doing anything.
            let replaced = Set(catalog.map(\.pid))
            catalog += old.filter {
                !replaced.contains($0.pid) && (snapshot.interrupted || unanswered.contains($0.pid))
            }
        }
        let candidates = catalog.filter { !pins.keepsVisible($0.bundleID) }
        let pinned = catalog.filter { pins.keepsVisible($0.bundleID) }.map(\.frame)
        var row = candidates
        var delay: TimeInterval = incomplete ? 3 : 6
        defer {
            publish(catalog, row)
            schedule(after: delay)
        }
        guard allowDivider, retries.permitsAttempt() else { return }
        guard !candidates.isEmpty, !incomplete, !windows.isEmpty, let screen = NSScreen.screens.first,
              let trayRect = frame(tray, top: screen.frame.maxY),
              let width = ClassicLayout.length(for: NSScreen.screens.map({ $0.frame.width })) else {
            if edge != nil { fallBack() }
            else if divider != nil { releaseDivider(remove: true) }
            return
        }
        let layout = ClassicLayout(screen: CGRect(origin: .zero, size: screen.frame.size), tray: trayRect,
                                   items: candidates.map(\.frame), protected: snapshot.blocked + pinned,
                                   windows: windows)
        if edge != nil {
            // A missing button, a newly protected item or a rejected spacer
            // immediately releases the originals instead of stranding them.
            guard let dividerFrame = frame(divider, top: screen.frame.maxY),
                  dividerFrame.width > 100 else { fallBack(); return }
            let currentEdge = dividerFrame.maxX
            let nowHidden = candidates.filter { !layout.isOnRight($0.frame, of: currentEdge) }
            let survived = folded.allSatisfy { old in
                old.classic?.application.isTerminated == true ||
                nowHidden.contains(where: { old.sameElement(as: $0) })
            }
            guard !nowHidden.isEmpty, survived, layout.confirmsFold(rightEdge: currentEdge),
                  layout.visibleProtectedCount >= protectedCount,
                  layout.rightSlotCount(after: currentEdge) >= rightCount else {
                fallBack()
                return
            }
            edge = currentEdge
            verificationTimeout?.cancel()
            verificationTimeout = nil
            retries.confirm()
            folded = nowHidden
            foldedCount = folded.count
            row = folded
            return
        }
        guard !changed else { proposal = []; return }
        if divider == nil {
            guard let automatic = layout.preferredPosition else { return }
            let offset = defaults.integer(forKey: Self.manualKey)
            let saved = !triedSavedOffset && (1..<10_000).contains(offset) && CGFloat(offset) < screen.frame.width
            if saved { triedSavedOffset = true }
            installDivider(position: saved ? offset : automatic)
            delay = 0.42
            return
        }
        guard let line = frame(divider, top: screen.frame.maxY) else {
            fallBack()
            return
        }
        let indices = layout.foldable(before: line)
        guard !indices.isEmpty else {
            fallBack()
            return
        }
        let group = indices.map { candidates[$0] }
        // Require two matching settled reads, including one second of layout
        // time after launch. Never collapse on an autosave hint alone.
        guard group.count == proposal.count, zip(group, proposal).allSatisfy({
            $0.sameElement(as: $1)
        }), ProcessInfo.processInfo.systemUptime - startTime >= 1 else {
            proposal = group
            delay = 0.55
            return
        }
        guard let divider, let button = divider.button else { fallBack(); return }
        edge = line.maxX
        protectedCount = layout.visibleProtectedCount
        rightCount = layout.rightSlotCount(after: line.maxX)
        folded = group
        proposal = []
        button.title = ""
        button.isEnabled = false
        button.toolTip = nil
        divider.length = width
        // A busy owner, an open drawer, or a held Command key can delay
        // another scan. Never maintain an unverified spacer indefinitely.
        let expected = token
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, self.token == expected, self.verificationTimeout != nil else { return }
            self.fallBack()
            self.schedule(after: 0.45)
        }
        verificationTimeout = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: deadline)
        // The next scan has to confirm a real expanded spacer and the
        // continued presence of every protected control and the tray.
        delay = 0.4
    }

    private func installDivider(position: Int?) {
        guard allowDivider, divider == nil else { return }
        if let position { defaults.set(position, forKey: "NSStatusItem Preferred Position " + Self.dividerName) }
        let item = NSStatusBar.system.statusItem(withLength: Self.slim)
        item.autosaveName = Self.dividerName
        item.isVisible = true
        divider = item
        showLine()
    }

    private func showLine() {
        guard let divider, let button = divider.button else { return }
        divider.length = Self.slim
        button.title = "│"
        button.font = .systemFont(ofSize: 13, weight: .medium)
        button.isEnabled = true
        button.setAccessibilityLabel(L("Tuckbar divider", "Tuckbar 分隔线"))
        button.toolTip = L("Command-drag to the right of the items to hide.", "按住 ⌘ 拖到要收起的图标右侧。")
    }

    private func releaseDivider(remove: Bool) {
        edge = nil
        proposal = []
        folded = []
        foldedCount = 0
        verificationTimeout?.cancel()
        verificationTimeout = nil
        protectedCount = 0
        rightCount = 0
        guard let divider else { return }
        showLine()
        if remove {
            NSStatusBar.system.removeStatusItem(divider)
            self.divider = nil
        }
    }

    private func fallBack() {
        retries.failed()
        releaseDivider(remove: true)
    }
}
