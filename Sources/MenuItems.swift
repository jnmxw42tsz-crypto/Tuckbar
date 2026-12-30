import AppKit
import ApplicationServices

/// Only an invalid handle *before* dispatch can start a fresh lookup.
/// A button can disappear as its app handles the first press.
enum DirectPressResult {
    case handled, stale, refused, unsupported

    /// These errors describe the requested action only after dispatch.
    /// A failed identity check or action-list read cannot establish support.
    static func action(_ result: AXError) -> Self {
        switch result {
        case .success, .cannotComplete: return .handled
        case .actionUnsupported, .notImplemented: return .unsupported
        default: return .refused
        }
    }

    /// Some AppKit controls report success when an unsupported AXShowMenu
    /// is sent. An authoritative action list is stronger evidence. If it
    /// cannot be read, the original one-shot request is still available.
    static func secondaryRefusal(_ result: AXError, actions: [String]?) -> Self? {
        if result == .invalidUIElement { return .stale }
        if result == .success, let actions, !actions.contains(kAXShowMenuAction) { return .unsupported }
        return nil
    }

    /// AppKit can also accept an unadvertised AXPress without opening anything.
    /// Only a complete list for an app button can bypass that first request.
    static func hostedPress(secondary: Bool, system: Bool, readActions: () -> (AXError, [String]?)?,
                            perform: (String) -> Self) -> Self {
        if !secondary {
            if !system {
                guard let (status, names) = readActions() else { return .refused }
                if status == .invalidUIElement { return .stale }
                if status == .success, let names, !names.contains(kAXPressAction) {
                    return names.contains(kAXShowMenuAction) ? perform(kAXShowMenuAction) : .unsupported
                }
            }
            // A modal timeout can mean the press already succeeded.
            let primary = perform(kAXPressAction)
            // A refused app action can offer the original for a manual
            // click. Only system controls keep their legacy menu fallback.
            guard system, primary == .unsupported else { return primary }
        }
        guard let (status, names) = readActions() else { return .refused }
        let result = secondaryRefusal(status, actions: names) ?? perform(kAXShowMenuAction)
        // The system fallback follows an attempted primary press. Even if
        // its menu lookup goes stale, never replay that press on a replacement.
        return !secondary && result == .stale ? .refused : result
    }

    func canRefresh(_ item: some DirectPressTarget, uniqueID: Bool) -> Bool {
        self == .stale && uniqueID && !item.identifier.isEmpty
    }

    /// The original AX handle can outlive its identity. A contradictory
    /// field is not an invalid handle and cannot authorize a replacement.
    static func matches(_ item: some DirectPressTarget, system: Bool, fromHit: Bool,
                        role: String?, identifier: AnyObject, subrole: String?, enabled: AnyObject) -> Bool {
        guard role == kAXMenuBarItemRole || (!system && !fromHit && role == kAXButtonRole),
              !fromHit || subrole == "AXMenuExtra",
              ClassicMenu.optionalField(enabled, as: Bool.self), enabled as? Bool != false else { return false }
        return item.matchesIdentifier(identifier, system: system)
    }
}

protocol DirectPressTarget: BarMember {
    associatedtype Handle: Hashable
    var button: Handle { get }
    var knownButtons: Set<Handle> { get }
}

extension DirectPressTarget {
    // Use the same identity checks for clicks, badge numbers and artwork.
    // A timed-out AX read is different from a button with no identifier.
    func matchesIdentifier(_ raw: AnyObject, system: Bool = false) -> Bool {
        guard ClassicMenu.optionalField(raw, as: String.self) else { return false }
        let current = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return current == (system ? bundleID : identifier)
    }

    func replacement(in candidates: [Self]) -> Self? {
        // A reappearing handle can have a changed ID while a sibling
        // inherits the old one. Neither is a safe retry target.
        guard !identifier.isEmpty, !candidates.contains(where: { sameElement(as: $0) }) else { return nil }
        let matches = candidates.filter {
            $0.pid == pid && $0.bundleID == bundleID && $0.identifier == identifier
        }
        // The same replacement handle may have changed identity while
        // reading the host. Counting only matches would miss its other ID.
        // A former sibling can inherit a removed button's identifier.
        // That existing handle is not a replacement for either clicks
        // or live artwork, even when it now has the only matching name.
        guard let match = matches.first, matches.count == 1, !knownButtons.contains(match.button),
              candidates.filter({ match.sameElement(as: $0) }).count == 1 else { return nil }
        return match
    }
}

struct MenuItemRef: DirectPressTarget {
    let bundleID: String
    let pid: pid_t
    let name: String
    let detail: String
    let slot: Int
    let frame: CGRect
    let button: AXUIElement
    let identifier: String
    fileprivate let fromHit: Bool
    private(set) var classic: ClassicMenuOrigin?
    // A PID can be recycled. Keep the process object and record a single
    // hosted slot only when discovery saw a complete, live bar.
    fileprivate(set) var originalOwner: NSRunningApplication?
    fileprivate(set) var singleHosted = false
    fileprivate(set) var knownButtons = Set<AXUIElement>()

    static func classicButton(_ button: AXUIElement, origin: ClassicMenuOrigin, id: String,
                              slot: Int, frame: CGRect, identifier: String, detail: String,
                              knownButtons: Set<AXUIElement> = []) -> Self {
        let app = origin.application
        return Self(bundleID: id, pid: app.processIdentifier, name: app.localizedName ?? id,
                    detail: detail, slot: slot, frame: frame, button: button, identifier: identifier,
                    fromHit: false, classic: origin, knownButtons: knownButtons)
    }

    // A direct extras-bar reference has no corresponding host rectangle.
    var isSupplementary: Bool { fromHit && frame == .zero }

