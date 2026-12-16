import AppKit

// Compile the real ClassicBar, ClassicLayout and BarPolicy into this test
// module. These stand-ins shadow the platform inputs only in this executable.
// No application, status bar, preferences domain or AX process is opened.
final class UserDefaults {
    private var values: [String: Int] = [:]
    func integer(forKey key: String) -> Int { values[key] ?? 0 }
    func set(_ value: Int, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values[key] = nil }
}

struct NSScreen {
    static let screens = [NSScreen()]
    let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
}

struct NSWorkspace {
    static let shared = NSWorkspace()
    let runningApplications: [NSRunningApplication] = []
}

enum NSEvent { static var modifierFlags = AppKit.NSEvent.ModifierFlags() }
func L(_ english: String, _ chinese: String) -> String { english }
let AXIsProcessTrusted: () -> Bool = { MenuItems.trusted }
let CGWindowListCopyWindowInfo: (CGWindowListOption, CGWindowID) -> CFArray? = { _, _ in
    preconditionFailure("Window geometry must be supplied by the test")
}

// Model a status button in screen coordinates. Its requested length and the
// occupied slots returned by a separate scan deliberately need not agree.
final class NSStatusItem {
    enum Font {
        enum Weight { case medium }
        case systemFont(ofSize: CGFloat, weight: Weight)
    }
    var font: Font?
    var autosaveName: String?
    var toolTip: String?
    var title = ""
    var isEnabled = true
    var isVisible = true
    var length: CGFloat
    var right: CGFloat
    init(right: CGFloat, length: CGFloat) { self.right = right; self.length = length }
    var button: NSStatusItem? { self }
    var window: NSStatusItem? { self }
    var bounds: CGRect { CGRect(x: right - length, y: 878, width: length, height: 22) }
    func convert(_ rect: CGRect, to: Any?) -> CGRect { rect }
    func convertToScreen(_ rect: CGRect) -> CGRect { rect }
    func setAccessibilityLabel(_ text: String) {}
}

final class NSStatusBar {
    static let system = NSStatusBar()
    private(set) var divider: NSStatusItem?
    func statusItem(withLength length: CGFloat) -> NSStatusItem {
        precondition(divider == nil, "Installed two dividers")
        let item = NSStatusItem(right: 1090, length: length)
        divider = item
        return item
    }
    func removeStatusItem(_ item: NSStatusItem) {
        precondition(item === divider && item.length == 14 && item.isEnabled, "Restore before removal")
        divider = nil
    }
}

// Advance the production work items, including cancellations, without sleep.
final class DispatchQueue {
    static let main = DispatchQueue()
    private(set) var systemUptime: TimeInterval = 100
    private var tasks: [(TimeInterval, DispatchWorkItem)] = []
    func asyncAfter(deadline: TimeInterval, execute task: DispatchWorkItem) {
        tasks.append((deadline, task))
        tasks.sort { $0.0 < $1.0 }
    }
    func advance(_ seconds: TimeInterval) {
        let until = systemUptime + seconds
        while let (due, task) = tasks.first, due <= until {
            tasks.removeFirst()
            systemUptime = due
            if !task.isCancelled { task.perform() }
        }
        systemUptime = until
    }
}
enum ProcessInfo { static let processInfo = DispatchQueue.main }
extension TimeInterval { static func now() -> Self { ProcessInfo.processInfo.systemUptime } }

struct MenuItemRef {
    let pid: pid_t
    let frame: CGRect
    var bundleID: String { "fixture.\(pid)" }
    var classic: MenuItemRef? { self }
    var application: MenuItemRef { self }
    var isTerminated: Bool { false }
    func isCurrent(pid: pid_t, id: String) -> Bool { self.pid == pid && bundleID == id }
    func sameElement(as other: Self) -> Bool { pid == other.pid }
}

struct ClassicMenuSnapshot {
    let items: [MenuItemRef]
    var blocked: [CGRect] = []
    var unresolved: Set<pid_t> = []
    var unanswered: Set<pid_t> = []
    var interrupted = false
    var complete = true
    var completeExceptForUnplacedItems = true
}

enum MenuItems {
    static var trusted = true
    static func classicSnapshot(applications: [NSRunningApplication]) -> ClassicMenuSnapshot {
        preconditionFailure("Discovery must be supplied by the test")
    }
}

