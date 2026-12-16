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
        let candidates = frames.filter { bar.intersects($0) && $0.width > 0 && $0.height > 0 }.map {
            CGRect(x: $0.minX, y: bar.minY, width: $0.width, height: barHeight)
        }
        if let hit = candidates.first(where: { $0.insetBy(dx: -2, dy: -3).contains(pointer) }) {
            return hit
        }
        // On a new Space, the host may still report a slot from the previous Space.
        if bar.insetBy(dx: 0, dy: -3).contains(pointer) {
            return CGRect(x: pointer.x - 17, y: bar.minY, width: 34, height: barHeight)
        }
        return candidates.first ?? CGRect(x: max(bar.minX, bar.maxX - 215), y: bar.minY,
                                          width: min(34, bar.width), height: barHeight)
    }
}

@MainActor
struct BarAnchor {
    let frame: CGRect
    let screen: NSScreen

    static func current(button: NSStatusBarButton?, hostFrames: [CGRect]) -> BarAnchor? {
        let screens = NSScreen.screens
        guard let first = screens.first else { return nil }
        let pointer = NSEvent.mouseLocation
        var candidates = hostFrames.map { BarLayout.appKitRect($0, primaryTop: first.frame.maxY) }
        if let button, let window = button.window {
            candidates.append(window.convertToScreen(button.convert(button.bounds, to: nil)))
        }
        let underMouse = screens.first { $0.frame.contains(pointer) }
        let liveScreen = screens.first { screen in
            guard let live = candidates.first else { return false }
            return screen.frame.contains(CGPoint(x: live.midX, y: live.midY))
        }
        let screen = underMouse ?? liveScreen ?? NSScreen.main ?? first
        let height = screen.frame.maxY - screen.visibleFrame.maxY
        let actualHeight = (20...56).contains(height) ? height : max(30, screen.safeAreaInsets.top)
        let frame = BarLayout.barAnchor(pointer: pointer, frames: candidates, screen: screen.frame, barHeight: actualHeight)
        return BarAnchor(frame: frame, screen: screen)
    }
}
