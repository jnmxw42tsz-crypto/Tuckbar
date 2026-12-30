import AppKit
import ApplicationServices

/// Accessibility coordinates use the top left of the primary screen. An
/// offscreen extra is still a useful button, even if it has lost its frame.
struct ClassicMenuSnapshot {
    var items: [MenuItemRef] = []
    var blocked: [CGRect] = []
    var unresolved: Set<pid_t> = []
    // Members still present on a stable owner bar whose fields timed out.
    var unreadable: Set<AXUIElement> = []
    var unreadableIDs: [AXUIElement: String] = [:]
    // An owner can answer conclusively even when none of its children
    // are usable. Do not confuse that with an owner we never reached.
    var confirmedOwners: Set<pid_t> = []
    var unanswered: Set<pid_t> = []
    var interrupted = false

    /// Failure to query a process which may have no extras is tracked in
    /// unanswered. A caller with independent evidence of its status window
    /// can reject that owner. An incomplete *known* extras bar fails closed.
    var completeExceptForUnplacedItems: Bool { !interrupted && unresolved.isEmpty }

    /// A full set of frames is useful for diagnostics. A crowded bar can
    /// still have a safe, independently verified group beside parked extras.
    var complete: Bool { completeExceptForUnplacedItems && !items.contains { $0.frame.isEmpty } }

    mutating func block(pid: pid_t, frame: CGRect?) {
        if let frame, !frame.isEmpty { blocked.append(frame) }
        else { unresolved.insert(pid) }
    }

    mutating func rootUnavailable(pid: pid_t, id: String, error: AXError) {
        // These are ordinary answers from apps which have no status items.
        if error == .noValue || error == .attributeUnsupported {
            confirmedOwners.insert(pid)
            return
        }
        unanswered.insert(pid)
        if BarPolicy.nativeMeter(id) { unresolved.insert(pid) }
    }
}

struct ClassicMenuOrigin {
    let application: NSRunningApplication
    let uniqueIdentifier: Bool
    let visibleInExtrasBar: Bool?

    init(application: NSRunningApplication, uniqueIdentifier: Bool, visibleInExtrasBar: Bool? = nil) {
        self.application = application
        self.uniqueIdentifier = uniqueIdentifier
        self.visibleInExtrasBar = visibleInExtrasBar
    }

    func isCurrent(pid: pid_t, id: String) -> Bool {
        application.processIdentifier == pid && !application.isTerminated &&
            application.bundleIdentifier == id && MenuBarPins.canPin(id) &&
            NSRunningApplication(processIdentifier: pid)?.isEqual(application) == true
    }
}

extension MenuItems {
    /// Run on MenuAccess's discovery queue. No ordinary application menu,
    /// window, point hit-test or shared menu-bar host participates.
    static func classicSnapshot(applications: [NSRunningApplication] = NSWorkspace.shared.runningApplications)
        -> ClassicMenuSnapshot {
        // Allow a full pass on busy desktops while leaving the 3.2-second
        // post-expansion watchdog time for layout and the main queue.
        let budget = min(2.35, max(1.5, Double(applications.count) * 0.08))
        return ClassicMenu.scan(applications, budget: budget, discovering: true, shouldProceed: { true })
    }
}

enum ClassicMenu {
    /// Some older AppKit extras have no subrole. Such a button is eligible
    /// only as a direct child of the same process's AXExtrasMenuBar.
    static func accepts(role: String?, subrole: String?) -> Bool {
        role != nil && compatible(role: role, subrole: subrole)
    }

    private static func compatible(role: String?, subrole: String?) -> Bool {
        (role == nil || role == kAXMenuBarItemRole || role == kAXButtonRole) &&
            (subrole == nil || subrole == "AXMenuExtra" || subrole == "AXUnknown")
    }

    // An unreadable role cannot prove eligibility. Other fields can still
    // rule out reusing a previously verified handle.
    static func mayKeep(id: String, role: String?, subrole: String?, hidden: Bool?, enabled: Bool?) -> Bool {
        MenuBarPins.canPin(id) && compatible(role: role, subrole: subrole) && hidden != true && enabled != false
    }

    static func usable(id: String, role: String?, subrole: String?, hidden: Bool?, enabled: Bool?) -> Bool {
        role != nil && mayKeep(id: id, role: role, subrole: subrole, hidden: hidden, enabled: enabled)
    }

    /// A multi-attribute AX read can succeed even if individual fields
    /// contain an error. Never turn a failed identifier read into a blank ID.
    static func optionalField<T>(_ value: AnyObject, as type: T.Type) -> Bool {
        value is T || unavailableField(value)
    }

    static func unavailableField(_ value: AnyObject) -> Bool {
        if value is NSNull { return true }
        let error = fieldError(value)
        return error == .noValue || error == .attributeUnsupported
    }

