import AppKit
import ApplicationServices

enum OriginalOpenResult: Equatable {
    case sent, manual, unavailable
    /// The host is still rebuilding the slot. Only resolution, before
    /// either event-producing callback, can ask for another reading.
    case notReady
}

enum OriginalReadiness: Equatable {
    case primaryClick, accessibility(String), manual, unavailable
}

/// A transient reading never authorizes a reveal or an action.
enum OriginalIsolation: Equatable {
    case eligible, notReady, unavailable

    static func membership(slots: [pid_t: Int]?, pid: pid_t, id: String, hidden: Set<String>,
                           currentOwner: Bool, bundle: (pid_t) -> String?) -> Self {
        guard currentOwner, !hidden.contains(id) else { return .unavailable }
        guard let slots else { return .notReady }
        let count = slots[pid, default: 0]
        guard count <= 1 else { return .unavailable }
        var unresolved = false
        for other in slots.keys where other != pid {
            guard let name = bundle(other) else { unresolved = true; continue }
            if name == id || hidden.contains(name) { return .unavailable }
        }
        // A process lookup can miss a second instance while the bar is
        // rebuilding. Keep the timer, but don't authorize an action yet.
        return count == 1 && !unresolved ? .eligible : .notReady
    }
}

/// A live host group is independent of the owner's AXExtrasMenuBar. The
/// hosted button and its owner's menu extra can have different AX handles.
struct OriginalHost {
    let group: AXUIElement
    let button: AXUIElement
    let frame: CGRect
}

enum OriginalAnchor {
    /// Filtering can retire the old AX handle while its process is still
    /// running. Only a named, previously unique host slot can be looked up
    /// again. The live owner, identifier, frames and hits still need to agree.
    static func acceptsCachedHandle(_ status: AXError, pid: pid_t, expected: pid_t,
                                    singleHosted: Bool, supplementary: Bool, identifier: String) -> Bool {
        if status == .success { return pid == expected }
        return status == .invalidUIElement && (pid == 0 || pid == expected) &&
            singleHosted && !supplementary && !identifier.isEmpty
    }

    /// Only an explicit absence is evidence that filtering removed the bar.
    /// A timeout, a malformed reply or a partial child list is inconclusive.
    static func allowsMissingOwner(_ status: AXError, id: String, singleHosted: Bool,
                                   supplementary: Bool, allowMissingOwner: Bool) -> Bool {
        (status == .noValue || status == .attributeUnsupported) &&
            allowsFilteredSlot(id: id, singleHosted: singleHosted, supplementary: supplementary,
                               allowMissingOwner: allowMissingOwner)
    }

    static func allowsFilteredSlot(id: String, singleHosted: Bool, supplementary: Bool,
                                   allowMissingOwner: Bool) -> Bool {
        singleHosted && !supplementary && MenuBarPins.canPin(id) &&
            (allowMissingOwner || BarPolicy.needsVisibleAnchor(id))
    }

    static func compatible(_ first: String, _ second: String) -> Bool {
        first.isEmpty || second.isEmpty || first == second
    }

    static func hitPoint(in frame: CGRect) -> CGPoint? {
        guard !frame.isInfinite, frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.size.width > 0, frame.size.height > 0, frame.maxX.isFinite, frame.maxY.isFinite else { return nil }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        guard Float(point.x).isFinite, Float(point.y).isFinite, frame.contains(point) else { return nil }
        return point
    }

    /// A verified host without separate button geometry is enough for a
    /// manual reveal. Contradictory geometry must settle before offering it.
    static func confirmsSlot(_ frame: CGRect, button: CGRect?) -> Bool {
        guard let point = hitPoint(in: frame) else { return false }
        guard let button else { return true }
        guard let center = hitPoint(in: button) else { return false }
        return button.contains(point) && frame.contains(center)
    }