    func sameElement(as other: MenuItemRef) -> Bool {
        pid == other.pid && CFEqual(button, other.button)
    }

    func matches(_ other: MenuItemRef) -> Bool {
        guard pid == other.pid, bundleID == other.bundleID else { return false }
        return sameElement(as: other) || (!identifier.isEmpty && identifier == other.identifier)
    }
}

enum MenuItems {
    private static let agentID = "com.apple.MenuBarAgent"
    private static let extraPrefix = "com.apple.menuextra."

    private struct Hosted {
        let element: AXUIElement
        let pid: pid_t
        let frame: CGRect
        let placeholder: Bool
        var group: AXUIElement?
    }

    private struct Bar {
        var buttons: [Hosted] = []
        var controls: [Hosted] = []
        var liveCount = 0
        var complete = true
    }

    // All access is on the serial discovery queue. Keep each refresh
    // consistent without reusing any host frames across separate refreshes.
    private static var snapshot: [Bar]?
    static func withSnapshot<T>(_ body: () -> T) -> T {
        guard snapshot == nil else { return body() }
        snapshot = bars()
        defer { snapshot = nil }
        return body()
    }

    /// A single logical item has a group in several copies of the bar. Count
    /// groups even when the group's child still points to its owner's root.
    static func slotCounts() -> [pid_t: Int] {
        hostCounts(in: bars()).filter { candidate($0.key) != nil }
    }

    /// On a crowded bar several apps can have the same collapsed rectangle.
    /// Use a slot solely as evidence that its owner participates. Never map
    /// these coordinates to an action or merge them with a real button.
    static func placeholderOnlyOwners() -> [pid_t: String] {
        let windows = bars()
        guard hasLiveBar(in: windows) else { return [:] }
        let groups = Dictionary(grouping: windows.flatMap(\.buttons), by: \.pid)
        var owners: [pid_t: String] = [:]
        for (pid, entries) in groups where entries.allSatisfy(\.placeholder) {
            if let id = candidate(pid)?.bundleIdentifier { owners[pid] = id }
        }
        return owners
    }

    private static func hostCounts(in windows: [Bar]) -> [pid_t: Int] {
        var counts: [pid_t: Int] = [:]
        for bar in windows {
            for (pid, entries) in Dictionary(grouping: bar.buttons, by: \.pid) {
                counts[pid] = max(counts[pid] ?? 0, entries.count)
            }
        }
        return counts
    }

    /// Inactive copies and interrupted host reads cannot establish removal.
    static func hasLiveBar() -> Bool { hasLiveBar(in: bars()) }

    private static func hasLiveBar(in windows: [Bar]) -> Bool {
        guard windows.allSatisfy(\.complete) else { return false }
        return windows.contains { bar in
            bar.buttons.contains {
                !$0.placeholder && !$0.frame.isEmpty && ($0.pid == getpid() || candidate($0.pid) != nil)
            }
        }
    }

    // A live AX identity survives changes in position, title and width.
    private struct Slot {
        let pid: pid_t
        let number: Int
        let detail: String
        let identifier: String
    }
    private static var slots: [String: [AXUIElement: Slot]] = [:]

