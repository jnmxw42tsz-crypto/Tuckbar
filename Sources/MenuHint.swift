import AppKit

/// A fallback for a third-party item without a press or secondary AX action.
/// No modal alert, app activation, or change to the user's pause preference.
@MainActor
final class MenuHint {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    func showUnavailable(name: String, canReveal: Bool, below anchor: BarAnchor) {
        if canReveal {
            present(L("To use the original icon, hold Option and click \(name) in the second row.",
                      "按住 ⌥ Option 点第二排里的「\(name)」，可临时显示它的顶栏图标。"), below: anchor)
        } else {
            present(L("Couldn’t open \(name) from the second row.",
                      "这次未能从第二排打开「\(name)」。"), below: anchor)
        }
    }

    func showSystemLimit(group: Bool, below anchor: BarAnchor) {
        let text = group
            ? L("macOS can’t show this Control Center group on its own. Other icons are still hidden.",
                "macOS 无法单独显示这个控制中心分组。其他图标仍保持收起。")
            : L("This system control can’t be shown on its own. Other icons are still hidden.",
                "无法单独显示这个系统控件。其他图标仍保持收起。")
        present(text, below: anchor)
    }

    func showTemporary(name: String, below anchor: BarAnchor) {
        present(L("Click \(name) in the menu bar. It will hide again automatically.",
                  "请点顶栏里的「\(name)」原图标，用完会自动收起。"), below: anchor)
    }

    func showMissing(name: String, below anchor: BarAnchor) {
        present(L("Couldn’t show \(name) on its own.",
                  "无法单独显示「\(name)」，已取消临时显示。"), below: anchor)
    }

    func showReturnPending(below anchor: BarAnchor) {
        present(L("macOS hasn’t hidden the temporary icon yet. Tuckbar will retry.",
                  "系统暂时未能收回临时图标，Tuckbar 会自动重试。"), below: anchor)
    }

    func showShortcutUnavailable(below anchor: BarAnchor) {
        present(L("Couldn’t enable ⌃⌥⌘T. Another app may already use that shortcut.",
                  "无法启用 ⌃⌥⌘T，其他应用可能已占用这个快捷键。"), below: anchor)
    }

    private func present(_ text: String, below anchor: BarAnchor) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.alignment = .center
        let width = min(anchor.screen.frame.width - 56, 270)
        label.preferredMaxLayoutWidth = width
        let height = max(18, label.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: width, height: 300)).height ?? 36)
        label.frame = CGRect(x: 14, y: 10, width: width, height: ceil(height))
        let content = NSVisualEffectView(frame: CGRect(x: 0, y: 0, width: width + 28, height: ceil(height) + 20))
        content.material = .popover
        content.state = .active
        content.wantsLayer = true
        content.layer?.cornerRadius = 14
        content.layer?.masksToBounds = true
        content.addSubview(label)
        let rect = BarLayout.frame(for: content.frame.size, below: anchor.frame, on: anchor.screen.frame)
        panel.setFrame(rect, display: false)
        panel.contentView = content
        panel.orderFrontRegardless()
        NSAccessibility.post(element: panel, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    func close() {
        panel.orderOut(nil)
        panel.contentView = nil
    }
}
