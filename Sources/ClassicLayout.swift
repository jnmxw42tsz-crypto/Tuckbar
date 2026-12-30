import Foundation
import CoreGraphics

/// Capability tests for the hosted bar must never load that framework on
/// older systems. A future missing host is also not a classic menu bar.
enum BarMode: String {
    case classic, hosted, mirror, unavailable

    static func select(majorVersion: Int, hostSupported: @autoclosure () -> Bool) -> Self {
        guard majorVersion >= 12 else { return .unavailable }
        guard majorVersion >= 27 else { return .classic }
        // The private MenuBarClientCore interface is only verified through
        // macOS 27. On a newer system, avoid loading an untested private
        // framework during process startup. Mirror mode keeps the second row
        // available and leaves the original menu bar untouched until the
        // host contract is explicitly verified for that system version.
        guard majorVersion == 27 else { return .mirror }
        return hostSupported() ? .hosted : .mirror
    }
}

/// Give temporary layout failures a chance to settle without repeatedly
/// inserting and removing a divider on a permanently unsupported desktop.
struct ClassicRetry {
    private var failures = 0
    private var earliest: TimeInterval = 0
    private var healthySince: TimeInterval?
    var exhausted: Bool { failures >= 3 }

    mutating func failed(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        healthySince = nil
        failures += 1
        earliest = now + (failures == 1 ? 4 : 18)
    }

    func permitsAttempt(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        !exhausted && now >= earliest
    }

    mutating func confirm(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if let healthySince {
            if now - healthySince >= 15 { failures = 0 }
        } else { healthySince = now }
    }
}

/// All inputs use the same top-left display coordinates. Status-level window
/// rectangles provide independent evidence of occupied slots. On Tahoe their
/// PID can be Control Center's, so only an owner's own AX button can identify
/// an actionable item. No window names, contents or images are needed.
struct ClassicLayout {
    let screen: CGRect
    let tray: CGRect
    let items: [CGRect]
    let protected: [CGRect]
    private let windows: [CGRect]
    private let otherScreens: [CGRect]
    let otherSlots: [CGRect]

    init(screen: CGRect, tray: CGRect, items: [CGRect], protected: [CGRect], windows: [CGRect],
         otherScreens: [CGRect] = []) {
        self.screen = screen
        self.tray = tray
        self.items = items
        self.protected = protected
        self.otherScreens = otherScreens
        self.otherSlots = windows.filter { Self.inAnyStrip($0, on: otherScreens) }
        // A status item can have identical backing and content rectangles.
        // Preserve every distinct rectangle, including near-coincident ones.
        var distinct = [CGRect]()
        for window in windows where Self.inStrip(window, on: screen) &&
            window.maxX > screen.minX && window.minX < screen.maxX && !distinct.contains(window) {
            distinct.append(window)
        }
        self.windows = distinct.sorted { $0.minX < $1.minX }
    }

    /// Keep known owners near the start, but rotate both sections so a
    /// bounded scan also reaches new apps when other processes are busy.
    static func rotated<T>(_ values: [T], cursor: inout Int, priority: (T) -> Bool) -> [T] {
        guard !values.isEmpty else { cursor = 0; return [] }
        let offset = cursor % values.count
        cursor = (offset + 1) % values.count
        let rotated = Array(values[offset...] + values[..<offset])
        var known = [T](), next = [T]()
        for item in rotated {
            if priority(item) { known.append(item) } else { next.append(item) }
        }
        // Reserve the first slot for a different unknown owner each pass.
        return Array(next.prefix(1)) + known + Array(next.dropFirst())
    }

    static func length(for widths: [CGFloat]) -> CGFloat? {
        guard let widest = widths.filter({ $0.isFinite && $0 > 0 }).max(), widest < 10_000 else { return nil }
        return min(10_000, max(500, widest * 2))
    }

    static func offset(screen: CGRect, divider: CGRect) -> Int? {
        let distance = screen.maxX - divider.maxX
        guard inStrip(divider, on: screen), divider.width <= 75, divider.minX >= screen.minX,
              distance.isFinite, distance >= 0, distance < min(screen.width, 10_000) else { return nil }
        return max(1, Int(distance.rounded()))
    }