    static func scan() -> [MenuItemRef] {
        let windows = bars()
        let counts = hostCounts(in: windows)
        let buttons = discover(in: windows, counts: counts)
        let live = Set(buttons.map(\.element))
        let handles = Dictionary(grouping: buttons, by: \.pid).mapValues { Set($0.map(\.element)) }
        var capacity = counts
        let complete = hasLiveBar(in: windows)
        if !complete {
            for assigned in slots.values {
                for (pid, prior) in Dictionary(grouping: assigned.values, by: \.pid) {
                    capacity[pid] = max(capacity[pid] ?? 0, prior.count)
                }
            }
        }
        var seen = Set<AXUIElement>()
        var stalled = Set<pid_t>()
        var items: [MenuItemRef] = []
        var current: [String: [AXUIElement: Slot]] = [:]
        let deadline = ProcessInfo.processInfo.systemUptime + 1.5
        for entry in buttons.sorted(by: { $0.frame.minX < $1.frame.minX }) {
            guard seen.insert(entry.element).inserted,
                  let app = candidate(entry.pid), let id = app.bundleIdentifier else { continue }

            if current[id] == nil {
                let prior = slots[id] ?? [:]
                var kept = prior.filter { live.contains($0.key) }
                // Reserve ordinals for unresolved siblings without returning
                // stale handles or accumulating old identities on every scan.
                for (button, slot) in prior where kept[button] == nil {
                    guard (capacity[slot.pid] ?? 0) > (handles[slot.pid]?.count ?? 0) else { continue }
                    kept[button] = slot
                    capacity[slot.pid]? -= 1
                }
                current[id] = kept
            }
            let previous = current[id]?[entry.element]
            let name = app.localizedName ?? id
            let detail: String
            let identifier: String
            // Never put a changing chat status in the row's static title.
            // Counts and color descriptions come from dedicated live reads.
            if !stalled.contains(entry.pid), ProcessInfo.processInfo.systemUptime < deadline,
               let values = buttonAttributes(entry.element, firstVisit: previous == nil,
                                             identityOnly: MenuBarPins.liveApps.contains(id)) {
                guard let role = values[0] as? String, role == kAXButtonRole || role == kAXMenuBarItemRole else {
                    current[id]?.removeValue(forKey: entry.element)
                    continue
                }
                guard ClassicMenu.optionalField(values[1], as: String.self) else {
                    current[id]?.removeValue(forKey: entry.element)
                    continue
                }
                identifier = (values[1] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let labels = values.dropFirst(2).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                detail = String((labels.first { !$0.isEmpty && $0 != name } ?? "").prefix(100))
            } else {
                // A busy owner can stall while redrawing stats. Only reuse a
                // label for the exact same previously validated, still-hosted button.
                stalled.insert(entry.pid)
                guard let previous else { continue }
                detail = previous.detail
                identifier = previous.identifier
            }
            var slot = previous?.number ?? 0
            if previous == nil {
                while current[id]?.values.contains(where: { $0.number == slot }) == true { slot += 1 }
            }
            current[id]?[entry.element] = Slot(pid: entry.pid, number: slot, detail: detail, identifier: identifier)
            items.append(MenuItemRef(bundleID: id, pid: entry.pid, name: name, detail: detail, slot: slot,
                                     frame: entry.frame, button: entry.element, identifier: identifier,
                                     fromHit: entry.placeholder, originalOwner: app,
                                     singleHosted: complete && counts[entry.pid] == 1 &&
                                        OriginalAnchor.hitPoint(in: entry.frame) != nil,
                                     knownButtons: handles[entry.pid] ?? []))
        }
        // Filtering can remove an entire bundle from the host. Retain its
        // identities only while the original process still owns that bundle.
        for (id, assigned) in slots where current[id] == nil {
            current[id] = assigned.filter { candidate($0.value.pid)?.bundleIdentifier == id }
        }
        slots = current.filter { !$0.value.isEmpty }
        return items
    }

    private static func buttonAttributes(_ element: AXUIElement, firstVisit: Bool, identityOnly: Bool) -> [AnyObject]? {
        let identity = [kAXRoleAttribute, kAXIdentifierAttribute]
        if identityOnly { return read(element, identity) }
        let keys = identity + [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute]
        if let values = read(element, keys, timeout: firstVisit ? 0.35 : 0.15) { return values }
        // On first discovery a slow dynamic title shouldn't cost the entire app.
        return firstVisit ? read(element, identity, timeout: 0.12) : nil
    }

    // Re-check the owner, role and identifier on every status sample. Keep
    // the title and the identity in the same call when reading a count.
    private static func statusFields(_ item: MenuItemRef, includeTitle: Bool) -> [AnyObject]? {
        var keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXIdentifierAttribute]
        if includeTitle { keys += [kAXTitleAttribute, "AXStatusLabel"] }
        var pid: pid_t = 0
        guard AXIsProcessTrusted(), AXUIElementGetPid(item.button, &pid) == .success,
              pid == item.pid, let app = candidate(pid), app.bundleIdentifier == item.bundleID,
              item.classic?.isCurrent(pid: pid, id: item.bundleID) ?? (item.originalOwner?.isEqual(app) == true),
              let fields = read(item.button, keys, timeout: includeTitle ? 0.09 : 0.075),
              let role = fields[0] as? String, role == kAXButtonRole || role == kAXMenuBarItemRole,
              item.classic == nil || (ClassicMenu.optionalField(fields[1], as: String.self) &&
                  ClassicMenu.accepts(role: role, subrole: fields[1] as? String)),
              !item.fromHit || (role == kAXMenuBarItemRole && fields[1] as? String == "AXMenuExtra"),
              item.matchesIdentifier(fields[2])
        else { return nil }
        return fields
    }

    static func artworkButton(_ item: MenuItemRef) -> AXUIElement? {
        statusFields(item, includeTitle: false) == nil ? nil : item.button
    }

    static func weChatBadge(_ item: MenuItemRef) -> String? {
        guard item.bundleID == BadgeState.weChat, let fields = statusFields(item, includeTitle: true),
              ClassicMenu.optionalField(fields[3], as: String.self) else { return nil }
        let status = DockBadges.statusText(fields[4])
        guard status != nil || ClassicMenu.optionalField(fields[4], as: String.self) else { return nil }
        return DockBadges.weChatCount(title: fields[3] as? String, status: status)
    }

    private static func candidate(_ pid: pid_t) -> NSRunningApplication? {
        guard pid != getpid(), let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier,
              MenuBarPins.canPin(id) else { return nil }
        return app
    }

    // Keep one view per owner. A menu extra returned by hit testing can be a
    // different AX object from the AXButton representing the same status item.
    private static func discover(in windows: [Bar], counts: [pid_t: Int]) -> [Hosted] {
        let copies = windows.sorted { $0.liveCount > $1.liveCount }.map {
            Dictionary(grouping: $0.buttons, by: \.pid)
        }
        var direct: [pid_t: [Hosted]] = [:]
        for owners in copies {
            for (pid, entries) in owners where pid != getpid() {
                let live = entries.filter { !$0.placeholder }
                if live.count > (direct[pid]?.count ?? 0) { direct[pid] = live }
            }
        }
        var best = direct
        let unresolved = counts.filter { $0.key != getpid() && (direct[$0.key]?.count ?? 0) < $0.value }.keys
        guard !unresolved.isEmpty else { return best.values.flatMap { $0 } }
        let present = Set(direct.keys.compactMap { candidate($0)?.bundleIdentifier })
        let deadline = ProcessInfo.processInfo.systemUptime + 0.6
        for pid in unresolved {
            guard let id = candidate(pid)?.bundleIdentifier,
                  direct[pid] != nil || !present.contains(id) else { continue }
            let expected = Set((direct[pid] ?? []).map(\.element))
            // A later copy may have more valid slots at the same coordinates.
            // Reuse the hit, but build a separate verified set for each copy.
            var checked: [(frame: CGRect, hit: AXUIElement?)] = []
            func verifiedHit(_ frame: CGRect) -> AXUIElement? {
                if let result = checked.first(where: { $0.frame == frame }) { return result.hit }
                guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
                let hit = extraAt(frame, pid: pid)
                checked.append((frame, hit))
                return hit
            }
            for owners in copies {
                guard let entries = owners[pid], entries.count > (best[pid]?.count ?? 0) else { continue }
                var batch = entries.filter { !$0.placeholder }
                guard Set(batch.map(\.element)) == expected else { continue }
                // A mixed bar is safe only when each existing sibling resolves
                // to a distinct extra here. Never join slots across displays.
                var hits = Set<AXUIElement>()
                for sibling in batch {
                    guard let hit = verifiedHit(sibling.frame) else { break }
                    hits.insert(hit)
                }
                guard hits.count == batch.count else { continue }
                for entry in entries where entry.placeholder {
                    guard !entry.frame.isEmpty,
                          !batch.contains(where: { !$0.frame.intersection(entry.frame).isEmpty }),
                          let hit = verifiedHit(entry.frame), !expected.contains(hit),
                          hits.insert(hit).inserted else { continue }
                    batch.append(Hosted(element: hit, pid: pid, frame: entry.frame, placeholder: true))
                }
                if batch.count > (best[pid]?.count ?? 0) { best[pid] = batch }
            }
        }
        return best.values.flatMap { $0 }
    }

