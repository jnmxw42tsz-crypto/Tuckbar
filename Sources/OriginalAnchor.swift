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

/// A live host group is independent of the owner's AXExtrasMenuBar. The
/// hosted button and its owner's menu extra can have different AX handles.
struct OriginalHost {
    let group: AXUIElement
    let button: AXUIElement
    let frame: CGRect
}

enum OriginalAnchor {
    /// Only an explicit absence is evidence that filtering removed the bar.
    /// A timeout, a malformed reply or a partial child list is inconclusive.
    static func allowsMissingOwner(_ status: AXError, id: String, singleHosted: Bool,
                                   supplementary: Bool, allowMissingOwner: Bool) -> Bool {
        (status == .noValue || status == .attributeUnsupported) &&
            singleHosted && !supplementary && MenuBarPins.canPin(id) &&
            (allowMissingOwner || BarPolicy.needsVisibleAnchor(id))
    }

    static func compatible(_ first: String, _ second: String) -> Bool {
        first.isEmpty || second.isEmpty || first == second
    }

    static func center(of frame: CGRect, inside button: CGRect, extra: CGRect,
                       usableFrames: [CGRect]) -> CGPoint? {
        guard usableFrames.contains(frame) else { return nil }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        guard Float(point.x).isFinite, Float(point.y).isFinite else { return nil }
        for rect in [frame, button, extra] {
            guard !rect.isInfinite, rect.origin.x.isFinite, rect.origin.y.isFinite,
                  rect.size.width > 0, rect.size.height > 0, rect.maxX.isFinite, rect.maxY.isFinite,
                  rect.contains(point), frame.contains(CGPoint(x: rect.midX, y: rect.midY)) else { return nil }
        }
        return point
    }

    /// Recreated, anonymous buttons are not interchangeable. The only mouse
    /// path is for the two app popovers whose first action needs a live anchor.
    static func action(id: String, secondary: Bool, original: String, current: String,
                       retained: Bool, singleHosted: Bool, isHostedButton: Bool,
                       actions: [String]?) -> OriginalReadiness {
        guard MenuBarPins.canPin(id), compatible(original, current) else { return .unavailable }
        guard let actions else { return .manual }
        let exact = original == current && (retained || (singleHosted && !original.isEmpty))
        if !secondary, BarPolicy.needsVisibleAnchor(id) {
            guard isHostedButton, actions.contains(kAXPressAction),
                  exact || (singleHosted && original.isEmpty && current.isEmpty) else { return .manual }
            return .primaryClick
        }
        guard exact, let action = ClassicMenu.action(secondary: secondary, names: actions) else { return .manual }
        return .accessibility(action)
    }
}

/// Resolution has no event-producing callbacks. A dry run discards the
/// verified handles, and opening always resolves afresh.
enum OriginalTarget<Handle> {
    case primaryClick(CGPoint)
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