    static func center(of frame: CGRect, inside button: CGRect, extra: CGRect,
                       usableFrames: [CGRect]) -> CGPoint? {
        guard usableFrames.contains(frame), confirmsSlot(frame, button: button),
              confirmsSlot(frame, button: extra) else { return nil }
        return hitPoint(in: frame)
    }

    /// Recreated, anonymous buttons are not interchangeable. The only mouse
    /// path is for the two app popovers whose first action needs a live anchor.
    static func action(id: String, secondary: Bool, original: String, current: String,
                       retained: Bool, singleHosted: Bool, isHostedButton: Bool,
                       actions: [String]?, retainedExtra: Bool = false) -> OriginalReadiness {
        guard MenuBarPins.canPin(id), compatible(original, current) else { return .unavailable }
        guard let actions else { return .manual }
        if !secondary, BarPolicy.needsVisibleAnchor(id) {
            // Launch discovery can retain the owner's AXMenuExtra while
            // the same slot later exposes a distinct hosted AXButton.
            guard isHostedButton, actions.contains(kAXPressAction),
                  original == current, retained || retainedExtra || singleHosted else { return .manual }
            return .primaryClick
        }
        let exact = original == current && (retained || (singleHosted && !original.isEmpty))
        guard exact, let action = ClassicMenu.action(secondary: secondary, names: actions) else { return .manual }
        return .accessibility(action)
    }
}

/// Resolution has no event-producing callbacks. A dry run discards the
/// verified handles, and opening always resolves afresh.
enum OriginalTarget<Handle> {
    case primaryClick(CGPoint, confirm: () -> Bool)
    case accessibility(Handle, String)
    case manual, unavailable, notReady

    var readiness: OriginalReadiness {
        switch self {
        case .primaryClick: return .primaryClick
        case .accessibility(_, let action): return .accessibility(action)
        case .manual: return .manual
        case .unavailable, .notReady: return .unavailable
        }
    }

    func send(shouldProceed: () -> Bool, prepareClick: (CGPoint) -> (() -> OriginalOpenResult)?,
              perform: (Handle, String) -> AXError) -> OriginalOpenResult {
        guard shouldProceed() else { return .unavailable }
        switch self {
        case .primaryClick(let point, let confirm):
            guard let click = prepareClick(point) else { return .manual }
            // Access checks and event creation can outlive the first hit.
            // Recheck the frontmost button and cancellation before mouse-down.
            guard shouldProceed(), confirm(), shouldProceed() else { return .unavailable }
            let result = click()
            // Even a failed delivery is terminal once the callback ran.
            return result == .notReady ? .unavailable : result
        case .accessibility(let element, let action):
            // Never retry after dispatch. A modal menu can outlive its AX reply.
            switch DirectPressResult.action(perform(element, action)) {
            case .handled: return .sent
            case .unsupported: return .manual
            case .stale, .refused: return .unavailable
            }
        case .manual: return .manual
        case .unavailable: return .unavailable
        case .notReady: return .notReady
        }
    }
}

protocol OriginalExtra {
    var identifier: String { get }
    var hidden: Bool { get }
}

struct OriginalControl: OriginalExtra {
    let element: AXUIElement
    let identifier: String
    let hidden: Bool
    let role: String
    let frame: CGRect?

    static func owned(_ element: AXUIElement, by pid: pid_t) -> Bool {
        var actual: pid_t = 0
        return AXUIElementGetPid(element, &actual) == .success && actual == pid
    }