    private static func extraAt(_ frame: CGRect, pid: pid_t) -> AXUIElement? {
        guard let hit = elementAt(frame, pid: pid),
              let values = read(hit, [kAXRoleAttribute, kAXSubroleAttribute, "AXFrame"]),
              values[0] as? String == kAXMenuBarItemRole, values[1] as? String == "AXMenuExtra",
              CFGetTypeID(values[2]) == AXValueGetTypeID() else { return nil }
        var bounds = CGRect.zero
        guard AXValueGetValue(values[2] as! AXValue, .cgRect, &bounds),
              bounds.contains(CGPoint(x: frame.midX, y: frame.midY)),
              frame.contains(CGPoint(x: bounds.midX, y: bounds.midY)) else { return nil }
        return hit
    }

    /// Resolve the original owner's current handles without exposing any
    /// status items. Avoid the display scan's cached IDs and deduplication.
    static func replacement(for item: MenuItemRef, shouldProceed: () -> Bool) -> MenuItemRef? {
        guard shouldProceed(), !item.identifier.isEmpty, !BarPolicy.nativeMeter(item.bundleID) else { return nil }
        let system = item.bundleID.hasPrefix(extraPrefix)
        let windows = bars()
        guard shouldProceed(), !windows.isEmpty, windows.allSatisfy(\.complete) else { return nil }
        let entries: [Hosted]
        if system {
            guard let bar = windows.max(by: { $0.liveCount < $1.liveCount }), bar.liveCount > 0 else { return nil }
            entries = bar.controls
        } else {
            guard candidate(item.pid)?.bundleIdentifier == item.bundleID,
                  let count = hostCounts(in: windows)[item.pid] else { return nil }
            let ownerBars = windows.map { bar in
                Bar(buttons: bar.buttons.filter { $0.pid == item.pid }, liveCount: bar.liveCount)
            }
            entries = discover(in: ownerBars, counts: [item.pid: count])
            // An unresolved sibling could share the selected identifier.
            guard entries.count == count else { return nil }
        }
        var candidates: [MenuItemRef] = []
        for entry in entries {
            guard shouldProceed(), entry.pid == item.pid else { return nil }
            let button: AXUIElement
            if system {
                guard !entry.placeholder, let control = elements(entry.element, kAXChildrenAttribute)?.first
                else { return nil }
                button = control
            } else {
                button = entry.element
            }
            var pid: pid_t = 0
            guard AXUIElementGetPid(button, &pid) == .success, pid == item.pid,
                  let fields = read(button, [kAXRoleAttribute, kAXIdentifierAttribute]),
                  let role = fields[0] as? String else { return nil }
            guard role == kAXMenuBarItemRole || (!system && role == kAXButtonRole) else { continue }
            guard let id = fields[1] as? String else { return nil }
            let identifier = id.trimmingCharacters(in: .whitespacesAndNewlines)
            // Preserve all sibling identities for replacement(in:).
            candidates.append(MenuItemRef(bundleID: item.bundleID, pid: pid, name: item.name,
                                          detail: item.detail, slot: item.slot, frame: entry.frame,
                                          button: button, identifier: identifier, fromHit: entry.placeholder,
                                          originalOwner: item.originalOwner))
        }
        return item.replacement(in: candidates)
    }