    func send(shouldProceed: () -> Bool, click: (CGPoint) -> OriginalOpenResult,
              perform: (Handle, String) -> AXError) -> OriginalOpenResult {
        guard shouldProceed() else { return .unavailable }
        switch self {
        case .primaryClick(let point):
            let result = click(point)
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

private struct OriginalControl {
    let element: AXUIElement
    let identifier: String
    let role: String
    let frame: CGRect?

    static func owned(_ element: AXUIElement, by pid: pid_t) -> Bool {
        var actual: pid_t = 0
        return AXUIElementGetPid(element, &actual) == .success && actual == pid
    }

    init?(_ button: AXUIElement, pid: pid_t, extra: Bool) {
        let keys = [kAXRoleAttribute, kAXSubroleAttribute, kAXIdentifierAttribute, kAXHiddenAttribute,
                    kAXEnabledAttribute, "AXFrame", kAXPositionAttribute, kAXSizeAttribute]
        guard Self.owned(button, by: pid),
              let values = MenuItems.read(button, keys, timeout: 0.09),
              let role = values[0] as? String,
              role == kAXMenuBarItemRole || (!extra && role == kAXButtonRole),
              !extra || values[1] as? String == "AXMenuExtra",
              ClassicMenu.optionalField(values[2], as: String.self),
              ClassicMenu.optionalField(values[3], as: Bool.self), values[3] as? Bool != true,
              ClassicMenu.optionalField(values[4], as: Bool.self), values[4] as? Bool != false else { return nil }
        self.element = button
        self.role = role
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

private enum OriginalOwner {
    case missing(AXError), invalid, single(OriginalControl)

    static func read(pid: pid_t) -> Self {
        let root = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(root, 0.09) == .success else { return .invalid }
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(root, kAXExtrasMenuBarAttribute as CFString, &value)
        if status == .noValue || status == .attributeUnsupported { return .missing(status) }
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .invalid }
        let bar = value as! AXUIElement
        guard OriginalControl.owned(bar, by: pid), !CFEqual(root, bar),
              let fields = MenuItems.read(bar, [kAXRoleAttribute, kAXChildrenAttribute], timeout: 0.09),
              fields[0] as? String == kAXMenuBarRole,
              let children = fields[1] as? [AXUIElement], children.count == 1,
              let child = children.first, let control = OriginalControl(child, pid: pid, extra: true),
              let latest = MenuItems.read(bar, [kAXChildrenAttribute], timeout: 0.09)?.first as? [AXUIElement],
              latest.count == 1, CFEqual(child, latest[0]) else { return .invalid }
        return .single(control)
    }
}

extension MenuItems {
    private static func currentOriginal(_ item: MenuItemRef) -> Bool {
        guard item.classic == nil, item.pid > 0, item.pid != getpid(), MenuBarPins.canPin(item.bundleID),
              AXIsProcessTrusted(), let owner = item.originalOwner, !owner.isTerminated,
              owner.processIdentifier == item.pid, owner.bundleIdentifier == item.bundleID,
              OriginalControl.owned(item.button, by: item.pid) else { return false }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: item.bundleID)
            .filter { !$0.isTerminated }
        return running.count == 1 && owner.isEqual(running[0])
    }

    static func canIsolate(_ item: MenuItemRef, allowMissingOwner: Bool = false) -> Bool {
        guard currentOriginal(item) else { return false }
        let result = OriginalOwner.read(pid: item.pid)
        guard currentOriginal(item) else { return false }
        switch result {
        case .missing(let status):
            return OriginalAnchor.allowsMissingOwner(status, id: item.bundleID, singleHosted: item.singleHosted,
                                                    supplementary: item.isSupplementary,
                                                    allowMissingOwner: allowMissingOwner)
        case .invalid: return false
        case .single(let extra): return OriginalAnchor.compatible(item.identifier, extra.identifier)
        }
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
        return target.send(shouldProceed: shouldProceed, click: { point in
            guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                                     mouseCursorPosition: point, mouseButton: .left),
                  let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp,
                                   mouseCursorPosition: point, mouseButton: .left) else { return .manual }
            for event in [down, up] {
                event.flags = []
                event.setIntegerValueField(.mouseEventClickState, value: 1)
            }
            guard currentOriginal(item), shouldProceed() else { return .unavailable }
            // Always finish a started pair. No cursor warp, move or follow-up AX action.
            down.post(tap: .cgSessionEventTap)
            up.post(tap: .cgSessionEventTap)
            return .sent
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
              usableFrames.contains(host.frame), case .single(let extra) = OriginalOwner.read(pid: item.pid),
              let button = OriginalControl(host.button, pid: item.pid, extra: false) else { return .notReady }
        guard OriginalAnchor.compatible(item.identifier, extra.identifier),
              OriginalAnchor.compatible(button.identifier, extra.identifier),
              OriginalAnchor.compatible(item.identifier, button.identifier),
              shouldProceed() else { return .unavailable }

        let useExtra = CFEqual(item.button, extra.element) && !CFEqual(item.button, button.element) &&
            (secondary || !BarPolicy.needsVisibleAnchor(item.bundleID))
        let target = useExtra ? extra : button
        guard let actions = target.actions() else { return .notReady }
        let decision = OriginalAnchor.action(id: item.bundleID, secondary: secondary, original: item.identifier,
                                             current: target.identifier, retained: CFEqual(item.button, target.element),
                                             singleHosted: item.singleHosted, isHostedButton: target.role == kAXButtonRole,
                                             actions: actions)
        guard currentOriginal(item), shouldProceed() else { return .unavailable }
        guard let frame = button.frame, let ownerFrame = extra.frame,
              let point = OriginalAnchor.center(of: host.frame, inside: frame, extra: ownerFrame,
                                                usableFrames: usableFrames),
              verifiedHit(host, extra: extra.element, pid: item.pid, at: point) else { return .notReady }
        guard shouldProceed() else { return .unavailable }
        switch decision {
        case .primaryClick: return CGPreflightPostEventAccess() ? .primaryClick(point) : .manual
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
        for context in [root, AXUIElementCreateSystemWide()] {
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(context, Float(point.x), Float(point.y), &hit) == .success,
                  let hit, OriginalControl.owned(hit, by: pid),
                  CFEqual(hit, extra) || CFEqual(hit, host.button) else { return false }
        }
        return true
    }
}