    /// An unplaced tray may briefly have invalid coordinates while a display
    /// is being reconfigured. Let AppKit choose the initial position then.
    static func position(before tray: CGRect, on screen: CGRect) -> Int? {
        let distance = screen.maxX - tray.minX
        guard inStrip(tray, on: screen), tray.maxX <= screen.maxX, tray.minX >= screen.minX,
              distance.isFinite, distance >= 0, distance < 10_000 else { return nil }
        return Int(ceil(distance)) + 1
    }

    private static func inStrip(_ frame: CGRect, on screen: CGRect) -> Bool {
        !screen.isInfinite && screen.size.width > 0 && screen.size.height > 0 &&
        screen.minX.isFinite && screen.maxX.isFinite && screen.minY.isFinite && screen.maxY.isFinite &&
        frame.width.isFinite && frame.size.width > 0 && frame.size.height >= 4 && frame.height <= 64 &&
        frame.minX.isFinite && frame.maxX.isFinite && frame.minY >= screen.minY - 3 &&
        frame.midY <= screen.minY + 45 && frame.midY.isFinite
    }

    private func inStrip(_ frame: CGRect) -> Bool { Self.inStrip(frame, on: screen) }

    private static func inAnyStrip(_ frame: CGRect, on screens: [CGRect]) -> Bool {
        screens.contains {
            inStrip(frame, on: $0) && frame.maxX > $0.minX && frame.minX < $0.maxX
        }
    }

    /// AX reports global coordinates. A button on a different display is
    /// neither primary-bar overflow nor proof that a folded target vanished.
    func onAnotherScreen(_ frame: CGRect) -> Bool {
        Self.inAnyStrip(frame, on: otherScreens)
    }

    private func onDisplay(_ frame: CGRect) -> Bool {
        inStrip(frame) && frame.minX >= screen.minX - 1 && frame.maxX <= screen.maxX + 1 &&
            frame.minY < tray.maxY && frame.maxY > tray.minY
    }

    /// Buttons which are reachable through AX but have no position in this
    /// strip can stay in the drawer. An unmatched on-screen button is uncertain.
    var parkedIndices: [Int] {
        let row = slot(for: tray, in: slots)
        return items.indices.filter {
            let frame = items[$0]
            if onAnotherScreen(frame) { return false }
            if frame.isEmpty || frame.maxX <= screen.minX || frame.minX >= screen.maxX ||
                frame.maxY <= screen.minY || frame.midY > screen.minY + 45 { return true }
            guard let row else { return false }
            return frame.maxY <= row.minY || frame.minY >= row.maxY
        }
    }