    static func press(_ item: MenuItemRef, secondary: Bool, uniqueID: Bool = false,
                      shouldProceed: () -> Bool) -> DirectPressResult {
        if let origin = item.classic {
            // A classic status item belongs to its application's own extras
            // bar. No lookup or retry on this path may consult the host.
            guard let target = ClassicMenu.target(item, origin: origin, uniqueID: uniqueID,
                                                   shouldProceed: shouldProceed) else { return .refused }
            return ClassicMenu.perform(target.button, secondary: secondary, origin: origin,
                                       id: item.bundleID, shouldProceed: shouldProceed)
        }
        let system = item.bundleID.hasPrefix(extraPrefix)
        guard shouldProceed(), AXIsProcessTrusted(), !BarPolicy.nativeMeter(item.bundleID),
              let owner = NSRunningApplication(processIdentifier: item.pid), !owner.isTerminated,
              owner.bundleIdentifier == (system ? agentID : item.bundleID),
              system || (item.originalOwner?.isTerminated == false &&
                          item.originalOwner?.isEqual(owner) == true) else { return .refused }
        var pid: pid_t = 0
        let identity = AXUIElementGetPid(item.button, &pid)
        guard identity == .success else { return identity == .invalidUIElement ? .stale : .refused }
        guard pid == item.pid else { return .refused }
        var failure = DirectPressResult.refused
        let keys = [kAXRoleAttribute, kAXIdentifierAttribute, kAXSubroleAttribute, kAXEnabledAttribute]
        guard let values = read(item.button, keys, onFailure: {
            if $0 == .invalidUIElement { failure = .stale }
        }) else { return failure }
        guard DirectPressResult.matches(item, system: system, fromHit: item.fromHit,
                                        role: values[0] as? String, identifier: values[1],
                                        subrole: values[2] as? String, enabled: values[3]) else { return .refused }
        func readActions() -> (AXError, [String]?)? {
            guard shouldProceed(), !owner.isTerminated else { return nil }
            var names: CFArray?
            let timeout = AXUIElementSetMessagingTimeout(item.button, 0.12)
            if timeout == .invalidUIElement { return (.invalidUIElement, nil) }
            guard timeout == .success else { return nil }
            let result = AXUIElementCopyActionNames(item.button, &names)
            guard shouldProceed(), !owner.isTerminated else { return nil }
            return (result, names as? [String])
        }
        func perform(_ action: String) -> DirectPressResult {
            guard shouldProceed(), !owner.isTerminated else { return .refused }
            let configured = AXUIElementSetMessagingTimeout(item.button, 0.45)
            guard configured == .success else { return configured == .invalidUIElement ? .stale : .refused }
            guard shouldProceed(), !owner.isTerminated else { return .refused }
            return .action(AXUIElementPerformAction(item.button, action as CFString))
        }
        return .hostedPress(secondary: secondary, system: system, readActions: readActions, perform: perform)
    }

    static func ownButtonFrames() -> [CGRect] {
        // Even an inactive display has the correct host slot for our one item.
        let own = bars().flatMap(\.buttons).filter { $0.pid == getpid() }
        return distinctFrames(own.sorted { !$0.placeholder && $1.placeholder }.map(\.frame))
    }

    static func clockFrames() -> [CGRect] {
        var frames: [CGRect] = []
        let unique = bars().flatMap(\.controls).filter { entry in
            guard !frames.contains(entry.frame) else { return false }
            frames.append(entry.frame)
            return true
        }
        let controls = systemControls(in: unique)
        return distinctFrames(controls.filter { $0.bundleID == extraPrefix + "clock" }.map(\.frame))
    }

