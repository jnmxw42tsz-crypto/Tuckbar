import AppKit

/// Accessibility uses a top-left origin on the main screen, even for a display above it.
enum BarLayout {
    enum TemporaryClick { case onIcon, sameRow, outside }

    /// Mouse locations and the verified menu extras both use the top-left
    /// coordinate space. A badge growing next to the icon can move it sideways.
    static func temporaryClick(at point: CGPoint, frames: [CGRect]) -> TemporaryClick {
        guard point.x.isFinite, point.y.isFinite else { return .outside }
        var sameRow = false
        for rect in frames where !rect.isEmpty && !rect.isInfinite {
            let hit = rect.insetBy(dx: -3, dy: -4)
            if hit.contains(point) { return .onIcon }
            if point.y >= hit.minY && point.y < hit.maxY { sameRow = true }
        }
        return sameRow ? .sameRow : .outside
    }

    static func appKitRect(_ accessibilityFrame: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: accessibilityFrame.minX, y: primaryTop - accessibilityFrame.maxY,
               width: accessibilityFrame.width, height: accessibilityFrame.height)
    }

    // A resized tray can overlap its cached slot. Give the live button
    // priority on a tie while retaining host replicas for other displays.
    static func anchorFrames(button: CGRect?, hostFrames: [CGRect], primaryTop: CGFloat) -> [CGRect] {
        var frames = hostFrames.map { appKitRect($0, primaryTop: primaryTop) }
        if let button, !button.isEmpty, !button.isInfinite { frames.insert(button, at: 0) }
        return frames
    }

    static func frame(for panelSize: CGSize, below anchor: CGRect, on screen: CGRect) -> CGRect {
        let margin: CGFloat = 8
        let width = min(panelSize.width, screen.width - 2 * margin)
        let x = min(max(screen.minX + margin, anchor.midX - width / 2), screen.maxX - margin - width)
        let y = max(screen.minY + margin, anchor.minY - panelSize.height - 5)
        return CGRect(x: x.rounded(), y: y.rounded(), width: width, height: panelSize.height)
    }

    static func barAnchor(pointer: CGPoint, frames: [CGRect], screen: CGRect, barHeight: CGFloat) -> CGRect {
        let bar = CGRect(x: screen.minX, y: screen.maxY - barHeight, width: screen.width, height: barHeight)
        // A button's 22-point content may be inset inside a 33-point bar.
        // Always hang the panel under the lower edge of the complete bar.
        let candidates = frames.filter {
            !$0.isInfinite && !$0.isEmpty && bar.contains(CGPoint(x: $0.midX, y: $0.midY))
        }.map {
            CGRect(x: $0.minX, y: bar.minY, width: $0.width, height: barHeight).intersection(bar)
        }
        // A cached slot's hit padding can overlap the live tray after a
        // layout change. Prefer a direct hit before applying any tolerance.
        if let exact = candidates.first(where: { $0.contains(pointer) }) { return exact }
        if let hit = candidates.first(where: { $0.insetBy(dx: -2, dy: -3).contains(pointer) }) {
            return hit
        }
        // On a new Space, the host may still report a slot from the previous Space.
        if bar.insetBy(dx: 0, dy: -3).contains(pointer) {
            let width = min(34, bar.width)
            let x = min(max(bar.minX, pointer.x - width / 2), bar.maxX - width)
            return CGRect(x: x, y: bar.minY, width: width, height: barHeight)
        }
        return candidates.first ?? CGRect(x: max(bar.minX, bar.maxX - 215), y: bar.minY,
                                          width: min(34, bar.width), height: barHeight)
    }
}

@MainActor
struct BarAnchor {
    var frame: CGRect
    let screen: NSScreen
    var liveTrayFrame: (() -> CGRect?)?

    // The panel stays where it opened. The button used to close it can
    // slide sideways as a neighboring meter or the unread count changes.
    var clickFrame: CGRect {
        guard let live = liveTrayFrame?(), !live.isEmpty, !live.isInfinite,
              live.midY >= frame.minY, live.midY < frame.maxY else { return frame }
        return CGRect(x: live.minX, y: frame.minY, width: live.width, height: frame.height)
    }

    static func current(button: NSStatusBarButton?, hostFrames: [CGRect]) -> BarAnchor? {
        let screens = NSScreen.screens
        guard let first = screens.first else { return nil }
        let pointer = NSEvent.mouseLocation
        let live = button.flatMap { $0.window?.convertToScreen($0.convert($0.bounds, to: nil)) }
        let candidates = BarLayout.anchorFrames(button: live, hostFrames: hostFrames, primaryTop: first.frame.maxY)
        let underMouse = screens.first { $0.frame.contains(pointer) }
        let liveScreen = screens.first { screen in
            guard let live = candidates.first else { return false }
            return screen.frame.contains(CGPoint(x: live.midX, y: live.midY))
        }
        let screen = underMouse ?? liveScreen ?? NSScreen.main ?? first
        let height = screen.frame.maxY - screen.visibleFrame.maxY
        let actualHeight = (20...56).contains(height) ? height : max(30, screen.safeAreaInsets.top)
        let frame = BarLayout.barAnchor(pointer: pointer, frames: candidates, screen: screen.frame, barHeight: actualHeight)
        let display = screen.frame
        return BarAnchor(frame: frame, screen: screen, liveTrayFrame: { [weak button] in
            guard let button, let window = button.window else { return nil }
            let current = window.convertToScreen(button.convert(button.bounds, to: nil))
            // A menu bar replica can be on a different display. Do not let
            // the live primary button displace the replica's hit area.
            guard display.contains(CGPoint(x: current.midX, y: current.midY)) else { return nil }
            return current
        })
    }
}
