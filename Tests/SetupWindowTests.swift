// Concatenate after SetupWindow.swift to exercise its private view actions.
// No application is started, no panel is shown and no settings are opened.
func L(_ en: String, _ zh: String) -> String { en }
enum TuckbarMark { static func menuImage() -> NSImage { fatalError("No artwork") } }
@MainActor let NSApp = TestApplication()
@MainActor final class TestApplication {
    var activations = 0
    var applicationIconImage: NSImage { fatalError("No application") }
    func activate(ignoringOtherApps: Bool = false) { activations += 1 }
}
struct NSEvent {
    let charactersIgnoringModifiers: String?
    var modifierFlags: AppKit.NSEvent.ModifierFlags = []
    var keyCode: UInt16 = 0
}
@MainActor protocol NSWindowDelegate: AnyObject { func windowShouldClose(_ sender: NSWindow) -> Bool }
@MainActor class NSWindow {
    static weak var latest: NSWindow?
    weak var delegate: NSWindowDelegate?
    var title = ""
    var titlebarAppearsTransparent = false, isReleasedWhenClosed = true
    var isVisible = false, isMiniaturized = false
    var frame = CGRect.zero, contentView: Any?
    var screen: NSScreen? { nil }
    init(contentRect: CGRect, styleMask: AppKit.NSWindow.StyleMask, backing: AppKit.NSWindow.BackingStoreType, defer: Bool) {
        Self.latest = self
    }
    func performKeyEquivalent(with event: NSEvent) -> Bool { false }
    func performClose(_ sender: Any?) { _ = delegate?.windowShouldClose(self) }
    func close() { isVisible = false; isMiniaturized = false }
    func makeKeyAndOrderFront(_ sender: Any?) { isVisible = true }
    func deminiaturize(_ sender: Any?) { isMiniaturized = false }
    func setContentSize(_ size: CGSize) { frame.size = size }
    func constrainFrameRect(_ rect: CGRect, to screen: NSScreen?) -> CGRect { rect }
    func setFrame(_ rect: CGRect, display: Bool) { frame = rect }
    func center() {}
}
@MainActor private final class NSHostingView {
    let rootView: SetupContent
    let fittingSize = CGSize(width: 460, height: 300)
    var sizingOptions = [Int]()
    init(rootView: SetupContent) { self.rootView = rootView }
}

@main @MainActor enum SetupWindowTests {
    static func main() {
        var calls = [String]()
        let setup = SetupWindow(onCancel: { calls.append("cancel") }, onAuthorize: { calls.append("authorize") },
                                onRetry: { calls.append("retry") }, onQuit: { calls.append("quit") },
                                onOverview: { _ in calls.append("overview") })
        let window = NSWindow.latest!
        @MainActor func content() -> SetupContent { (window.contentView as! NSHostingView).rootView }
        setup.present(.permission)
        let old = content()
        old.onAuthorize()
        precondition(calls == ["authorize"])
        calls.removeAll()
        setup.dismiss()
        setup.present(.failure("Retry"))
        let failed = content()
        setup.dismiss()
        let ready = OverviewState(phase: .ready, icons: [], bartenderRunning: false, note: nil)
        setup.present(.overview(ready))
        let previous = content()
        setup.dismiss()
        setup.present(.overview(ready))
        let current = content()
        old.onAuthorize()
        old.onQuit()
        failed.onRetry()
        previous.onOverview(.organize)
        old.onCancel()
        let stale = !setup.isOverview || !setup.isVisible || !calls.isEmpty
        if stale { print("FAIL: delayed actions from dismissed prompts reached the new overview", calls, setup.isVisible) }
        calls.removeAll()
        let quit = window.performKeyEquivalent(with: NSEvent(charactersIgnoringModifiers: "Q", modifierFlags: [.capsLock, .command]))
        let close = window.performKeyEquivalent(with: NSEvent(charactersIgnoringModifiers: "W", modifierFlags: [.capsLock, .command]))
        if !quit || !close { print("FAIL: Caps Lock disabled Command-Q or Command-W", quit, close) }
        if stale || !quit || !close { exit(1) }
        precondition(calls == ["quit", "cancel"] && !setup.isVisible)
        calls.removeAll()
        setup.present(.overview(ready))
        current.onOverview(.organize)
        precondition(calls.isEmpty)
        content().onOverview(.organize)
        precondition(calls == ["overview"])
        window.isVisible = false
        window.isMiniaturized = true
        let activations = NSApp.activations
        setup.updateOverview(.init(phase: .paused, icons: [], bartenderRunning: false, note: nil))
        precondition(window.isMiniaturized && NSApp.activations == activations)
        setup.bringForward()
        precondition(!window.isMiniaturized && window.isVisible && NSApp.activations == activations + 1)
        for modifier in [AppKit.NSEvent.ModifierFlags.shift, .option, .control] {
            let modified = NSEvent(charactersIgnoringModifiers: "Q", modifierFlags: [.command, modifier])
            precondition(!window.performKeyEquivalent(with: modified), "Leave other combinations alone")
        }
        precondition(window.performKeyEquivalent(with: NSEvent(charactersIgnoringModifiers: "q", modifierFlags: .command)))
        precondition(window.performKeyEquivalent(with: NSEvent(charactersIgnoringModifiers: "w", modifierFlags: .command)))
        precondition(calls == ["overview", "quit", "cancel"] && !setup.isVisible)
        setup.present(.permission)
        precondition(window.performKeyEquivalent(with: NSEvent(charactersIgnoringModifiers: nil, keyCode: 53)))
        precondition(!setup.isVisible && calls.last == "cancel")
        print("Setup permission, retry, reopened overview, minimized updates and keyboard dismissal passed offscreen.")
    }
}