    /// Cached rectangles are only a prefilter. Check the frontmost element
    /// at the original click, including a label directly inside the clock.
    static func clockHit(at point: CGPoint) -> Bool {
        let x = Float(point.x), y = Float(point.y)
        guard x.isFinite, y.isFinite, AXIsProcessTrusted(),
              let host = NSRunningApplication.runningApplications(withBundleIdentifier: agentID).first,
              !host.isTerminated else { return false }
        var hit: AXUIElement?
        // Setting a timeout on the system-wide element would change the
        // default for every AX operation in this process.
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), x, y, &hit) == .success,
              let hit else { return false }
        var element = hit
        for depth in 0...1 {
            var pid: pid_t = 0
            guard AXUIElementGetPid(element, &pid) == .success, pid == host.processIdentifier,
                  let fields = read(element, [kAXRoleAttribute, kAXIdentifierAttribute, kAXParentAttribute]),
                  let role = fields[0] as? String else { return false }
            if role == kAXMenuBarItemRole {
                return fields[1] as? String == extraPrefix + "clock" && !host.isTerminated
            }
            guard depth == 0, CFGetTypeID(fields[2]) == AXUIElementGetTypeID() else { return false }
            element = fields[2] as! AXUIElement
        }
        return false
    }

    private static func distinctFrames(_ entries: [CGRect]) -> [CGRect] {
        var frames: [CGRect] = []
        for frame in entries where !frame.isEmpty && !frames.contains(frame) { frames.append(frame) }
        return frames
    }

    // Match whole suffixes. Custom Control Center widgets have their own
    // identifiers and disappear separately from Control Center itself.
    private static let preserved: Set<String> = [
        "wifi", "bluetooth", "battery", "clock", "controlcenter", "display", "displays",
        "displaybrightness", "keyboardbrightness", "volume", "sound", "screenmirroring", "airplay"
    ]

    static func systemExtras() -> [MenuItemRef] {
        guard let bar = bars().max(by: { $0.liveCount < $1.liveCount }), bar.liveCount > 0 else { return [] }
        var seen = Set<String>()
        return systemControls(in: bar.controls).filter { item in
            let key = item.bundleID.dropFirst(extraPrefix.count).lowercased().filter { !"-_ ".contains($0) }
            return !preserved.contains(key) && seen.insert(item.bundleID).inserted
        }.sorted { $0.frame.minX < $1.frame.minX }
    }

    static func hitTestableSystemIDs(_ items: [MenuItemRef]) -> Set<String> {
        let wanted = Set(items.map(\.bundleID).filter { $0.hasPrefix(extraPrefix) })
        guard !wanted.isEmpty else { return [] }
        // Re-read the active window. A restriction can move an item or leave
        // a stale frame in another copy of the bar.
        return Set(systemExtras().filter { wanted.contains($0.bundleID) && hitTest($0) }.map(\.bundleID))
    }

    private static func hitTest(_ item: MenuItemRef) -> Bool {
        guard let hit = elementAt(item.frame, pid: item.pid) else { return false }
        return read(hit, [kAXIdentifierAttribute])?.first as? String == item.bundleID
    }

    private static func elementAt(_ frame: CGRect, pid owner: pid_t) -> AXUIElement? {
        let root = AXUIElementCreateApplication(owner)
        var hit: AXUIElement?
        var pid: pid_t = 0
        guard let point = OriginalAnchor.hitPoint(in: frame), AXUIElementSetMessagingTimeout(root, 0.15) == .success,
              AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &hit) == .success,
              let hit, AXUIElementGetPid(hit, &pid) == .success, pid == owner, !CFEqual(hit, root) else { return nil }
        return hit
    }

    private static func systemControls(in entries: [Hosted]) -> [MenuItemRef] {
        var controls: [MenuItemRef] = []
        let deadline = ProcessInfo.processInfo.systemUptime + 0.8
        for entry in entries where !entry.placeholder {
            if ProcessInfo.processInfo.systemUptime > deadline { break }
            var pid: pid_t = 0
            guard let control = elements(entry.element, kAXChildrenAttribute)?.first,
                  AXUIElementGetPid(control, &pid) == .success, pid == entry.pid,
                  let values = read(control, [kAXRoleAttribute, kAXIdentifierAttribute, kAXDescriptionAttribute]),
                  values[0] as? String == kAXMenuBarItemRole,
                  let id = values[1] as? String, id.hasPrefix(extraPrefix) else { continue }
            let label = (values[2] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = label.isEmpty ? String(id.dropFirst(extraPrefix.count)) : label
            controls.append(MenuItemRef(bundleID: id, pid: pid, name: name, detail: label.isEmpty ? id : label,
                                        slot: 0, frame: entry.frame, button: control, identifier: id, fromHit: false))
        }
        let handles = Dictionary(grouping: controls, by: \.pid).mapValues { Set($0.map(\.button)) }
        for index in controls.indices { controls[index].knownButtons = handles[controls[index].pid] ?? [] }
        return controls
    }

    // macOS 27 exposes one group per slot. Only a live window links that group
    // to the actual button. Other windows link to the owner's AXApplication.
    private static func bars(reuseSnapshot: Bool = true) -> [Bar] {
        if reuseSnapshot, let snapshot { return snapshot }
        guard AXIsProcessTrusted(),
              let host = NSRunningApplication.runningApplications(withBundleIdentifier: agentID).first,
              let windows = elements(AXUIElementCreateApplication(host.processIdentifier), kAXWindowsAttribute)
        else { return [] }
        var result: [Bar] = []
        let deadline = ProcessInfo.processInfo.systemUptime + 0.8
        for window in windows {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                result.append(Bar(complete: false))
                break
            }
            guard let groups = elements(window, kAXChildrenAttribute) else {
                result.append(Bar(complete: false))
                continue
            }
            var bar = Bar()
            var groupsSeen = Set<AXUIElement>()
            var buttonsSeen = Set<AXUIElement>()
            for group in groups where groupsSeen.insert(group).inserted {
                if ProcessInfo.processInfo.systemUptime > deadline {
                    bar.complete = false
                    result.append(bar)
                    return result
                }
                guard let fields = read(group, [kAXRoleAttribute, kAXChildrenAttribute, "AXFrame"]),
                      let role = fields[0] as? String else { bar.complete = false; continue }
                guard role == kAXGroupRole else { continue }
                var frame = CGRect.zero
                guard let children = fields[1] as? [AXUIElement],
                      CFGetTypeID(fields[2]) == AXValueGetTypeID(),
                      AXValueGetValue(fields[2] as! AXValue, .cgRect, &frame)
                else { bar.complete = false; continue }
                // A group is one slot. Distinct collapsed groups can have the
                // same frame and AXApplication child, so neither is a slot ID.
                var links: [pid_t: Hosted] = [:]
                for child in children {
                    var pid: pid_t = 0
                    guard AXUIElementGetPid(child, &pid) == .success, pid > 0 else { bar.complete = false; continue }
                    let placeholder = CFEqual(child, AXUIElementCreateApplication(pid))
                    if links[pid] == nil || !placeholder {
                        links[pid] = Hosted(element: child, pid: pid, frame: frame,
                                            placeholder: placeholder, group: group)
                    }
                }
                for item in links.values {
                    if item.pid == host.processIdentifier {
                        bar.controls.append(item)
                    } else if item.placeholder || buttonsSeen.insert(item.element).inserted {
                        bar.buttons.append(item)
                        if !item.placeholder { bar.liveCount += 1 }
                    }
                }
            }
            result.append(bar)
        }
        return result
    }

    private static func elements(_ element: AXUIElement, _ key: String) -> [AXUIElement]? {
        read(element, [key])?.first as? [AXUIElement]
    }

    static func read(_ element: AXUIElement, _ keys: [String], timeout: Float = 0.15,
                     onFailure: (AXError) -> Void = { _ in }) -> [AnyObject]? {
        // Timeouts apply to this exact reference, not to its descendants.
        var result: CFArray?
        let configured = AXUIElementSetMessagingTimeout(element, timeout)
        guard configured == .success else { onFailure(configured); return nil }
        let status = AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &result)
        guard status == .success else { onFailure(status); return nil }
        guard let values = result as? [AnyObject], values.count == keys.count else { return nil }
        return values
    }
}

extension MenuItems {
    private struct ExtrasReader {
        let deadline: TimeInterval

        func metadata(_ element: AXUIElement, _ keys: [String]) -> [AnyObject]? {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0.005 else { return nil }
            return MenuItems.read(element, keys, timeout: Float(min(0.08, remaining)))
        }

        func ownedElement(_ value: AnyObject, by pid: pid_t) -> AXUIElement? {
            guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            let element = value as! AXUIElement
            var owner: pid_t = 0
            guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return nil }
            return element
        }

        enum Extras {
            case unavailable
            case bar(AXUIElement, AnyObject)
        }