    static func children(_ value: AnyObject) -> [AnyObject]? {
        // AppKit can publish the extras bar before its first status item.
        if fieldError(value) == .noValue { return [] }
        guard let list = value as? [AnyObject], list.count <= 64 else { return nil }
        return list
    }

    /// AXVisibleChildren is optional. Only two matching, explicit arrays can
    /// establish that a button is absent. An AX error is never an empty list.
    static func visibleChildren<Element: Hashable>(_ first: AnyObject, _ last: AnyObject,
                                                   among children: Set<Element>,
                                                   owned: (AnyObject) -> Element?) -> Set<Element>? {
        func subset(_ value: AnyObject) -> Set<Element>? {
            guard CFGetTypeID(value) == CFArrayGetTypeID(), let list = value as? [AnyObject],
                  list.count <= children.count else { return nil }
            var result = Set<Element>()
            for object in list {
                guard let child = owned(object), children.contains(child),
                      result.insert(child).inserted else { return nil }
            }
            return result
        }
        guard let before = subset(first), let after = subset(last), before == after else { return nil }
        return before
    }

    private static func fieldError(_ value: AnyObject) -> AXError? {
        var error = AXError.failure
        guard CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .axError, &error) else { return nil }
        return error
    }

    static func bounds(frame: AnyObject, position: AnyObject, size: AnyObject) -> CGRect? {
        func value(_ object: AnyObject, _ type: AXValueType, _ destination: UnsafeMutableRawPointer) -> Bool {
            guard CFGetTypeID(object) == AXValueGetTypeID() else { return false }
            return AXValueGetValue(object as! AXValue, type, destination)
        }
        func valid(_ rect: CGRect) -> Bool {
            !rect.isInfinite && rect.origin.x.isFinite && rect.origin.y.isFinite &&
                rect.size.width > 0 && rect.size.height > 0 && rect.maxX.isFinite && rect.maxY.isFinite
        }
        var rect = CGRect.zero
        if value(frame, .cgRect, &rect), valid(rect) { return rect }
        guard value(position, .cgPoint, &rect.origin), value(size, .cgSize, &rect.size),
              valid(rect) else { return nil }
        return rect
    }

    /// An exact handle survives reordering, duplicate labels and relocation.
    /// A replacement requires uniqueness across both full owner readings.
    static func match<T: DirectPressTarget>(_ item: T, in fresh: [T], canReplace: Bool) -> T? {
        let exact = fresh.filter { $0.sameElement(as: item) }
        if let button = exact.first {
            guard exact.count == 1, button.pid == item.pid, button.bundleID == item.bundleID,
                  button.identifier == item.identifier else { return nil }
            return button
        }
        return canReplace ? item.replacement(in: fresh) : nil
    }

    static func target(_ item: MenuItemRef, origin: ClassicMenuOrigin, uniqueID: Bool,
                       shouldProceed: () -> Bool) -> MenuItemRef? {
        guard shouldProceed(), origin.isCurrent(pid: item.pid, id: item.bundleID) else { return nil }
        let owner = scan([origin.application], budget: 0.55, discovering: false, shouldProceed: shouldProceed)
        guard shouldProceed(), !owner.interrupted else { return nil }
        // Missing geometry is expected after the spacer moves items offscreen.
        // A full reading of button identities remains usable in that case.
        let fresh = owner.items.first { $0.identifier == item.identifier }
        let replace = uniqueID && origin.uniqueIdentifier && fresh?.classic?.uniqueIdentifier == true
        return match(item, in: owner.items, canReplace: replace)
    }

    static func action(secondary: Bool, names: [String]?) -> String? {
        let preferred = secondary ? kAXShowMenuAction : kAXPressAction
        guard let names else { return preferred }
        if names.contains(preferred) { return preferred }
        return !secondary && names.contains(kAXShowMenuAction) ? kAXShowMenuAction : nil
    }

    enum ActionRead: Equatable {
        case request(String), unsupported, unreadable
    }

    // A timeout cannot prove that a button no longer offers any actions.
    // Only the absence of action-list support permits a one-shot request
    // without a list. Explicitly empty or failed reads must never dispatch.
    static func actionRead(secondary: Bool, status: AXError, names: [String]?) -> ActionRead {
        switch status {
        case .success:
            guard let names else { return .unreadable }
            guard let choice = action(secondary: secondary, names: names) else { return .unsupported }
            return .request(choice)
        case .notImplemented, .attributeUnsupported:
            return .request(secondary ? kAXShowMenuAction : kAXPressAction)
        case .invalidUIElement, .actionUnsupported: return .unsupported
        default: return .unreadable
        }
    }

    private static func actions(_ button: AXUIElement, secondary: Bool, timeout: Float) -> ActionRead {
        let configured = AXUIElementSetMessagingTimeout(button, timeout)
        guard configured == .success else { return configured == .invalidUIElement ? .unsupported : .unreadable }
        var names: CFArray?
        let status = AXUIElementCopyActionNames(button, &names)
        return actionRead(secondary: secondary, status: status, names: names as? [String])
    }

    static func perform(_ button: AXUIElement, secondary: Bool, origin: ClassicMenuOrigin,
                        id: String, shouldProceed: () -> Bool) -> DirectPressResult {
        var pid: pid_t = 0
        guard shouldProceed(), AXUIElementGetPid(button, &pid) == .success,
              origin.isCurrent(pid: pid, id: id),
              case let .request(action) = actions(button, secondary: secondary, timeout: 0.12),
              AXUIElementSetMessagingTimeout(button, 0.45) == .success,
              AXIsProcessTrusted(), !origin.application.isTerminated, shouldProceed() else { return .refused }
        // Never replay a press, including when an open modal menu times out.
        let dispatched = AXUIElementPerformAction(button, action as CFString)
        return DirectPressResult.action(dispatched) == .handled ? .handled : .refused
    }

    // ClassicLayout rotates a new owner and then a known one to the
    // front. Give each a turn long enough for two controls, including
    // their action lists and final membership check (seven 80 ms reads).
    static func discoveryDeadline(start: TimeInterval, limit: TimeInterval, index: Int) -> TimeInterval {
        min(limit, start + (index < 2 ? 0.60 : 0.30))
    }

    fileprivate static func scan(_ applications: [NSRunningApplication], budget: TimeInterval, discovering: Bool,
                                 shouldProceed: () -> Bool) -> ClassicMenuSnapshot {
        var result = ClassicMenuSnapshot()
        guard AXIsProcessTrusted() else { result.interrupted = true; return result }
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        var seen = Set<pid_t>()
        var inspected = 0
        for app in applications {
            let pid = app.processIdentifier
            let id = app.bundleIdentifier ?? ""
            guard pid > 0, pid != getpid(), !app.isTerminated, seen.insert(pid).inserted,
                  id != Bundle.main.bundleIdentifier, id != "com.apple.MenuBarAgent",
                  app.activationPolicy != .prohibited || app.bundleURL?.pathExtension == "app" ||
                    BarPolicy.nativeMeter(id) else { continue }
            let now = ProcessInfo.processInfo.systemUptime
            guard shouldProceed(), now < deadline else { result.interrupted = true; break }
            let reader = Reader(deadline: discovering
                ? discoveryDeadline(start: now, limit: deadline, index: inspected) : deadline)
            inspected += 1
            reader.inspect(app, id: id, discovering: discovering, into: &result, shouldProceed: shouldProceed)
        }
        result.items.sort {
            if $0.frame.minX != $1.frame.minX { return $0.frame.minX < $1.frame.minX }
            return $0.pid != $1.pid ? $0.pid < $1.pid : $0.slot < $1.slot
        }
        return result
    }

    private struct Reader {
        let deadline: TimeInterval

        private var timeout: Float? {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            return remaining > 0.005 ? Float(min(0.08, remaining)) : nil
        }

        private func fields(_ element: AXUIElement, _ keys: [String]) -> [AnyObject]? {
            guard let timeout else { return nil }
            return MenuItems.read(element, keys, timeout: timeout)
        }

        private func owned(_ object: AnyObject, by pid: pid_t) -> AXUIElement? {
            guard CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
            let element = object as! AXUIElement
            var owner: pid_t = 0
            guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return nil }
            return element
        }

        func inspect(_ app: NSRunningApplication, id: String, discovering: Bool, into snapshot: inout ClassicMenuSnapshot,
                     shouldProceed: () -> Bool) {
            let pid = app.processIdentifier
            let root = AXUIElementCreateApplication(pid)
            var raw: CFTypeRef?
            guard let timeout else { snapshot.interrupted = true; return }
            let configured = AXUIElementSetMessagingTimeout(root, timeout)
            guard configured == .success else {
                snapshot.rootUnavailable(pid: pid, id: id, error: configured)
                return
            }
            let status = AXUIElementCopyAttributeValue(root, kAXExtrasMenuBarAttribute as CFString, &raw)
            guard status == .success, let raw else {
                snapshot.rootUnavailable(pid: pid, id: id, error: status)
                return
            }
            let childKeys = [kAXChildrenAttribute] + (discovering ? [kAXVisibleChildrenAttribute] : [])
            guard let bar = owned(raw, by: pid), !CFEqual(root, bar), shouldProceed(),
                  let info = fields(bar, [kAXRoleAttribute] + childKeys),
                  info[0] as? String == kAXMenuBarRole, let children = ClassicMenu.children(info[1])
            else { snapshot.unresolved.insert(pid); return }
            if children.isEmpty {
                // A launched app may be rebuilding its bar. Confirm its
                // empty reading before retiring every known button.
                guard !app.isTerminated, shouldProceed(), let final = fields(bar, [kAXChildrenAttribute]),
                      ClassicMenu.children(final[0])?.isEmpty == true else {
                    snapshot.unresolved.insert(pid)
                    return
                }
                snapshot.confirmedOwners.insert(pid)
                return
            }

            let includeLabels = discovering && MenuBarPins.canPin(id) && !MenuBarPins.liveApps.contains(id)
            var keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXIdentifierAttribute, kAXHiddenAttribute,
                        kAXEnabledAttribute, "AXFrame", kAXPositionAttribute, kAXSizeAttribute]
            if includeLabels { keys += [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute] }
            var seen = Set<AXUIElement>()
            var unreadable = Set<AXUIElement>()
            var unreadableIDs: [AXUIElement: String] = [:]
            var batch: [(button: AXUIElement, frame: CGRect, identifier: String, detail: String)] = []
            for child in children {
                guard shouldProceed(), let button = owned(child, by: pid), !CFEqual(button, root),
                      !CFEqual(button, bar), seen.insert(button).inserted else { snapshot.unresolved.insert(pid); continue }
                guard let values = fields(button, keys) else {
                    snapshot.unresolved.insert(pid)
                    unreadable.insert(button)
                    continue
                }
                let frame = ClassicMenu.bounds(frame: values[5], position: values[6], size: values[7])
                let role = values[0] as? String, subrole = values[1] as? String
                let hidden = values[3] as? Bool, enabled = values[4] as? Bool
                let readID = ClassicMenu.optionalField(values[2], as: String.self)
                let identifier = (values[2] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard role != nil, ClassicMenu.optionalField(values[1], as: String.self), readID,
                      ClassicMenu.optionalField(values[3], as: Bool.self),
                      ClassicMenu.optionalField(values[4], as: Bool.self) else {
                    snapshot.unresolved.insert(pid)
                    if ClassicMenu.mayKeep(id: id, role: role, subrole: subrole, hidden: hidden, enabled: enabled) {
                        unreadable.insert(button)
                        if readID { unreadableIDs[button] = identifier }
                    }
                    continue
                }
                guard ClassicMenu.usable(id: id, role: role, subrole: subrole, hidden: hidden, enabled: enabled) else {
                    snapshot.block(pid: pid, frame: frame)
                    continue
                }
                if discovering {
                    switch primaryAction(button) {
                    case .request: break
                    case .unsupported:
                        snapshot.block(pid: pid, frame: frame)
                        continue
                    case .unreadable:
                        snapshot.unresolved.insert(pid)
                        unreadable.insert(button)
                        unreadableIDs[button] = identifier
                        continue
                    }
                }
                let labels = values.dropFirst(8).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                let detail = String((labels.first { !$0.isEmpty && $0 != app.localizedName } ?? "").prefix(100))
                batch.append((button, frame ?? .zero, identifier, detail))
            }
            // Recheck membership on the same bar. A sibling could have
            // disappeared or moved to another bar during this read.
            guard !app.isTerminated, shouldProceed(),
                  let final = fields(bar, childKeys), let latest = final[0] as? [AnyObject],
                  latest.count == children.count, zip(children, latest).allSatisfy({ CFEqual($0, $1) })
            else { snapshot.unresolved.insert(pid); return }
            // Matching raw arrays do not establish a complete membership
            // list when ownership failed or the bar repeated a handle.
            if seen.count == children.count {
                snapshot.confirmedOwners.insert(pid)
                snapshot.unreadable.formUnion(unreadable)
                snapshot.unreadableIDs.merge(unreadableIDs) { _, id in id }
            }
            var visible: Set<AXUIElement>?
            if discovering, seen.count == children.count, !snapshot.unresolved.contains(pid) {
                visible = ClassicMenu.visibleChildren(info[2], final[1], among: seen) { owned($0, by: pid) }
            }
            for (slot, entry) in batch.enumerated() {
                let unique = batch.count == children.count && !entry.identifier.isEmpty &&
                    batch.filter { $0.identifier == entry.identifier }.count == 1
                let origin = ClassicMenuOrigin(application: app, uniqueIdentifier: unique,
                                               visibleInExtrasBar: visible?.contains(entry.button))
                snapshot.items.append(.classicButton(entry.button, origin: origin, id: id, slot: slot,
                                                     frame: entry.frame, identifier: entry.identifier,
                                                     detail: entry.detail, knownButtons: seen))
            }
        }

        private func primaryAction(_ button: AXUIElement) -> ActionRead {
            guard let timeout else { return .unreadable }
            return ClassicMenu.actions(button, secondary: false, timeout: timeout)
        }
    }
}