    private func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let overlap = a.intersection(b)
        return overlap.width > 1 && overlap.height >= min(a.height, b.height) / 2
    }

    private func matches(_ window: CGRect, _ frame: CGRect) -> Bool {
        guard onDisplay(frame), overlaps(window, frame), abs(window.width - frame.width) <= 20 else {
            return false
        }
        if abs(window.midX - frame.midX) <= 5 { return true }
        // Only a wider host with a shared edge explains asymmetric padding.
        return window.width > frame.width &&
            (abs(window.minX - frame.minX) <= 1 || abs(window.maxX - frame.maxX) <= 1)
    }

    private func slot(for frame: CGRect, in observed: [CGRect]) -> CGRect? {
        guard onDisplay(frame) else { return nil }
        let intersecting = observed.filter { overlaps($0, frame) }
        guard intersecting.count == 1, let window = intersecting.first, matches(window, frame) else { return nil }
        return window
    }

    /// A display-wide backdrop needs a separate tray and another independent
    /// slot. After expansion that second witness can be a system control to
    /// the tray's right whose position is checked by preservesRightSlots.
    private var slots: [CGRect] {
        let controls = windows.filter { $0.minX != screen.minX || $0.maxX != screen.maxX }
        guard controls.count < windows.count, let anchor = slot(for: tray, in: controls) else { return windows }
        let separate = (items + protected).contains { frame in
            guard let other = slot(for: frame, in: controls) else { return false }
            return other != anchor
        }
        let system = controls.contains {
            $0.minX >= anchor.maxX && $0.maxX <= screen.maxX + 1 &&
                $0.minY < anchor.maxY && $0.maxY > anchor.minY && slot(for: $0, in: controls) == $0
        }
        return separate || system ? controls : windows
    }

    private func owner(of window: CGRect, in observed: [CGRect]) -> Int? {
        guard !overlaps(window, tray), !protected.contains(where: { overlaps(window, $0) }) else { return nil }
        let owners = items.indices.filter { onDisplay(items[$0]) && overlaps(window, items[$0]) }
        guard owners.count == 1, let index = owners.first,
              slot(for: items[index], in: observed) == window else { return nil }
        return index
    }

    var visibleIndices: [Int] {
        let observed = slots
        return observed.compactMap { owner(of: $0, in: observed) }.sorted()
    }

    /// A pinned app or meter needs its own independent, visible status slot.
    private func safeControls(in observed: [CGRect], after edge: CGFloat? = nil) -> Bool {
        var verified = [CGRect]()
        for frame in [tray] + protected {
            guard let window = slot(for: frame, in: observed), !verified.contains(window) else { return false }
            if let edge, !onRight(window, of: edge) || frame.minX < edge - 8 { return false }
            verified.append(window)
        }
        return true
    }

    /// AppKit's preferred position is a hint measured from the right edge.
    /// Never assume the actual order will agree with this estimate.
    var preferredPosition: Int? {
        let observed = slots
        guard safeControls(in: observed) else { return nil }
        let unknown = observed.filter { owner(of: $0, in: observed) == nil }
        let boundary = (protected + unknown + [tray]).map(\.minX).min() ?? tray.minX
        guard boundary > screen.minX, boundary <= screen.maxX, (screen.maxX - boundary) < 10_000,
              observed.contains(where: { $0.maxX <= boundary + 1 && owner(of: $0, in: observed) != nil })
        else { return nil }
        return Int(ceil(screen.maxX - boundary)) + 1
    }

    /// Every occupied slot affected by the divider must have one unique owner.
    /// AX-only buttons can never establish that a visible slot is safe to hide.
    func foldable(before divider: CGRect) -> [Int] {
        let observed = slots
        guard let separator = slot(for: divider, in: observed), divider.maxX <= tray.minX + 1,
              safeControls(in: observed, after: divider.maxX),
              protected.allSatisfy({ $0.minX >= divider.maxX - 1 }),
              !items.contains(where: { onDisplay($0) && overlaps($0, separator) }) else { return [] }
        var group = [Int]()
        for window in observed where window != separator && !onRight(window, of: divider.maxX) {
            guard window.maxX <= divider.midX, let index = owner(of: window, in: observed),
                  items[index].maxX <= divider.minX + 1 else { return [] }
            group.append(index)
        }
        return group.sorted()
    }

    private func onRight(_ window: CGRect, of edge: CGFloat) -> Bool {
        window.minX >= edge - 8 && window.midX > edge + 1
    }

    /// Strict path for a full-length, independently visible spacer.
    func confirmsFold(rightEdge: CGFloat) -> Bool {
        let observed = slots
        guard safeControls(in: observed, after: rightEdge), let spacer = observed.first(where: {
            $0.minX <= screen.minX + 1 && abs($0.maxX - rightEdge) <= 12 &&
            $0.width > max(100, screen.width / 3) && $0.maxX <= tray.minX + 8
        }) else { return false }
        return observed.allSatisfy { $0 == spacer || onRight($0, of: spacer.maxX) }
    }

    /// Some hosts omit the wide divider from their on-screen list, or report
    /// only its clipped portion. Require both a measured AppKit expansion and
    /// the disappearance of the entire previously verified left group.
    func confirmsFold(rightEdge: CGFloat, expandedDivider: CGRect, previouslyVisible: [CGRect]) -> Bool {
        let observed = slots
        guard inStrip(expandedDivider), expandedDivider.width > 100,
              abs(expandedDivider.maxX - rightEdge) <= 12, expandedDivider.maxX <= tray.minX + 8,
              safeControls(in: observed, after: rightEdge), !previouslyVisible.isEmpty,
              previouslyVisible.allSatisfy({ frame in
                  onDisplay(frame) && frame.minX >= expandedDivider.minX - 1 && frame.maxX <= rightEdge + 1 &&
                      !observed.contains(where: { matches($0, frame) })
              }) else { return false }
        let affected = observed.filter { !onRight($0, of: rightEdge) }
        if affected.isEmpty { return true }
        guard affected.count == 1, let spacer = affected.first, spacer.width > 100,
              abs(spacer.maxX - rightEdge) <= 12, spacer.maxX <= tray.minX + 8 else { return false }
        return previouslyVisible.allSatisfy { $0.minX >= spacer.minX - 1 }
    }

    /// When an app provides neither a frame nor a visible-children list,
    /// any unidentified slot could be its button. Account for the entire
    /// strip, including slots between known owners and beyond the tray.
    func canPresentUnplaced(excluding divider: CGRect? = nil) -> Bool {
        let observed = slots
        guard otherSlots.isEmpty, let anchor = slot(for: tray, in: observed) else { return false }
        let separator = divider.flatMap { $0.width < 100 ? slot(for: $0, in: observed) : nil }
        let known = protected.compactMap { slot(for: $0, in: observed) }
        return observed.allSatisfy { window in
            window == anchor || window == separator || known.contains(window) ||
                owner(of: window, in: observed) != nil
        }
    }

    func hasVisibleSlot(at frame: CGRect) -> Bool {
        slot(for: frame, in: slots) != nil
    }

    /// Two overlapping windows cannot prove a unique owner, but even one
    /// plausible match vetoes reporting that the original has disappeared.
    func hasMatchingSlot(at frame: CGRect) -> Bool {
        slots.contains { matches($0, frame) }
    }

    func isOnRight(_ frame: CGRect, of edge: CGFloat) -> Bool {
        guard let window = slot(for: frame, in: slots) else { return false }
        return frame.minX >= edge - 8 && onRight(window, of: edge)
    }

    var visibleProtectedCount: Int {
        let observed = slots
        return protected.filter { slot(for: $0, in: observed) != nil }.count
    }

    func rightSlots(after edge: CGFloat) -> [CGRect] {
        slots.filter { onRight($0, of: edge) }
    }

    func rightSlotCount(after edge: CGFloat) -> Int { rightSlots(after: edge).count }

    /// A changing badge grows leftward from the tray's fixed right edge. Only
    /// slots between the divider and tray should translate with that change.
    /// Check each old slot individually so an extra window cannot mask a loss.
    func preservesRightSlots(_ previous: [CGRect], from oldEdge: CGFloat, after edge: CGFloat,
                             requireKnownAdditions: Bool = false) -> Bool {
        let current = rightSlots(after: edge)
        guard let anchor = slot(for: tray, in: current), oldEdge.isFinite, edge.isFinite else { return false }
        let shift = edge - oldEdge
        let oldTrays = previous.filter {
            abs($0.maxX - anchor.maxX) <= 2 && abs($0.minX + shift - anchor.minX) <= 2
        }
        guard oldTrays.count == 1, let oldTray = oldTrays.first else { return false }
        var used = [anchor]
        for old in previous where old != oldTray {
            let expected = old.offsetBy(dx: old.midX < oldTray.midX ? shift : 0, dy: 0)
            let matches = current.filter { overlaps($0, expected) }
            guard matches.count == 1, let found = matches.first, !used.contains(found),
                  abs(found.minX - expected.minX) <= 4, abs(found.maxX - expected.maxX) <= 4,
                  abs(found.width - expected.width) <= 2 else { return false }
            used.append(found)
        }
        // An unplaced button could now own a newly arrived slot. Existing
        // system slots were already present when the target was on the left.
        if requireKnownAdditions {
            let observed = slots
            for window in current where !used.contains(window) {
                guard owner(of: window, in: observed) != nil ||
                    protected.contains(where: { slot(for: $0, in: observed) == window }) else { return false }
            }
        }
        return true
    }
}