        func extras(for pid: pid_t) -> Extras? {
            guard let value = metadata(AXUIElementCreateApplication(pid), [kAXExtrasMenuBarAttribute])?.first
            else { return nil }
            if ClassicMenu.unavailableField(value) { return .unavailable }
            guard let bar = ownedElement(value, by: pid),
                  let children = metadata(bar, [kAXChildrenAttribute])?.first else { return nil }
            return .bar(bar, children)
        }
    }

    /// A locked row needs only one verified button. A slow or malformed
    /// sibling must not erase it. No label, identifier or action is needed.
    static func meterButton<Element: Hashable>(in raw: Any?, owned: (AnyObject) -> Element?,
                                               fields: (Element) -> [AnyObject]?) -> MeterReading<Element> {
        // A missing AXChildren value is common during a live meter rebuild.
        // Count an empty result only when the process returned an actual list.
        guard let children = raw as? [AnyObject], children.count <= 64 else { return .inconclusive }
        var complete = true
        var seen = Set<Element>()
        for child in children {
            guard let button = owned(child), seen.insert(button).inserted,
                  let values = fields(button), values.count == 3,
                  let role = values[0] as? String else { complete = false; continue }
            guard role == kAXMenuBarItemRole else { continue }
            guard let subrole = values[1] as? String,
                  ClassicMenu.optionalField(values[2], as: Bool.self) else { complete = false; continue }
            if subrole == "AXMenuExtra", values[2] as? Bool != true { return .found(button) }
        }
        return complete ? .absent : .inconclusive
    }

    /// Only for the organizer. Never pass these references to the drawer,
    /// switch planning, or the ordinary actionable item catalog.
    static func organizerMeters(for owners: [pid_t: String]) -> [pid_t: MeterReading<MenuItemRef>] {
        guard !owners.isEmpty, AXIsProcessTrusted() else { return [:] }
        let reader = ExtrasReader(deadline: ProcessInfo.processInfo.systemUptime + 0.3)
        var readings = [pid_t: MeterReading<MenuItemRef>]()
        // Give the status process the first turn before background helpers
        // can consume the shared time budget. Unread PIDs stay inconclusive.
        let ordered = owners.sorted { lhs, rhs in
            let status = "com.bjango.istatmenus.status"
            let a = lhs.value.lowercased() == status, b = rhs.value.lowercased() == status
            return a == b ? lhs.key < rhs.key : a
        }
        for (pid, id) in ordered where pid > 0 && BarPolicy.nativeMeter(id) {
            guard ProcessInfo.processInfo.systemUptime < reader.deadline else { break }
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
                  app.bundleIdentifier == id, case let .bar(_, raw)? = reader.extras(for: pid) else { continue }
            let reading = meterButton(in: raw, owned: { reader.ownedElement($0, by: pid) }) {
                reader.metadata($0, [kAXRoleAttribute, kAXSubroleAttribute, kAXHiddenAttribute])
            }
            switch reading {
            case .found(let button):
                let item = MenuItemRef(bundleID: id, pid: pid, name: app.localizedName ?? id, detail: "",
                                       slot: 0, frame: .zero, button: button, identifier: "",
                                       fromHit: true, originalOwner: app)
                readings[pid] = .found(item)
            case .absent: readings[pid] = .absent
            case .inconclusive: readings[pid] = .inconclusive
            }
        }
        return readings
    }

    /// An empty list confirms absence. A failed read leaves the owner's
    /// previous buttons unresolved, including any siblings already read.
    static func supplementaryButtons<Element: Hashable>(
        in children: [AnyObject]?, allowingPartial: Bool, confirming: () -> [AnyObject]?,
        owned: (AnyObject) -> Element?,
        fields: (Element) -> [AnyObject]?
    ) -> [(button: Element, identifier: String)]? {
        guard let children, children.count <= 64 else { return nil }
        var order: [Element] = []
        var seen = Set<Element>()
        var batch: [(button: Element, identifier: String)] = []
        for child in children {
            guard let button = owned(child), seen.insert(button).inserted,
                  let values = fields(button), values.count == 4, let role = values[0] as? String,
                  ClassicMenu.optionalField(values[3], as: Bool.self) else { return nil }
            order.append(button)
            // Discovery can omit an explicitly hidden sibling. A missing
            // field, a foreign handle or a duplicate is not proof of that.
            if allowingPartial && values[3] as? Bool == true { continue }
            guard role == kAXMenuBarItemRole, values[1] as? String == "AXMenuExtra",
                  values[3] as? Bool != true, ClassicMenu.optionalField(values[2], as: String.self)
            else { return nil }
            batch.append((button, (values[2] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""))
        }
        // Recheck even an empty list. A process can rebuild its menu
        // during the scan, before the host has published the new slots.
        guard let latest = confirming(), latest.count == order.count,
              zip(latest, order).allSatisfy({ owned($0) == $1 }) else { return nil }
        return batch
    }

    /// A filtered host can omit a newly launched helper entirely. Discovery
    /// may still return verified buttons when another owner cannot be read.
    static func supplementaryItems(for owners: [pid_t: String], skipping known: Set<pid_t>,
                                   budget: TimeInterval = 0.45, requireComplete: Bool = false) -> [MenuItemRef] {
        readSupplementary(owners, skipping: known, budget: budget, requireComplete: requireComplete,
                          discovering: true) ?? []
    }

    /// Rechecking existing rows needs a complete answer from each owner.
    /// Only an explicit empty child list can retire a known extras bar.
    /// A host-only pin may also report that it has no extras bar at all.
    static func supplementaryReading(for owners: [pid_t: String], skipping known: Set<pid_t>,
                                     budget: TimeInterval = 0.45, requireComplete: Bool = false,
                                     hostOnly: Bool = false) -> [MenuItemRef]? {
        readSupplementary(owners, skipping: known, budget: budget, requireComplete: requireComplete,
                          discovering: false, hostOnly: hostOnly)
    }

    private static func readSupplementary(_ owners: [pid_t: String], skipping known: Set<pid_t>,
                                          budget: TimeInterval, requireComplete: Bool,
                                          discovering: Bool, hostOnly: Bool = false) -> [MenuItemRef]? {
        let pending = owners.filter { !known.contains($0.key) }
        guard !pending.isEmpty, budget > 0, AXIsProcessTrusted() else { return nil }
        let deadline = ProcessInfo.processInfo.systemUptime + min(0.45, budget)
        let reader = ExtrasReader(deadline: deadline)
        let keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXIdentifierAttribute, kAXHiddenAttribute]
        func readOwner(_ pid: pid_t, _ id: String) -> [MenuItemRef]? {
            guard pid > 0, ProcessInfo.processInfo.systemUptime < deadline,
                  let app = candidate(pid), app.bundleIdentifier == id,
                  let result = reader.extras(for: pid) else { return nil }
            guard case let .bar(bar, raw) = result else { return hostOnly ? [] : nil }
            var handles = Set<AXUIElement>()
            let batch = supplementaryButtons(in: raw as? [AnyObject],
                allowingPartial: (discovering || hostOnly) && !requireComplete,
                confirming: { reader.metadata(bar, [kAXChildrenAttribute])?.first as? [AnyObject] },
                owned: { value -> AXUIElement? in
                    guard let handle = reader.ownedElement(value, by: pid) else { return nil }
                    handles.insert(handle)
                    return handle
                }, fields: { reader.metadata($0, keys) })
            guard let batch else { return nil }
            guard !app.isTerminated, ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            return batch.enumerated().map { slot, item in
                MenuItemRef(bundleID: id, pid: pid, name: app.localizedName ?? id, detail: "",
                            slot: slot, frame: .zero, button: item.button, identifier: item.identifier,
                            fromHit: true, originalOwner: app, knownButtons: handles)
            }
        }
        var result: [MenuItemRef] = []
        for (pid, id) in pending {
            guard let items = readOwner(pid, id) else {
                if discovering { continue }
                return nil
            }
            result += items
        }
        return result
    }
}