    init?(_ button: AXUIElement, pid: pid_t, extra: Bool, onFailure: (AXError) -> Void = { _ in }) {
        let keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXIdentifierAttribute, kAXHiddenAttribute,
                    kAXEnabledAttribute, "AXFrame", kAXPositionAttribute, kAXSizeAttribute]
        guard Self.owned(button, by: pid),
              let values = MenuItems.read(button, keys, timeout: 0.09, onFailure: onFailure),
              let role = values[0] as? String,
              role == kAXMenuBarItemRole || (!extra && role == kAXButtonRole),
              !extra || values[1] as? String == "AXMenuExtra",
              ClassicMenu.optionalField(values[2], as: String.self),
              ClassicMenu.optionalField(values[3], as: Bool.self), extra || values[3] as? Bool != true,
              ClassicMenu.optionalField(values[4], as: Bool.self), values[4] as? Bool != false else { return nil }
        self.element = button
        self.role = role
        hidden = values[3] as? Bool == true
        identifier = (values[2] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        frame = ClassicMenu.bounds(frame: values[5], position: values[6], size: values[7])
    }

    func actions() -> [String]? {
        var names: CFArray?
        guard AXUIElementSetMessagingTimeout(element, 0.10) == .success,
              AXUIElementCopyActionNames(element, &names) == .success else { return nil }
        return names as? [String]
    }
}

enum OriginalOwner<Extra: OriginalExtra> {
    case missing(AXError), invalid, notReady, empty, single(Extra)

    var visibleExtra: Extra? {
        guard case .single(let extra) = self, !extra.hidden else { return nil }
        return extra
    }

    /// Only an explicit answer from the root's AXExtrasMenuBar query can
    /// establish its absence. A failed child read never means an empty bar.
    static func failure(_ error: AXError, atRoot: Bool = false) -> Self {
        if error == .cannotComplete { return .notReady }
        if atRoot && (error == .noValue || error == .attributeUnsupported) { return .missing(error) }
        return .invalid
    }

    /// Require two explicit child lists around the control read. A missing
    /// list, a changed handle or a partial (unreadable) control is ambiguous.
    static func inspect<Handle: Equatable>(_ children: [Handle], control: (Handle) -> Extra?,
                                           confirm: () -> [Handle]?) -> Self {
        guard children.count <= 1 else { return .invalid }
        let extra = children.first.flatMap(control)
        guard children.isEmpty || extra != nil, let latest = confirm(), latest == children else { return .invalid }
        return extra.map(Self.single) ?? .empty
    }

    func isolation(id: String, identifier: String, singleHosted: Bool,
                   supplementary: Bool, allowMissingOwner: Bool) -> OriginalIsolation {
        guard MenuBarPins.canPin(id) else { return .unavailable }
        switch self {
        case .missing(let status):
            return OriginalAnchor.allowsMissingOwner(status, id: id, singleHosted: singleHosted,
                                                     supplementary: supplementary,
                                                     allowMissingOwner: allowMissingOwner) ? .eligible : .unavailable
        case .invalid: return .unavailable
        case .notReady: return .notReady
        case .single(let extra):
            guard OriginalAnchor.compatible(identifier, extra.identifier) else { return .unavailable }
            if !extra.hidden { return .eligible }
        case .empty: break
        }
        // Filtering can leave either a hidden extra or an empty extras bar.
        // A prior live single slot allows reveal only. Activation needs a
        // new visible control and new geometry after the filter changes.
        return OriginalAnchor.allowsFilteredSlot(id: id, singleHosted: singleHosted,
                                                supplementary: supplementary,
                                                allowMissingOwner: allowMissingOwner) ? .eligible : .unavailable
    }
}

private extension OriginalOwner where Extra == OriginalControl {
    static func read(pid: pid_t) -> Self {
        let root = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(root, 0.09) == .success else { return .invalid }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(root, kAXExtrasMenuBarAttribute as CFString, &value)
        guard status == .success else { return failure(status, atRoot: true) }
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .invalid }
        let bar = value as! AXUIElement
        var readFailure = Self.invalid
        func failed(_ error: AXError) {
            readFailure = failure(error)
        }
        guard OriginalControl.owned(bar, by: pid), !CFEqual(root, bar),
              let fields = MenuItems.read(bar, [kAXRoleAttribute, kAXChildrenAttribute], timeout: 0.09,
                                          onFailure: failed),
              fields[0] as? String == kAXMenuBarRole,
              let children = fields[1] as? [AXUIElement] else { return readFailure }
        let result = inspect(children, control: {
            OriginalControl($0, pid: pid, extra: true, onFailure: failed)
        }, confirm: {
            MenuItems.read(bar, [kAXChildrenAttribute], timeout: 0.09, onFailure: failed)?.first as? [AXUIElement]
        })
        if case .invalid = result { return readFailure }
        return result
    }
}