@MainActor
enum MenuAccess {
    typealias Reply = @MainActor (ClassicMenuSnapshot, [CGRect]) -> Void
    static var pending: Reply?
    // Hold just the completion so tests can deliver a late result from an
    // earlier session. Never run the real discovery or window-list operation.
    static func read(_ operation: () -> (ClassicMenuSnapshot, [CGRect]), then completion: @escaping Reply) {
        precondition(pending == nil, "Overlapping discovery")
        pending = completion
    }
    static func take() -> Reply {
        guard let reply = pending else { preconditionFailure("Expected a scheduled read") }
        pending = nil
        return reply
    }
}

@main @MainActor
enum ClassicSessionTests {
    static func main() {
        let clock = DispatchQueue.main, system = NSStatusBar.system
        let tray = NSStatusItem(right: 1322, length: 22)
        let defaults = UserDefaults(), pins = MenuBarPins(saved: ["fixture.2"])
        var allowed = true, lostAccess = 0
        var catalogs = [[pid_t]](), rows = [[pid_t]]()
        let bar = ClassicBar(mode: .classic, tray: tray, defaults: defaults, canUpdate: { allowed },
                             publish: { catalog, row in
            catalogs.append(catalog.map(\.pid))
            rows.append(row.map(\.pid))
        }, lostAccess: { lostAccess += 1 })

        func slot(_ x: CGFloat, _ width: CGFloat = 22) -> CGRect {
            CGRect(x: x, y: 0, width: width, height: 22)
        }
        let left = slot(1000), pin = slot(1100), right = slot(1200), anchor = slot(1300)
        let line = slot(1076, 14), spacer = slot(-1790, 2880)
        let open = [left, pin, right, anchor], narrow = open + [line]
        let closed = [spacer, pin, right, anchor]
        let items = [MenuItemRef(pid: 1, frame: left), MenuItemRef(pid: 2, frame: pin),
                     MenuItemRef(pid: 3, frame: right)]
        let visible = ClassicMenuSnapshot(items: items)
        let folded = ClassicMenuSnapshot(items: [MenuItemRef(pid: 1, frame: .zero)] + items.dropFirst(),
                                         complete: false)

        @MainActor func scan(_ windows: [CGRect], _ snapshot: ClassicMenuSnapshot) {
            clock.advance(0.65)
            MenuAccess.take()(snapshot, windows)
        }
        @MainActor func requestFold() {
            bar.start(pins: pins)
            scan(open, visible)
            precondition(system.divider?.length == 14 && catalogs.last == [1, 2, 3] && rows.last == [1, 3],
                         "Install a slim divider first")
            precondition(defaults.integer(forKey: "NSStatusItem Preferred Position Tuckbar.Section") == 341,
                         "Request placement just left of the pin")
            scan(narrow, visible)
            precondition(system.divider?.length == 14, "One settled reading cannot collapse the bar")
            scan(narrow, visible)
            precondition(system.divider?.length == 2880 && system.divider?.isEnabled == false)
            precondition(bar.foldedCount == 0 && rows.last == [1, 3], "A request is not a verified fold")
        }

        requestFold()
        scan(closed, folded)
        clock.advance(3.5)
        precondition(bar.foldedCount == 1 && rows.last == [1] && system.divider?.length == 2880,
                     "Verified fold survives the watchdog and keeps the pin and right-hand item visible")
        bar.refresh()
        clock.advance(0.5)
        let previousOwner = MenuAccess.take(), beforeChange = rows.count
        bar.refresh(protectNewOwner: true)
        precondition(system.divider == nil && bar.foldedCount == 0, "Release before scanning a new protected owner")
        previousOwner(folded, closed)
        precondition(rows.count == beforeChange, "Discard reads begun before the owner changed")
        scan(open, visible)
        precondition(system.divider?.length == 14, "Rediscover after an owner change")
        scan(narrow, visible)
        clock.advance(0.65)
        bar.refresh()
        MenuAccess.take()(visible, narrow)
        scan(narrow, visible)
        precondition(system.divider?.length == 14, "An app change during discovery invalidates the proposal")
        scan(narrow, visible)
        precondition(system.divider?.length == 2880, "Two fresh matching reads allow expansion")
        bar.stop(keepDivider: true)
        bar.adjustDivider()
        precondition(bar.isAdjusting && system.divider?.length == 14 && system.divider?.isEnabled == true)
        system.divider?.right = 1080
        bar.start(pins: pins)
        precondition(!bar.isAdjusting && defaults.integer(forKey: "ClassicDividerOffset") == 360)
        bar.stop()
        bar.resetDivider()
        precondition(defaults.integer(forKey: "ClassicDividerOffset") == 0, "Restore automatic placement")

        requestFold()
        allowed = false
        clock.advance(3)
        precondition(system.divider?.length == 2880 && MenuAccess.pending == nil)
        clock.advance(0.5)
        precondition(system.divider == nil && bar.foldedCount == 0, "A blocked verification must time out")
        allowed = true
        bar.refresh()
        scan(open, visible)
        precondition(system.divider == nil && rows.last == [1, 3], "Keep the row during retry backoff")

        requestFold()
        scan(closed.filter { $0 != pin }, folded)
        precondition(system.divider == nil && bar.foldedCount == 0 && rows.last == [1, 3],
                     "Release if a pinned slot disappears")
        requestFold()
        scan(narrow, visible)
        precondition(system.divider == nil && rows.last == [1, 3], "A refused expansion leaves originals visible")
        requestFold()
        system.divider?.isVisible = false
        scan(closed, folded)
        precondition(system.divider == nil && bar.foldedCount == 0 && rows.last == [1, 3],
                     "A stale wide window cannot stand in for a disappeared divider")

        // Fail automatic placement three times in the same session. Quiet
        // desktops should not keep flashing the divider, but an owner change
        // can remove a previously blocking status slot.
        bar.start(pins: pins)
        scan(open, visible)
        for pause in [6.0, 18.0, 90.0] {
            precondition(system.divider?.length == 14)
            scan(open, visible)
            precondition(system.divider == nil, "No matching divider window")
            clock.advance(pause)
            MenuAccess.take()(visible, open)
        }
        precondition(system.divider == nil, "Stop repeated placement on an unchanged desktop")
        bar.refresh()
        scan(open, visible)
        precondition(system.divider?.length == 14, "An owner change can unblock automatic placement")

        bar.start(pins: pins)
        scan(open, visible)
        scan([pin, right, anchor], ClassicMenuSnapshot(items: [items[1]], unanswered: [3]))
        precondition(catalogs.last == [2, 3] && rows.last == [3] && system.divider == nil,
                     "Only the unanswered owner keeps its previous button after another owner removes one")
        bar.start(pins: pins)
        scan(open, visible)
        scan([], ClassicMenuSnapshot(items: [items[1]], interrupted: true, complete: false,
                                     completeExceptForUnplacedItems: false))
        precondition(rows.last == [1, 3] && system.divider == nil,
                     "An interrupted scan cannot establish which owners removed their buttons")

        requestFold()
        clock.advance(0.5)
        let late = MenuAccess.take(), beforePause = rows.count
        bar.stop()
        precondition(system.divider == nil && bar.foldedCount == 0, "Pause releases an unverified fold")
        bar.start(pins: pins)
        late(folded, closed)
        precondition(rows.count == beforePause && system.divider == nil, "Ignore an earlier session after resume")
        NSEvent.modifierFlags = .command
        clock.advance(1)
        precondition(MenuAccess.pending == nil, "Defer while Command is held")
        NSEvent.modifierFlags = []
        clock.advance(0.65)
        allowed = false
        MenuAccess.take()(visible, open)
        precondition(rows.count == beforePause && system.divider == nil, "Recheck the gate at completion")
        allowed = true
        scan(open, visible)
        bar.stop()
        clock.advance(10)
        precondition(MenuAccess.pending == nil && system.divider == nil, "Quit cancels scheduled work")

        bar.start(pins: pins)
        clock.advance(0.5)
        MenuItems.trusted = false
        let beforeLoss = rows.count
        MenuAccess.take()(visible, open)
        precondition(lostAccess == 1 && rows.count == beforeLoss && system.divider == nil,
                     "Permission loss during a scan must not publish or install a divider")
        bar.stop()

        MenuItems.trusted = true
        let mirror = ClassicBar(mode: .mirror, tray: tray, defaults: defaults, canUpdate: { true },
                                publish: { _, row in rows.append(row.map(\.pid)) },
                                lostAccess: { preconditionFailure("Unexpected access loss") })
        mirror.start(pins: pins)
        scan(open, visible)
        mirror.adjustDivider()
        precondition(rows.count == beforeLoss + 1 && rows.last == [1, 3] && system.divider == nil,
                     "Row-only mode cannot install a divider, even manually")
        mirror.stop()
        print("Classic session checks passed with simulated status items and time.")
    }
}