extension MenuItems {
    /// Ignore inactive copies, but count their slots when checking for a
    /// second icon. An action must never inherit the discovery snapshot.
    static func originalHost(for item: MenuItemRef, keepingHidden hidden: Set<String>) -> OriginalHost? {
        guard !hidden.contains(item.bundleID) else { return nil }
        let windows = bars(reuseSnapshot: false)
        guard membership(in: windows, of: item, hidden: hidden) == .eligible else { return nil }
        let live = windows.flatMap(\.buttons).filter { $0.pid == item.pid && !$0.placeholder }
        guard live.count == 1, let button = live.first, let group = button.group else { return nil }
        return OriginalHost(group: group, button: button.element, frame: button.frame)
    }

    static func temporaryConflict(for item: MenuItemRef, keepingHidden hidden: Set<String>) -> Bool {
        let windows = bars(reuseSnapshot: false)
        return membership(in: windows, of: item, hidden: hidden) == .unavailable
    }

    private static func membership(in windows: [Bar], of item: MenuItemRef, hidden: Set<String>) -> OriginalIsolation {
        let slots = hasLiveBar(in: windows) ? hostCounts(in: windows) : nil
        return .membership(slots: slots, pid: item.pid, id: item.bundleID, hidden: hidden,
                           currentOwner: currentOriginalOwner(item)) {
            NSRunningApplication(processIdentifier: $0)?.bundleIdentifier
        }
    }

    /// Read only the requested app's button and host membership. Never
    /// rebuild the catalog or treat an inactive duplicate as a real slot.
    static func temporaryFrames(for item: MenuItemRef, keepingHidden hidden: Set<String>,
                                requireFrontmost: Bool = false) -> [CGRect] {
        guard !hidden.contains(item.bundleID) else { return [] }
        let windows = bars(reuseSnapshot: false)
        guard membership(in: windows, of: item, hidden: hidden) == .eligible else { return [] }
        let buttons = windows.flatMap(\.buttons)
        var result: [CGRect] = []
        for entry in buttons where entry.pid == item.pid {
            let button: AXUIElement
            if entry.placeholder {
                guard let hit = extraAt(entry.frame, pid: item.pid) else { continue }
                button = hit
            } else {
                button = entry.element
            }
            // The host button and the app's AXMenuExtra can be distinct.
            // Both represent the sole slot of a single verified owner.
            guard let control = OriginalControl(button, pid: item.pid, extra: entry.placeholder), !control.hidden,
                  OriginalAnchor.compatible(item.identifier, control.identifier),
                  OriginalAnchor.confirmsSlot(entry.frame, button: control.frame)
            else { continue }
            if requireFrontmost {
                // A timed-out resolution can leave an apparently valid slot
                // underneath a different window. Require the current hit too.
                var hit: AXUIElement?
                guard let point = OriginalAnchor.hitPoint(in: entry.frame),
                      AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x),
                                                       Float(point.y), &hit) == .success,
                      let hit, OriginalControl.owned(hit, by: item.pid) else { continue }
                if !CFEqual(hit, button) {
                    guard let extra = extraAt(entry.frame, pid: item.pid), CFEqual(hit, extra),
                          let live = OriginalControl(extra, pid: item.pid, extra: true), !live.hidden,
                          OriginalAnchor.compatible(item.identifier, live.identifier),
                          OriginalAnchor.compatible(control.identifier, live.identifier) else { continue }
                }
            }
            result.append(entry.frame)
        }
        return currentOriginalOwner(item) ? distinctFrames(result) : []
    }
}