extension MenuItems {
    static func currentOriginalOwner(_ item: MenuItemRef) -> Bool {
        guard item.classic == nil, item.pid > 0, item.pid != getpid(), MenuBarPins.canPin(item.bundleID),
              AXIsProcessTrusted(), let owner = item.originalOwner, !owner.isTerminated,
              owner.processIdentifier == item.pid, owner.bundleIdentifier == item.bundleID else { return false }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: item.bundleID)
            .filter { !$0.isTerminated }
        return running.count == 1 && owner.isEqual(running[0])
    }

    private static func currentOriginal(_ item: MenuItemRef) -> Bool {
        guard currentOriginalOwner(item) else { return false }
        var pid: pid_t = 0
        let status = AXUIElementGetPid(item.button, &pid)
        return OriginalAnchor.acceptsCachedHandle(status, pid: pid, expected: item.pid,
                                                 singleHosted: item.singleHosted, supplementary: item.isSupplementary,
                                                 identifier: item.identifier)
    }

    static func canIsolate(_ item: MenuItemRef, allowMissingOwner: Bool = false) -> Bool {
        isolation(item, allowMissingOwner: allowMissingOwner) == .eligible
    }

    static func isolation(_ item: MenuItemRef, allowMissingOwner: Bool = false) -> OriginalIsolation {
        guard currentOriginal(item) else { return .unavailable }
        let result = OriginalOwner.read(pid: item.pid)
        guard currentOriginal(item) else { return .unavailable }
        if case .single(let extra) = result, !item.mayRepresentOriginal(extra.element) { return .unavailable }
        return result.isolation(id: item.bundleID, identifier: item.identifier, singleHosted: item.singleHosted,
                                supplementary: item.isSupplementary, allowMissingOwner: allowMissingOwner)
    }

    static func originalReadiness(_ item: MenuItemRef, secondary: Bool, keepingHidden hidden: Set<String>,
                                  usableFrames: [CGRect], shouldProceed: () -> Bool) -> OriginalReadiness {
        originalTarget(item, secondary: secondary, hidden: hidden,
                       usableFrames: usableFrames, shouldProceed: shouldProceed).readiness
    }

    static func openOriginal(_ item: MenuItemRef, secondary: Bool, keepingHidden hidden: Set<String>,
                             usableFrames: [CGRect], shouldProceed: () -> Bool) -> OriginalOpenResult {
        let target = originalTarget(item, secondary: secondary, hidden: hidden,
                                    usableFrames: usableFrames, shouldProceed: shouldProceed)
        return target.send(shouldProceed: shouldProceed, prepareClick: { point in
            guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                                     mouseCursorPosition: point, mouseButton: .left),
                  let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp,
                                   mouseCursorPosition: point, mouseButton: .left) else { return nil }
            for event in [down, up] {
                event.flags = []
                event.setIntegerValueField(.mouseEventClickState, value: 1)
            }
            return {
                // Always finish a started pair. No cursor warp, move or follow-up AX action.
                down.post(tap: .cgSessionEventTap)
                up.post(tap: .cgSessionEventTap)
                return .sent
            }
        }, perform: { element, action in
            guard AXUIElementSetMessagingTimeout(element, 0.45) == .success,
                  currentOriginal(item), shouldProceed() else { return .failure }
            return AXUIElementPerformAction(element, action as CFString)
        })
    }

    private static func originalTarget(_ item: MenuItemRef, secondary: Bool, hidden: Set<String>,
                                       usableFrames: [CGRect], shouldProceed: () -> Bool) -> OriginalTarget<AXUIElement> {
        guard shouldProceed(), !usableFrames.isEmpty, currentOriginal(item),
              !hidden.contains(item.bundleID) else { return .unavailable }
        // A placeholder can already expose a valid owner hit while its
        // hosted button, owner bar or final geometry is still missing.
        guard let host = originalHost(for: item, keepingHidden: hidden), shouldProceed(),
              usableFrames.contains(host.frame), let extra = OriginalOwner.read(pid: item.pid).visibleExtra,
              let button = OriginalControl(host.button, pid: item.pid, extra: false) else { return .notReady }
        guard item.mayRepresentOriginal(host.button), item.mayRepresentOriginal(extra.element),
              OriginalAnchor.compatible(item.identifier, extra.identifier),
              OriginalAnchor.compatible(button.identifier, extra.identifier),
              OriginalAnchor.compatible(item.identifier, button.identifier),
              shouldProceed() else { return .unavailable }

        let retainedExtra = CFEqual(item.button, extra.element)
        let useExtra = retainedExtra && !CFEqual(item.button, button.element) &&
            (secondary || !BarPolicy.needsVisibleAnchor(item.bundleID))
        let target = useExtra ? extra : button
        guard let actions = target.actions() else { return .notReady }
        let decision = OriginalAnchor.action(id: item.bundleID, secondary: secondary, original: item.identifier,
                                             current: target.identifier, retained: CFEqual(item.button, target.element),
                                             singleHosted: item.singleHosted, isHostedButton: target.role == kAXButtonRole,
                                             actions: actions,
                                             retainedExtra: retainedExtra && item.identifier == extra.identifier)
        guard currentOriginal(item), shouldProceed() else { return .unavailable }
        guard let frame = button.frame, let ownerFrame = extra.frame,
              let point = OriginalAnchor.center(of: host.frame, inside: frame, extra: ownerFrame,
                                                usableFrames: usableFrames),
              verifiedHit(host, extra: extra.element, pid: item.pid, at: point) else { return .notReady }
        guard shouldProceed() else { return .unavailable }
        switch decision {
        case .primaryClick:
            guard CGPreflightPostEventAccess() else { return .manual }
            return .primaryClick(point, confirm: {
                currentOriginal(item) && matchesHit(in: AXUIElementCreateSystemWide(), host: host,
                                                    extra: extra.element, pid: item.pid, at: point)
            })
        case .accessibility(let name): return .accessibility(target.element, name)
        case .manual: return .manual
        case .unavailable: return .unavailable
        }
    }

    /// The owner-local hit alone can see through an overlapping window.
    /// Re-read the actual group and require a matching frontmost hit too.
    private static func verifiedHit(_ host: OriginalHost, extra: AXUIElement, pid: pid_t, at point: CGPoint) -> Bool {
        var bounds = CGRect.zero
        guard let fields = read(host.group, [kAXChildrenAttribute, "AXFrame"], timeout: 0.09),
              let children = fields[0] as? [AXUIElement], children.count == 1, CFEqual(children[0], host.button),
              CFGetTypeID(fields[1]) == AXValueGetTypeID(),
              AXValueGetValue(fields[1] as! AXValue, .cgRect, &bounds), bounds == host.frame else { return false }
        let root = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(root, 0.09) == .success else { return false }
        return matchesHit(in: root, host: host, extra: extra, pid: pid, at: point) &&
            matchesHit(in: AXUIElementCreateSystemWide(), host: host, extra: extra, pid: pid, at: point)
    }

    private static func matchesHit(in context: AXUIElement, host: OriginalHost, extra: AXUIElement,
                                   pid: pid_t, at point: CGPoint) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(context, Float(point.x), Float(point.y), &hit) == .success,
              let hit, OriginalControl.owned(hit, by: pid) else { return false }
        return CFEqual(hit, extra) || CFEqual(hit, host.button)
    }
}
