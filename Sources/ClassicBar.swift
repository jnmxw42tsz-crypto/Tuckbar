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
    private struct Witness {
        let item: MenuItemRef
        let tray: CGRect
        func remains(in layout: ClassicLayout) -> Bool {
            let shift = item.frame.midX < tray.midX ? layout.tray.minX - tray.minX : 0
            return layout.hasMatchingSlot(at: item.frame) ||
                layout.hasMatchingSlot(at: item.frame.offsetBy(dx: shift, dy: 0))
        }
    }
    private var witnessed: [Witness] = []
    private var initialRight: [CGRect] = []
    private var originalOverflow: [MenuItemRef] = []
    private struct Fold {
        let targets: [MenuItemRef]
        let parked: [MenuItemRef]
        let displaced: [MenuItemRef]
        let inventory: [MenuItemRef]
        let rightOwners: [MenuItemRef]
        let edge: CGFloat
        let tray: CGRect
        let right: [CGRect]
        let otherSlots: [CGRect]
        let protectedCount: Int
    }
    private var fold: Fold?
    private var positionCorrection = 0
    private var expectedEdge: CGFloat?
    private var settlingSince: TimeInterval?
    private var surveyedNewButton = false
    private var usedManualPosition = false
    private var proposal: [MenuItemRef] = []
    private var retries = ClassicRetry()
    private var triedSavedOffset = false
    private var adjustOnResume = false
    private var startTime: TimeInterval = 0
    enum Placement: String {
        case checking, empty, overflow, incomplete, unavailable, blocked, misplaced, unverified, verified, mirror
    }
    private(set) var placement = Placement.checking
    private(set) var foldedCount = 0
    private(set) var parkedCount = 0
    private(set) var matchedCount = 0
    var isAdjusting: Bool { adjustOnResume && !active }
    // Opening the drawer suspends discovery. Queue early clicks until the
    // first safe result so they cannot prevent the verification they need.
    var isDrawerSafe: Bool { active && (!allowDivider || placement != .checking) }

    /// A user-initiated support copy contains no app names, IDs, labels,
    /// messages, coordinates, notification counts or persistent identifiers.
    var diagnostic: String {
        "placement=\(placement.rawValue) matched=\(matchedCount) parked=\(parkedCount) hidden=\(foldedCount)"
    }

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
        placement = allowDivider ? .checking : .mirror
        usedManualPosition = adjusting
        startTime = ProcessInfo.processInfo.systemUptime
        if adjusting { settlingSince = startTime }
        schedule(after: 0.18)
    }

    func stop(keepDivider: Bool = false) {
        token &+= 1
        pending?.cancel()
        pending = nil
        reading = false
        active = false
        placement = .checking
        parkedCount = 0
        matchedCount = 0
        positionCorrection = 0
        changed = false
        catalog = []
        witnessed = []
        originalOverflow = []
        surveyedNewButton = false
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
        if retries.exhausted { retries = ClassicRetry(); positionCorrection = 0 }
        if protectNewOwner {
            token &+= 1
            pending?.cancel()
            pending = nil
            reading = false
            changed = false
            releaseDivider(remove: true)
            positionCorrection = 0
            placement = allowDivider ? .checking : .mirror
            retries = ClassicRetry()
        }
        if reading {
            changed = true
        } else {
            schedule(after: 0.4)
        }
    }

    func drawerClosed() {
        // Do not reset an exhausted placement budget on every user click.
        if active && !reading { schedule(after: 0.45) }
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
        let needWindows = allowDivider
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
        // Tahoe may omit the wide separator itself. Never mix parked or
        // stale off-screen windows into the independent list of visible slots.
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
        // A padded status window can be wider than its button content.
        let rect = window.frame
        guard rect.size.width > 0, rect.size.height > 0, !rect.isInfinite, top.isFinite,
              rect.minX.isFinite, rect.maxX.isFinite, rect.minY.isFinite, rect.maxY.isFinite else { return nil }
        return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }

    /// A retained AX handle can be reused for a different button. Require
    /// the identifier and owner to agree across both settled readings.
    private func sameButton(_ first: MenuItemRef, _ second: MenuItemRef) -> Bool {
        first.bundleID == second.bundleID && first.identifier == second.identifier && first.sameElement(as: second)
    }

    private func current(_ previous: [MenuItemRef], in items: [MenuItemRef]) -> [MenuItemRef] {
        previous.compactMap { old in
            let found = items.filter { sameButton(old, $0) }
            guard found.count == 1, let item = found.first,
                  item.classic?.isCurrent(pid: item.pid, id: item.bundleID) == true else { return nil }
            return item
        }
    }

    private func update(_ snapshot: ClassicMenuSnapshot, windows: [CGRect], changed: Bool) {
        let old = catalog.filter { $0.classic?.isCurrent(pid: $0.pid, id: $0.bundleID) == true }
        let unanswered = snapshot.unanswered.union(snapshot.unresolved)
        let incomplete = !snapshot.completeExceptForUnplacedItems || old.contains { unanswered.contains($0.pid) }
        catalog = snapshot.items
        if incomplete {
            // Keep prior buttons for a slow owner in the inventory. A missing
            // response must never authorize a new fold or a duplicate button.
            let fresh = Dictionary(grouping: catalog, by: \.pid)
            let previous = Dictionary(grouping: old, by: \.pid)
            let retained = old.filter { item in
                guard snapshot.confirmedOwners.contains(item.pid) else {
                    return fresh[item.pid] == nil && (snapshot.interrupted || unanswered.contains(item.pid))
                }
                // Even a bar with no usable buttons can establish which
                // children are gone, disabled or hidden. Only carry over
                // an uncertain handle with no conflicting identity.
                let group = fresh[item.pid] ?? []
                guard unanswered.contains(item.pid), snapshot.unreadable.contains(item.button),
                      snapshot.unreadableIDs[item.button].map({ $0 == item.identifier }) ?? true,
                      let known = previous[item.pid], group.count < known.count else { return false }
                return group.allSatisfy { current in
                    !item.sameElement(as: current) && known.contains { sameButton($0, current) }
                }
            }
            catalog += retained
            if retained.contains(where: { snapshot.unreadable.contains($0.button) }) {
                // Preserve the previous row order during partial refreshes.
                // Reuse fresh metadata wherever the handle still matches.
                let merged = Dictionary(grouping: catalog, by: \.pid)
                let known = old.compactMap { prior in merged[prior.pid]?.first { sameButton(prior, $0) } }
                let added = snapshot.items.filter { item in
                    previous[item.pid]?.contains { sameButton(item, $0) } != true
                }
                catalog = known + added
            }
        }
        let candidates = catalog.filter { !pins.keepsVisible($0.bundleID) }
        let pinned = catalog.filter { pins.keepsVisible($0.bundleID) }.map(\.frame)
        var row = [MenuItemRef]()
        var delay: TimeInterval = incomplete ? 3 : 6
        defer {
            publish(catalog, row)
            schedule(after: delay)
        }
        guard allowDivider else { placement = .mirror; row = candidates; return }
        let screens = NSScreen.screens
        guard let screen = screens.first else {
            releaseDivider(remove: true)
            placement = .unavailable
            parkedCount = 0
            matchedCount = 0
            return
        }
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        let others = screens.dropFirst().map {
            CGRect(x: $0.frame.minX, y: screen.frame.maxY - $0.frame.maxY,
                   width: $0.frame.width, height: $0.frame.height)
        }
        let trayFrame = frame(tray, top: screen.frame.maxY)
        let layout = ClassicLayout(screen: bounds, tray: trayFrame ?? .zero, items: candidates.map(\.frame),
                                   protected: snapshot.blocked + pinned, windows: windows, otherScreens: others)
        let usableBar = trayFrame.map(layout.hasVisibleSlot(at:)) ?? false
        // On the narrow bar, rule out every unidentified slot before
        // treating a missing position as overflow. Once expanded, keep
        // only identities already verified by the narrow survey below.
        let accountedFor = fold == nil && candidates.contains { $0.frame.isEmpty } &&
            layout.canPresentUnplaced(excluding: frame(divider, top: screen.frame.maxY))
        let outside = layout.parkedIndices.map { candidates[$0] }
        let parked = outside.filter { item in
            let reportedVisible = item.classic?.visibleInExtrasBar
            guard reportedVisible != true else { return false }
            // A stale AX read may have a nonempty offscreen position. Keep
            // the last confirmed slot as a veto until it actually disappears.
            if let before = witnessed.first(where: { $0.item.sameElement(as: item) }),
               !usableBar || before.remains(in: layout) { return false }
            guard item.frame.isEmpty else { return true }
            guard usableBar || originalOverflow.contains(where: { sameButton($0, item) }) else { return false }
            if reportedVisible == false || accountedFor { return true }
            return fold?.parked.contains {
                sameButton($0, item) && $0.classic?.visibleInExtrasBar == nil
            } == true
        }
        // Even the slim separator may displace a button on a crowded bar.
        // Until a fold is confirmed, only carry forward overflow that already
        // existed before insertion. Removing the divider restores the rest.
        let visible = layout.visibleIndices
        if divider == nil {
            originalOverflow = parked
            let seen = usableBar ? visible.map { Witness(item: candidates[$0], tray: layout.tray) } : []
            witnessed = seen + witnessed.filter { prior in
                outside.contains { $0.sameElement(as: prior.item) } &&
                    (!usableBar || prior.remains(in: layout))
            }
        }
        row = current(originalOverflow, in: parked)
        parkedCount = row.count
        if fold == nil { matchedCount = visible.count }
        guard !candidates.isEmpty, !incomplete, usableBar, let trayRect = trayFrame,
              let width = ClassicLayout.length(for: screens.map({ $0.frame.width })) else {
            let reason: Placement = incomplete ? .incomplete : candidates.isEmpty ? .empty : .unavailable
            if fold != nil { fallBack(reason) }
            else { releaseDivider(remove: true); placement = reason }
            return
        }
        guard retries.permitsAttempt() else {
            if placement == .checking { placement = .unverified }
            return
        }
        if let fold {
            let targets = current(fold.targets, in: candidates)
            let displaced = current(fold.displaced, in: parked)
            let rightOwners = current(fold.rightOwners, in: candidates)
            let shift = trayRect.minX - fold.tray.minX
            let edge = fold.edge + shift
            // A running app can add an extra without a workspace launch.
            // Survey the narrow bar again before claiming or stranding it.
            let unaccounted = candidates.contains { item in
                !fold.inventory.contains { sameButton($0, item) } &&
                    !layout.isOnRight(item.frame, of: edge)
            }
            if unaccounted {
                // Avoid an endless loop if the owner recreates its button
                // after every expansion. A genuinely new sibling gets a
                // fresh survey, while repeated churn has a bounded budget.
                if surveyedNewButton { fallBack(.unverified) }
                else {
                    surveyedNewButton = true
                    releaseDivider(remove: true)
                    placement = .checking
                }
                delay = 0.45
                return
            }
            func confirmedRightOwner(_ previous: MenuItemRef, _ owner: MenuItemRef) -> Bool {
                guard owner.classic?.visibleInExtrasBar != false else { return false }
                if visible.contains(where: { sameButton(candidates[$0], owner) }) {
                    return layout.isOnRight(owner.frame, of: edge)
                }
                // An AX position can lag behind the physical slot. Accept
                // a horizontal shift only while the original slot remains
                // visible and this exact button is still its sole occupant.
                let dx = previous.frame.midX < fold.tray.midX ? shift : 0
                let expected = previous.frame.offsetBy(dx: dx, dy: 0)
                guard owner.frame.size == expected.size, owner.frame.minY == expected.minY,
                      !owner.frame.intersection(expected).isEmpty, layout.isOnRight(expected, of: edge) else {
                    return false
                }
                let occupied = layout.rightSlots(after: edge).filter { !$0.intersection(owner.frame).isEmpty }
                guard occupied.count == 1, let slot = occupied.first, !slot.intersection(expected).isEmpty,
                      slot.intersection(trayRect).isEmpty,
                      layout.protected.allSatisfy({ slot.intersection($0).isEmpty }) else { return false }
                return !candidates.contains { !sameButton($0, owner) && !slot.intersection($0.frame).isEmpty }
            }
            // A target can move to a right-hand slot that another button
            // also claims. A unique owner is not required to reject the fold.
            guard let wide = frame(divider, top: screen.frame.maxY), wide.width > 100,
                  targets.count == fold.targets.count,
                  displaced.count == fold.displaced.count,
                  rightOwners.count == fold.rightOwners.count,
                  zip(fold.rightOwners, rightOwners).allSatisfy(confirmedRightOwner),
                  targets.allSatisfy({
                      $0.classic?.visibleInExtrasBar != true && !layout.onAnotherScreen($0.frame) &&
                          !layout.hasMatchingSlot(at: $0.frame)
                  }) else { fallBack(.unverified); return }

            // On some hosts the proxy adopts the wide length but keeps the
            // old slim origin. A right edge beyond the display is impossible.
            // Re-anchor only that case, using the measured pre-fold edge plus
            // any change in tray width. Independent slot checks still apply.
            let expanded = wide.maxX > bounds.maxX + 1
                ? CGRect(x: edge - wide.width, y: wide.minY, width: wide.width, height: wide.height)
                : wide
            // A missing frame can also mean the button moved to a new
            // slot on either bar. The spacer itself may cross displays.
            func unplaced(_ item: MenuItemRef) -> Bool {
                item.frame.isEmpty && item.classic?.visibleInExtrasBar == nil
            }
            let uncertain = targets.contains(where: unplaced) || parked.contains(where: unplaced)
            guard layout.preservesRightSlots(fold.right, from: fold.edge, after: edge,
                                             requireKnownAdditions: uncertain),
                  !uncertain || layout.otherSlots.allSatisfy({ $0 == expanded || fold.otherSlots.contains($0) }) else {
                row.removeAll(where: unplaced)
                parkedCount = row.count
                fallBack(.unverified)
                return
            }
            guard layout.confirmsFold(rightEdge: edge, expandedDivider: expanded,
                                       previouslyVisible: fold.targets.map { $0.frame.offsetBy(dx: shift, dy: 0) }),
                  layout.visibleProtectedCount >= fold.protectedCount else {
                fallBack(.unverified)
                return
            }
            verificationTimeout?.cancel()
            verificationTimeout = nil
            if foldedCount > 0 { surveyedNewButton = false }
            retries.confirm()
            let overflow = current(fold.parked, in: parked) + displaced
            foldedCount = targets.count + max(0, overflow.count - row.count)
            placement = .verified
            row = overflow + targets
            return
        }
        if let since = settlingSince, ProcessInfo.processInfo.systemUptime - since > 7 {
            fallBack(.misplaced)
            return
        }
        guard !changed else {
            proposal = []
            placement = divider == nil ? .incomplete : .checking
            delay = 0.45
            return
        }
        if divider == nil {
            guard let automatic = layout.preferredPosition else {
                placement = row.count == candidates.count ? .overflow : .blocked
                return
            }
            let offset = defaults.integer(forKey: Self.manualKey)
            let saved = !triedSavedOffset && (1..<10_000).contains(offset) && CGFloat(offset) < bounds.width
            if saved { triedSavedOffset = true }
            usedManualPosition = saved
            let boundary = bounds.maxX - CGFloat(automatic - 1)
            expectedEdge = boundary
            // The act of inserting a narrow separator can itself overflow a
            // crowded display. Keep a pre-insertion witness for every slot
            // at and beyond the first protected or unidentified control.
            initialRight = layout.rightSlots(after: boundary)
            let adjusted = max(1, min(Int(bounds.width) - 1, automatic + positionCorrection))
            placement = .checking
            installDivider(position: saved ? offset : adjusted)
            delay = 0.42
            return
        }
        guard let line = frame(divider, top: screen.frame.maxY) else { fallBack(.misplaced); return }
        let indices = layout.foldable(before: line)
        let suffixIntact = expectedEdge.map {
            layout.preservesRightSlots(initialRight, from: $0, after: $0)
        } ?? true
        guard !indices.isEmpty, suffixIntact else {
            // Preferred Position is only a hint. Use the measured error for
            // the next bounded retry, never moving someone else's button.
            if !usedManualPosition, let expectedEdge, line.width < 100, bounds.contains(line) {
                let error = max(-80, min(80, line.maxX - expectedEdge))
                positionCorrection = max(-120, min(120, positionCorrection + Int(error.rounded())))
            }
            fallBack(.misplaced)
            return
        }
        let group = indices.map { candidates[$0] }
        placement = .checking
        // Require two matching settled reads and at least one second of
        // layout time after launch. Check the real slot order on both reads.
        guard group.count == proposal.count, zip(group, proposal).allSatisfy(sameButton),
              ProcessInfo.processInfo.systemUptime - startTime >= 1 else {
            proposal = group
            delay = 0.55
            return
        }
        guard let divider, let button = divider.button else { fallBack(.misplaced); return }
        // The slim divider can displace a button while its neighbor takes
        // the same slot. Keep those identities separate from proven overflow
        // until a wide scan confirms both the button and the vanished slot.
        let occupied = witnessed.filter {
            $0.item.frame.maxX <= line.maxX + 1 && $0.remains(in: layout)
        }
        // Include buttons that lost their frame. The wide scan must confirm
        // their overflow too, or the divider must be removed.
        let displaced = current(occupied.map(\.item), in: outside)
        // A new occupant can take the exact slot of a right-hand app. Keep
        // the known owners as well as the independent physical slot checks.
        let rightOwners = visible.filter { !indices.contains($0) }.map { candidates[$0] }
        fold = Fold(targets: group, parked: parked, displaced: displaced, inventory: candidates,
                    rightOwners: rightOwners,
                    edge: line.maxX, tray: trayRect,
                    right: layout.rightSlots(after: line.maxX), otherSlots: layout.otherSlots,
                    protectedCount: layout.visibleProtectedCount)
        proposal = []
        button.title = ""
        button.isEnabled = false
        button.toolTip = nil
        divider.length = width
        // A busy owner or held Command key must not leave a tentative
        // expansion in place. Invalidate any read made before rollback.
        let expected = token
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, self.token == expected, let fold = self.fold,
                  self.verificationTimeout != nil else { return }
            self.token &+= 1
            self.pending?.cancel()
            self.pending = nil
            self.reading = false
            self.fallBack(.unverified)
            let surviving = self.current(self.originalOverflow, in: fold.parked)
            self.parkedCount = surviving.count
            self.publish(self.catalog, surviving)
            self.schedule(after: 0.45)
        }
        verificationTimeout = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: deadline)
        delay = 0.4
    }

    private func installDivider(position: Int?) {
        guard allowDivider, divider == nil else { return }
        if let position { defaults.set(position, forKey: "NSStatusItem Preferred Position " + Self.dividerName) }
        let item = NSStatusBar.system.statusItem(withLength: Self.slim)
        item.autosaveName = Self.dividerName
        item.isVisible = true
        divider = item
        settlingSince = ProcessInfo.processInfo.systemUptime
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
        fold = nil
        proposal = []
        expectedEdge = nil
        initialRight = []
        settlingSince = nil
        usedManualPosition = false
        foldedCount = 0
        verificationTimeout?.cancel()
        verificationTimeout = nil
        guard let divider else { return }
        showLine()
        if remove {
            NSStatusBar.system.removeStatusItem(divider)
            self.divider = nil
        }
    }

    private func fallBack(_ reason: Placement) {
        retries.failed()
        releaseDivider(remove: true)
        placement = reason
    }
}
