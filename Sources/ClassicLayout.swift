import Foundation
import CoreGraphics

/// Capability tests for the hosted bar must never load that framework on
/// older systems. A future missing host is also not a classic menu bar.
enum BarMode: String {
    case classic, hosted, mirror, unavailable

    static func select(majorVersion: Int, hostSupported: @autoclosure () -> Bool) -> Self {
        guard majorVersion >= 12 else { return .unavailable }
        guard majorVersion >= 27 else { return .classic }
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
    let windows: [CGRect]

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

    private var slots: [CGRect] {
        windows.filter { inStrip($0) && $0.maxX > screen.minX && $0.minX < screen.maxX }
    }

    private func matches(_ window: CGRect, _ frame: CGRect) -> Bool {
        inStrip(frame) && window.intersects(frame) &&
        abs(window.midX - frame.midX) <= 5 && abs(window.width - frame.width) <= 20
    }

    private func visible(_ frame: CGRect) -> Bool {
        guard inStrip(frame), frame.minX >= screen.minX - 1, frame.maxX <= screen.maxX + 1 else { return false }
        return slots.filter { matches($0, frame) }.count == 1
    }

    private func owner(of window: CGRect) -> Int? {
        let owners = items.indices.filter { matches(window, items[$0]) }
        return owners.count == 1 ? owners[0] : nil
    }

    /// AppKit's preferred position is a hint measured from the right edge.
    /// Never assume the actual order will agree with this estimate.
    var preferredPosition: Int? {
        guard visible(tray), !items.isEmpty, items.allSatisfy(inStrip),
              protected.allSatisfy(inStrip) else { return nil }
        let unknown = slots.filter { owner(of: $0) == nil }
        let boundary = (protected + unknown + [tray]).map(\.minX).min() ?? tray.minX
        guard boundary > screen.minX, boundary <= screen.maxX, (screen.maxX - boundary) < 10_000,
              items.contains(where: { $0.maxX <= boundary + 1 && visible($0) }) else { return nil }
        return Int(ceil(screen.maxX - boundary)) + 1
    }

    /// Widening a divider can hide only one contiguous left section. Every
    /// visible status window in it must correspond to one usable row button.
    func foldable(before divider: CGRect) -> [Int] {
        guard visible(tray), visible(divider), divider.maxX <= tray.minX + 1,
              items.allSatisfy(inStrip),
              protected.allSatisfy({ inStrip($0) && $0.minX >= divider.maxX - 1 }) else { return [] }
        let candidates = items.indices.filter { items[$0].maxX <= divider.minX + 1 }
        guard !candidates.isEmpty, items.allSatisfy({
            $0.maxX <= divider.minX + 1 || $0.minX >= divider.maxX - 1
        }) else { return [] }
        var seen = Set<Int>()
        for window in slots where !matches(window, divider) && window.minX < divider.midX {
            guard window.maxX <= divider.midX, let index = owner(of: window), candidates.contains(index),
                  seen.insert(index).inserted else { return [] }
        }
        return seen.isEmpty ? [] : candidates
    }

    /// The system can clamp a long status item or refuse the request. Only
    /// keep it when the tray and protected controls remain on the right.
    func confirmsFold(rightEdge: CGFloat) -> Bool {
        guard visible(tray), let spacer = slots.first(where: {
            $0.minX <= screen.minX + 1 && abs($0.maxX - rightEdge) <= 12 &&
            $0.width > max(100, screen.width / 3) && $0.maxX <= tray.minX + 8
        }), protected.allSatisfy({ inStrip($0) && $0.minX >= spacer.maxX - 8 }) else { return false }
        return slots.allSatisfy { $0 == spacer || $0.minX >= spacer.maxX - 8 }
    }

    func isOnRight(_ frame: CGRect, of edge: CGFloat) -> Bool {
        frame.minX >= edge - 8 && visible(frame)
    }

    var visibleProtectedCount: Int { protected.filter(visible).count }

    func rightSlotCount(after edge: CGFloat) -> Int {
        slots.filter { $0.minX >= edge - 8 && $0.midX > edge + 1 }.count
    }
}
