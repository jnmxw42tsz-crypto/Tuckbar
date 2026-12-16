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

    func showUnavailable(name: String, below anchor: BarAnchor) {
        present(L("\(name) doesn’t support this action here. Right-click Tuckbar and choose Show All Items to use the original.",
                  "「\(name)」不支持直接打开。右键点按 Tuckbar，选择“显示所有项目”可使用原图标。"), below: anchor)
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
