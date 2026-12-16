import AppKit

// A real status button with two distinct Accessibility actions. The test asks
// this process to perform the native action first, then compares drawer events.
@MainActor
private final class ClickCell: NSButtonCell {
    var primary: (() -> Void)?
    var secondary: (() -> Void)?
    var refusesMenu = false

    override func accessibilityPerformPress() -> Bool {
        primary?()
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard !refusesMenu else { return false }
        secondary?()
        return true
    }

    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == #selector(accessibilityPerformShowMenu) { return !refusesMenu }
        if selector == #selector(accessibilityPerformPress) { return true }
        return super.isAccessibilitySelectorAllowed(selector)
    }
}

@main
@MainActor
private final class ClickFixture: NSObject, NSApplicationDelegate, NSMenuDelegate, NSPopoverDelegate {
    private var item: NSStatusItem!
    private var cell: ClickCell!
    private var mode = "menu"
    private var menu: NSMenu?
    private var popover: NSPopover?
    private var anchor: NSPanel?
    private var openedAt: TimeInterval = 0
    private let sentinel = Bundle.main.bundleIdentifier == "local.tuckbar.ClickSentinel"

    static func main() {
        guard CommandLine.arguments.dropFirst() == ["--managed"],
              ["local.tuckbar.ClickFixture", "local.tuckbar.ClickSentinel"].contains(Bundle.main.bundleIdentifier)
        else { exit(64) }
        let app = NSApplication.shared
        let delegate = ClickFixture()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    private func report(_ value: String) {
        print(value)
        fflush(stdout)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Put just the two disposable test buttons near the right edge.
        // A crowded bar can collapse unrelated items onto one placeholder.
        let placement = sentinel ? "ClickSentinelQA" : "ClickTargetQA"
        UserDefaults.standard.register(defaults: ["NSStatusItem Preferred Position " + placement: sentinel ? 60 : 1])
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = placement
        guard let button = item.button else { exit(1) }
        if !sentinel {
            cell = ClickCell(textCell: "")
            cell.primary = { [weak self] in self?.press() }
            cell.secondary = { [weak self] in self?.showMenu(secondary: true) }
            button.cell = cell
        }
        let name = sentinel ? "ClickSentinel" : "ClickTarget"
        button.image = NSImage(systemSymbolName: sentinel ? "circle.grid.2x2" : "cursorarrow.square",
                               accessibilityDescription: name)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.setAccessibilityIdentifier(name)
        button.cell?.setAccessibilityIdentifier(name)
        button.setAccessibilityLabel(name)
        button.action = #selector(press)
        button.target = self
        report("ready")
        DispatchQueue.global(qos: .utility).async {
            while let command = readLine() {
                DispatchQueue.main.async { self.handle(command) }
                if command == "quit" { return }
            }
            DispatchQueue.main.async { self.handle("quit") }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { self.handle("quit") }
    }

    private func handle(_ command: String) {
        if command == "quit" {
            menu?.cancelTrackingWithoutAnimation()
            popover?.close()
            anchor?.orderOut(nil)
            NSStatusBar.system.removeStatusItem(item)
            NSApp.terminate(nil)
            return
        }
        guard !sentinel else { report("unexpected command"); return }
        switch command {
        case "menu", "popover", "secondary", "refuse", "long", "watch":
            mode = command
            cell.refusesMenu = command == "refuse"
            report("armed \(mode)")
        case "checkpoint" where mode == "watch" || mode == "refuse":
            // Acknowledge only after earlier actions on the main queue have
            // reported. The harness checks the complete ordered transcript.
            report("checkpoint")
        case "native": item.button?.performClick(nil)
        default: report("unknown command")
        }
    }

    @objc private func press() {
        guard !sentinel else { report("unexpected sentinel press"); return }
        if mode == "popover" { showPopover() }
        else { showMenu(secondary: false) }
    }

    // An owner can choose where its content appears. Use a tiny transparent
    // anchor so a hidden or zero-width status slot still has a valid popover.
    private var origin: NSPoint {
        let screen = NSScreen.main?.visibleFrame ?? .zero
        return NSPoint(x: screen.midX, y: screen.maxY - 16)
    }

    private func showPopover() {
        report("primary")
        guard popover == nil else { report("duplicate"); return }
        let panel = NSPanel(contentRect: NSRect(origin: origin, size: .init(width: 2, height: 2)),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.orderFrontRegardless()
        anchor = panel
        let body = NSViewController()
        let label = NSTextField(labelWithString: "Tuckbar test popover")
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 12, width: 184, height: 22)
        body.view = NSView(frame: NSRect(x: 0, y: 0, width: 184, height: 44))
        body.view.addSubview(label)
        let popup = NSPopover()
        popup.animates = false
        popup.contentViewController = body
        popup.delegate = self
        popover = popup
        guard let view = panel.contentView else { report("missing anchor"); return }
        popup.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { popup.close() }
    }

    func popoverDidShow(_ notification: Notification) { report("opened popover") }
    func popoverDidClose(_ notification: Notification) {
        report("closed popover")
        anchor?.orderOut(nil)
        anchor = nil
        popover = nil
    }

    private func showMenu(secondary: Bool) {
        report(secondary ? "secondary" : "primary")
        if mode == "watch" { return }
        guard menu == nil else { report("duplicate"); return }
        let title = secondary ? "secondary" : "menu"
        let popup = NSMenu(title: title)
        popup.autoenablesItems = false
        popup.addItem(withTitle: "Tuckbar test \(title)", action: nil, keyEquivalent: "")
        popup.delegate = self
        menu = popup
        popup.popUp(positioning: nil, at: origin, in: nil)
        menu = nil
    }

    func menuWillOpen(_ menu: NSMenu) {
        openedAt = ProcessInfo.processInfo.systemUptime
        report("opened \(menu.title)")
        let timer = Timer(timeInterval: mode == "long" ? 2.8 : 0.55, target: self,
                          selector: #selector(closeMenu), userInfo: menu, repeats: false)
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
    }

    @objc private func closeMenu(_ timer: Timer) {
        guard let original = timer.userInfo as? NSMenu, menu === original else { return }
        original.cancelTrackingWithoutAnimation()
    }

    func menuDidClose(_ menu: NSMenu) {
        if mode == "long" {
            let milliseconds = Int((ProcessInfo.processInfo.systemUptime - openedAt) * 1000)
            report("duration \(milliseconds)")
        }
        report("closed \(menu.title)")
    }
}
