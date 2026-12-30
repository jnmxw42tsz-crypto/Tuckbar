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
    static var screens = [NSScreen()]
    var frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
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
    var staleWideOrigin = false
    var frame: CGRect {
        if staleWideOrigin && length > 100 { return CGRect(x: right - 14, y: 878, width: length, height: 22) }
        return bounds
    }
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
    var token: Int = 0
    var button: Int { token }
    var identifier = ""
    var visibleInExtrasBar: Bool?
    var bundleID: String { "fixture.\(pid)" }
    var classic: MenuItemRef? { self }
    var application: MenuItemRef { self }
    var isTerminated: Bool { false }
    func isCurrent(pid: pid_t, id: String) -> Bool { self.pid == pid && bundleID == id }
    func sameElement(as other: Self) -> Bool { pid == other.pid && token == other.token }
}

struct ClassicMenuSnapshot {
    let items: [MenuItemRef]
    var blocked: [CGRect] = []
    var unresolved: Set<pid_t> = []
    var unreadable: Set<Int> = []
    var unreadableIDs: [Int: String] = [:]
    var confirmedOwners: Set<pid_t> = []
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
            precondition(!bar.isDrawerSafe && system.divider?.length == 14 && catalogs.last == [1, 2, 3] && rows.last == [],
                         "Install a slim divider first")
            precondition(defaults.integer(forKey: "NSStatusItem Preferred Position Tuckbar.Section") == 341,
                         "Request placement just left of the pin")
            scan(narrow, visible)
            precondition(system.divider?.length == 14, "One settled reading cannot collapse the bar")
            scan(narrow, visible)
            precondition(system.divider?.length == 2880 && system.divider?.isEnabled == false)
            precondition(!bar.isDrawerSafe && bar.foldedCount == 0 && rows.last == [], "A request is not a verified fold")
        }

        requestFold()
        scan(closed, folded)
        clock.advance(3.5)
        precondition(bar.isDrawerSafe && bar.foldedCount == 1 && rows.last == [1] && system.divider?.length == 2880,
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
        precondition(bar.isDrawerSafe && system.divider == nil && bar.foldedCount == 0, "A blocked verification must time out")
        allowed = true
        bar.refresh()
        scan(open, visible)
        precondition(system.divider == nil && rows.last == [], "Do not mirror visible controls during retry backoff")

        requestFold()
        scan(closed.filter { $0 != pin }, folded)
        precondition(system.divider == nil && bar.foldedCount == 0 && rows.last == [],
                     "Release if a pinned slot disappears")
        requestFold()
        scan(narrow, visible)
        precondition(system.divider == nil && rows.last == [], "A refused expansion leaves originals visible")
        requestFold()
        system.divider?.isVisible = false
        scan(closed, folded)
        precondition(system.divider == nil && bar.foldedCount == 0 && rows.last == [],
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
        precondition(catalogs.last == [2, 3] && rows.last == [] && system.divider == nil,
                     "Only the unanswered owner keeps its previous button after another owner removes one")
        bar.start(pins: pins)
        scan(open, visible)
        scan([], ClassicMenuSnapshot(items: [items[1]], interrupted: true, complete: false,
                                     completeExceptForUnplacedItems: false))
        precondition(catalogs.last == [2, 1, 3] && rows.last == [] && system.divider == nil,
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
        var buttons = [Int]()
        let mirror = ClassicBar(mode: .mirror, tray: tray, defaults: defaults, canUpdate: { true },
                                publish: { _, row in rows.append(row.map(\.pid)); buttons = row.map(\.button) },
                                lostAccess: { preconditionFailure("Unexpected access loss") })
        mirror.start(pins: pins)
        scan(open, visible)
        mirror.adjustDivider()
        precondition(rows.count == beforeLoss + 1 && rows.last == [1, 3] && system.divider == nil,
                     "Row-only mode cannot install a divider, even manually")
        let sibling = MenuItemRef(pid: 1, frame: slot(1040), token: 1, identifier: "second")
        let siblings = ClassicMenuSnapshot(items: [items[0], sibling])
        let partial = ClassicMenuSnapshot(items: [items[0]], unresolved: [1], unreadable: [sibling.button],
                                          confirmedOwners: [1], complete: false, completeExceptForUnplacedItems: false)
        mirror.refresh()
        scan(open, siblings)
        precondition(rows.last == [1, 1])
        mirror.refresh()
        scan(open, partial)
        guard buttons == [0, 1], system.divider == nil else {
            print("FAIL: a partially unreadable app lost a previously verified sibling in the mirror row")
            exit(1)
        }
        mirror.refresh()
        scan(open, ClassicMenuSnapshot(items: [items[0]]))
        precondition(rows.last == [1], "An authoritative read must retire a removed button")
        mirror.refresh()
        scan(open, siblings)
        mirror.refresh()
        scan(open, ClassicMenuSnapshot(items: [MenuItemRef(pid: 1, frame: left, token: 2)],
                                       unresolved: [1], unreadable: [sibling.button], confirmedOwners: [1], complete: false,
                                       completeExceptForUnplacedItems: false))
        precondition(rows.last == [1], "A rebuilt button must never be mixed with old siblings")
        mirror.refresh()
        scan(open, siblings)
        mirror.refresh()
        scan(open, ClassicMenuSnapshot(items: [items[0]], unresolved: [3], complete: false,
                                       completeExceptForUnplacedItems: false))
        precondition(rows.last == [1], "A different process timing out must not preserve a removed button")
        // An empty usable group can still have a stable, fully observed list
        // of handles. Only the unreadable controls in that list may survive.
        @MainActor func checkMirror(_ snapshot: ClassicMenuSnapshot, expecting expected: [Int], _ reason: String) {
            mirror.refresh()
            scan(open, siblings)
            mirror.refresh()
            scan(open, snapshot)
            guard buttons == expected, system.divider == nil else {
                print("FAIL: \(reason), got \(buttons)")
                exit(1)
            }
        }
        var uncertain = ClassicMenuSnapshot(items: [], unresolved: [1], unreadable: [0],
                                            confirmedOwners: [1], complete: false, completeExceptForUnplacedItems: false)
        checkMirror(uncertain, expecting: [0], "A removed or hidden sibling must retire even if the other button timed out")
        uncertain.unreadable = [0, 1]
        checkMirror(uncertain, expecting: [0, 1], "An owner with two unreadable handles still retains both")
        uncertain.unreadableIDs = [1: "changed"]
        checkMirror(uncertain, expecting: [0], "A reused handle with a new identifier must retire")
        uncertain.unreadable = []
        checkMirror(uncertain, expecting: [], "Explicitly disabled controls must retire even with missing identifiers")
        checkMirror(ClassicMenuSnapshot(items: [], confirmedOwners: [1], interrupted: true, complete: false,
                                        completeExceptForUnplacedItems: false), expecting: [],
                    "An interruption after a confirmed empty owner must not resurrect its controls")
        checkMirror(ClassicMenuSnapshot(items: [], unanswered: [1]), expecting: [0, 1],
                    "An unanswered owner cannot establish which handles disappeared")
        checkMirror(ClassicMenuSnapshot(items: [], unresolved: [1], complete: false,
                                        completeExceptForUnplacedItems: false), expecting: [0, 1],
                    "Unverified child ownership must not be mistaken for an empty bar")
        let firstSlow = ClassicMenuSnapshot(items: [sibling], unresolved: [1], unreadable: [0],
                                            confirmedOwners: [1], complete: false, completeExceptForUnplacedItems: false)
        checkMirror(firstSlow, expecting: [0, 1], "The first sibling must keep its place across a timeout")
        mirror.stop()
        bar.start(pins: pins)
        scan([left, sibling.frame, anchor], siblings)
        bar.refresh()
        scan([left, sibling.frame, line, anchor], firstSlow)
        precondition(system.divider == nil && bar.placement == .incomplete && bar.foldedCount == 0,
                     "A retained button cannot authorize the divider")
        bar.stop()
        testCrowdedBar()
        testLifecycleChanges()
        print("Classic session checks passed with simulated status items and time.")
    }

    @MainActor static func testCrowdedBar() {
        enum Scenario: CaseIterable {
            case crowded, rightMismatch, staleOrigin, staleAX, growTray, unknownLeft, refused, missingTray, missingControl, interrupted
        }
        let clock = DispatchQueue.main, system = NSStatusBar.system
        func slot(_ x: CGFloat, _ width: CGFloat = 22) -> CGRect {
            CGRect(x: x, y: 0, width: width, height: 22)
        }
        // Three existing overflow buttons, then three visible ones. Only the
        // latter should count as newly folded. One has a wide status label.
        let parked = [CGRect.zero, slot(-4100), CGRect(x: -1, y: 899, width: 22, height: 22)]
        let visible = [slot(940), slot(980, 62), slot(1050)]
        let moved = visible.map { $0.offsetBy(dx: -4200, dy: 0) }
        let right = slot(1250), anchor = slot(1300), control = slot(1370, 70)
        let fixed = [slot(1110, 34), slot(1160, 60), right, anchor, control]
        let all: Set<pid_t> = [1, 2, 3, 4, 5, 6]

        @MainActor func run(_ scenario: Scenario) {
            let tray = NSStatusItem(right: anchor.maxX, length: anchor.width)
            var row: [pid_t] = []
            var originalsVisible = true
            let bar = ClassicBar(mode: .classic, tray: tray, defaults: UserDefaults(), canUpdate: { true },
                                 publish: { _, items in
                row = items.map(\.pid)
                precondition(row.count == Set(row).count, "No duplicate drawer entries")
                if originalsVisible {
                    precondition(Set(row).isSubset(of: [1, 2, 3]),
                                 "Never commit visible originals before fold: \(scenario)")
                    let expected: [pid_t] = scenario == .unknownLeft ? [2, 3] : [1, 2, 3]
                    precondition(row == expected,
                                 "Keep unambiguous overflow controls while originals are visible: \(scenario)")
                }
                precondition(!row.contains(7), "A right-hand owner must not become a hidden button")
            }, lostAccess: { preconditionFailure("Unexpected permission change") })
            defer { bar.stop() }
            bar.start(pins: MenuBarPins())
            var confirmedAt: TimeInterval?
            var sawLine = false, attempted = false, injected = false
            // Feed actual scheduled scans, independent of the precise settle
            // delays. The time limit only bounds a stalled state machine.
            for _ in 0..<250 {
                clock.advance(0.1)
                guard MenuAccess.pending != nil else { continue }
                let divider = system.divider
                let wide = (divider?.length ?? 0) > 100
                let settled = confirmedAt != nil && wide
                originalsVisible = !wide || scenario == .refused
                var frames = parked + (originalsVisible || scenario == .staleAX ? visible : moved)
                var windows = fixed + (originalsVisible ? visible : [])
                if let divider, !wide {
                    if scenario == .staleOrigin { divider.staleWideOrigin = true }
                    sawLine = true
                    windows.append(slot(divider.right - divider.length, divider.length))
                }
                // No CG spacer is returned, even when the independently
                // measured AppKit divider spans more than the whole screen.
                if scenario == .rightMismatch {
                    frames.append(settled ? right.offsetBy(dx: 15, dy: 0) : right)
                }
                if settled && scenario == .growTray {
                    tray.length = 52
                    divider?.right = 1060
                    windows = windows.map { rect in
                        if rect == anchor { return slot(1270, 52) }
                        return rect.minX < anchor.minX ? rect.offsetBy(dx: -30, dy: 0) : rect
                    }
                }
                if scenario == .unknownLeft { windows.append(slot(870)) }
                if settled && scenario == .missingTray { windows.removeAll { $0 == anchor } }
                if settled && scenario == .missingControl { windows.removeAll { $0 == control } }
                let interrupted = settled && scenario == .interrupted
                let owners = frames.enumerated().map {
                    // The owner can explicitly report a frameless extra as
                    // out of view. In the ambiguous case it reports nothing.
                    MenuItemRef(pid: pid_t($0.offset + 1), frame: $0.element,
                                visibleInExtrasBar: $0.offset == 0 && scenario != .unknownLeft ? false : nil)
                }
                MenuAccess.take()(ClassicMenuSnapshot(items: owners, interrupted: interrupted, complete: false,
                                                       completeExceptForUnplacedItems: !interrupted), windows)
                let expanded = (system.divider?.length ?? 0) > 100
                attempted = attempted || expanded
                if scenario == .unknownLeft {
                    precondition(!expanded && bar.foldedCount == 0, "An unowned left-hand slot blocks expansion")
                    continue
                }
                if scenario == .refused {
                    precondition(bar.foldedCount == 0, "A wide request alone cannot prove the originals moved")
                    if wide && !expanded { return }
                    continue
                }
                if bar.foldedCount > 0 {
                    precondition(wide && expanded && sawLine && bar.foldedCount == 3,
                                 "Count only the three newly folded controls: \(scenario)")
                    precondition(row.count == 6 && Set(row) == all, "Keep the three parked buttons exactly once")
                    if confirmedAt == nil { confirmedAt = clock.systemUptime }
                }
                if settled {
                    injected = true
                    if [.crowded, .staleOrigin, .staleAX, .growTray, .rightMismatch].contains(scenario) {
                        precondition(expanded && bar.foldedCount == 3, "Keep a verified fold across later scans: \(scenario)")
                        if let confirmedAt, clock.systemUptime - confirmedAt > 3.2 { return }
                    } else if !expanded && bar.foldedCount == 0 {
                        precondition(row == [1, 2, 3],
                                     "Release a failed fold without exposing duplicate originals: \(scenario)")
                        return
                    }
                }
            }
            if scenario == .unknownLeft {
                precondition(!attempted && Set(row) == [2, 3], "An unknown leading slot may own the missing frame")
                return
            }
            preconditionFailure("Crowded bar did not settle safely: \(scenario), expanded=\(attempted), rechecked=\(injected)")
        }
        for scenario in Scenario.allCases { run(scenario) }
    }

    @MainActor static func testLifecycleChanges() {
        let clock = DispatchQueue.main, system = NSStatusBar.system
        let tray = NSStatusItem(right: 1322, length: 22)
        let defaults = UserDefaults()
        var row = [Int]()
        let bar = ClassicBar(mode: .classic, tray: tray, defaults: defaults, canUpdate: { true },
                             publish: { _, items in row = items.map(\.token) },
                             lostAccess: { preconditionFailure("Unexpected access change") })
        func slot(_ x: CGFloat, _ width: CGFloat = 22) -> CGRect {
            CGRect(x: x, y: 0, width: width, height: 22)
        }
        let left = slot(1000), sibling = slot(960), anchor = slot(1300), line = slot(1076, 14)
        let suffix = [slot(1100), anchor]
        let a = MenuItemRef(pid: 1, frame: left), b = MenuItemRef(pid: 1, frame: sibling, token: 1)
        let hidden = MenuItemRef(pid: 1, frame: slot(-1880))
        let late = MenuItemRef(pid: 1, frame: slot(-1920), token: 1)
        let shown = MenuItemRef(pid: 1, frame: hidden.frame, visibleInExtrasBar: true)
        let missing = MenuItemRef(pid: 1, frame: .zero)
        let parked = MenuItemRef(pid: 3, frame: .zero, token: 3, visibleInExtrasBar: false)
        @MainActor func scan(_ items: [MenuItemRef], _ windows: [CGRect]) {
            for _ in 0..<250 {
                clock.advance(0.1)
                if MenuAccess.pending != nil { break }
            }
            MenuAccess.take()(ClassicMenuSnapshot(items: items), windows)
        }
        @MainActor func request() {
            bar.start(pins: MenuBarPins())
            scan([a], [left] + suffix)
            for _ in 0..<5 where system.divider?.length == 14 { scan([a], [left, line] + suffix) }
            precondition(!bar.isDrawerSafe && (system.divider?.length ?? 0) > 100)
        }

        request()
        scan([hidden], suffix)
        precondition(bar.diagnostic == "placement=verified matched=1 parked=0 hidden=1" && row == [0])
        scan([late, hidden], suffix)
        precondition(!bar.isDrawerSafe && system.divider == nil && row.isEmpty,
                     "Re-plan before claiming a late sibling of the same owner")
        scan([b, a], [sibling, left] + suffix)
        for _ in 0..<5 where system.divider?.length == 14 { scan([b, a], [sibling, left, line] + suffix) }
        scan([hidden, late], suffix)
        precondition(bar.isDrawerSafe && bar.foldedCount == 2 && row == [1, 0],
                     "Retain verified pre-fold order across a changed AX enumeration")

        bar.start(pins: MenuBarPins())
        scan([a, parked], [left] + suffix)
        scan([hidden, parked], [line] + suffix)
        precondition(bar.isDrawerSafe && system.divider == nil && row == [3],
                     "Removing a slim divider restores a newly displaced button")

        // The narrow divider can push the leftmost icon out and move its
        // neighbor into that same physical slot. The slot veto is temporary.
        @MainActor func displacedRequest() {
            bar.start(pins: MenuBarPins())
            scan([b, a], [sibling, left] + suffix)
            let shifted = MenuItemRef(pid: 1, frame: sibling)
            for _ in 0..<5 where system.divider?.length == 14 {
                scan([late, shifted], [sibling, line] + suffix)
                precondition(row.isEmpty, "Never present a displaced icon while its old slot is occupied")
            }
            precondition(!bar.isDrawerSafe && (system.divider?.length ?? 0) > 100)
        }
        displacedRequest()
        for _ in 0..<2 {
            scan([hidden, late], suffix)
            precondition(bar.placement == .verified && bar.foldedCount == 2 && row == [1, 0],
                         "Recover a displaced sibling only after the old slot clears")
        }
        displacedRequest()
        let stillVisible = MenuItemRef(pid: 1, frame: late.frame, token: 1, visibleInExtrasBar: true)
        scan([hidden, stillVisible], suffix)
        precondition(bar.placement == .unverified && system.divider == nil && row.isEmpty,
                     "Restore the divider if the displaced sibling still reports visibility")
        displacedRequest()
        scan([hidden], suffix)
        precondition(bar.placement == .unverified && system.divider == nil && row.isEmpty,
                     "Restore the divider if the displaced sibling disappears from the owner")

        for reported in [false, nil] as [Bool?] {
            bar.start(pins: MenuBarPins())
            scan([b, a], [sibling, left] + suffix)
            let shifted = MenuItemRef(pid: 1, frame: sibling)
            let unplaced = MenuItemRef(pid: 1, frame: .zero, token: 1, visibleInExtrasBar: reported)
            for _ in 0..<5 where system.divider?.length == 14 {
                scan([unplaced, shifted], [sibling, line] + suffix)
                precondition(row.isEmpty, "An occupied original slot vetoes a frameless duplicate")
            }
            scan([hidden, unplaced], suffix)
            if reported == false {
                precondition(bar.placement == .verified && row == [1, 0] && bar.foldedCount == 2,
                             "Keep the displaced sibling when the owner confirms it is out of view")
            } else {
                precondition(bar.placement == .unverified && system.divider == nil && row.isEmpty,
                             "An unverified displaced sibling cannot be stranded behind a divider")
            }
        }

        let right = MenuItemRef(pid: 2, frame: suffix[0], token: 2)
        let lostRight = MenuItemRef(pid: 2, frame: slot(-2020), token: 2, visibleInExtrasBar: false)
        let overlapping = MenuItemRef(pid: 3, frame: right.frame, token: 3)
        let shiftedRight = MenuItemRef(pid: 2, frame: right.frame.offsetBy(dx: 15, dy: 0), token: 2)
        let unmatched = MenuItemRef(pid: 2, frame: slot(1200), token: 2)
        let separate = MenuItemRef(pid: 3, frame: slot(1200), token: 3)
        for replacements in [[lostRight], [right, overlapping], [shiftedRight, overlapping], [unmatched]] {
            bar.start(pins: MenuBarPins())
            scan([a, right], [left] + suffix)
            for _ in 0..<5 where system.divider?.length == 14 { scan([a, right], [left, line] + suffix) }
            scan([hidden, right], suffix)
            precondition(bar.placement == .verified && row == [0])
            scan([hidden, right, separate], [separate.frame] + suffix)
            precondition(bar.placement == .verified && row == [0], "A separate right-hand slot is safe")
            scan([hidden] + replacements, suffix)
            precondition(bar.placement == .unverified && system.divider == nil && row.isEmpty,
                         "An absent or disputed right-hand owner cannot be replaced by its old rectangle")
        }

        request()
        var reassigned = hidden
        reassigned.identifier = "replacement"
        scan([reassigned], suffix)
        precondition(system.divider == nil && row.isEmpty && bar.foldedCount == 0,
                     "A stable AX handle with a changed identifier is a different button")

        var duplicateRisks = [String]()
        for (x, y) in [(-1440, 0), (1440, 0), (0, 900), (0, -900)] {
            let second = NSScreen(frame: CGRect(x: x, y: y, width: 1440, height: 900))
            NSScreen.screens = [NSScreen(), second]
            let remote = MenuItemRef(pid: 1, frame: left.offsetBy(dx: CGFloat(x), dy: -CGFloat(y)))
            bar.start(pins: MenuBarPins())
            scan([remote, parked], [remote.frame] + suffix)
            precondition(row == [3], "Only confirmed overflow belongs in the row across displays")
            request()
            scan([remote], [remote.frame] + suffix)
            precondition(bar.placement == .unverified && system.divider == nil && row.isEmpty,
                         "A target on a different menu bar is not hidden")
            request()
            scan([missing], [remote.frame] + suffix)
            if system.divider != nil || !row.isEmpty {
                duplicateRisks.append("frameless target with a new remote slot at (\(x), \(y))")
            }
            request()
            let confirmed = MenuItemRef(pid: 1, frame: .zero, visibleInExtrasBar: false)
            scan([confirmed], [remote.frame] + suffix)
            precondition(bar.placement == .verified && row == [0],
                         "An explicit hidden reading still distinguishes a newly arrived unrelated slot")
            bar.start(pins: MenuBarPins())
            let stable = [remote.frame] + suffix
            scan([a], [left] + stable)
            for _ in 0..<5 where system.divider?.length == 14 { scan([a], [left, line] + stable) }
            scan([missing], [slot(-1790, 2880)] + stable)
            precondition(bar.placement == .verified && row == [0],
                         "An unchanged second bar or a spacer that crosses it should not prevent folding")
        }
        NSScreen.screens = [NSScreen()]

        bar.start(pins: MenuBarPins())
        scan([a], [left] + suffix)
        for _ in 0..<3 {
            scan([missing], [left] + suffix)
            precondition(row.isEmpty, "A lost AX frame is not proof that a visible original moved")
        }
        for _ in 0..<3 {
            scan([hidden, late], [left] + suffix)
            precondition(row == [1], "Keep the original slot witness across stale offscreen frames")
        }
        scan([hidden, late], suffix)
        precondition(row == [0, 1], "Recover both overflow buttons when the original slot disappears")

        bar.start(pins: MenuBarPins())
        scan([shown, late], [left] + suffix)
        precondition(row == [1], "Explicit visibility outweighs an offscreen frame, even at startup")

        request()
        scan([shown], [slot(1140)] + suffix)
        precondition(bar.placement == .unverified && system.divider == nil && row.isEmpty,
                     "A button reported visible after expansion cannot enter the drawer")

        request()
        scan([hidden], suffix)
        let moved = MenuItemRef(pid: 1, frame: slot(1140))
        let other = MenuItemRef(pid: 4, frame: moved.frame, token: 4)
        scan([hidden, other], [other.frame] + suffix)
        precondition(bar.placement == .verified && row == [0], "Allow an independent new right-hand button")
        scan([moved, other], [moved.frame] + suffix)
        precondition(bar.placement == .unverified && system.divider == nil && row.isEmpty,
                     "Two owners claiming a new right slot cannot prove a target stayed hidden")

        request()
        scan([missing], [moved.frame] + suffix)
        if system.divider != nil || !row.isEmpty { duplicateRisks.append("new unidentified right slot") }
        request()
        scan([missing, other], [other.frame] + suffix)
        precondition(bar.placement == .verified && row == [0],
                     "An independently identified right slot cannot belong to a frameless target")

        // A previously unplaced button can also reappear while folded.
        bar.start(pins: MenuBarPins())
        let unplaced = MenuItemRef(pid: 1, frame: .zero, token: 1)
        scan([a, unplaced], [left, anchor])
        for _ in 0..<5 where system.divider?.length == 14 { scan([a, unplaced], [left, line, anchor]) }
        scan([hidden, unplaced], [anchor])
        precondition(bar.placement == .verified && row == [1, 0], "A fully accounted strip confirms overflow")
        scan([hidden, unplaced], [moved.frame, anchor])
        if row.contains(1) { duplicateRisks.append("frameless overflow beside a new unidentified right slot") }

        request()
        let layered = [moved.frame, moved.frame.offsetBy(dx: 1, dy: 0)]
        scan([moved], layered + suffix)
        if system.divider != nil || !row.isEmpty { duplicateRisks.append("two windows at a moved target") }
        bar.start(pins: MenuBarPins())
        scan([a], [left] + suffix)
        let disputed = [left, left.offsetBy(dx: 1, dy: 0)]
        for _ in 0..<2 { scan([hidden], disputed + suffix) }
        if !row.isEmpty { duplicateRisks.append("two windows at a previously occupied slot") }
        guard duplicateRisks.isEmpty else {
            print("FAIL: potential duplicate classic icons", duplicateRisks)
            exit(1)
        }

        bar.start(pins: MenuBarPins())
        scan([missing], [])
        precondition(bar.isDrawerSafe && row.isEmpty && bar.placement == .unavailable,
                     "No visible geometry cannot turn a missing frame into confirmed overflow")

        bar.start(pins: MenuBarPins())
        scan([missing], [left] + suffix)
        precondition(row.isEmpty && bar.placement == .blocked,
                     "A frameless button could be the unidentified leading slot")

        // The first window has an owner, but either of the next two can
        // belong to a frameless button. Do not assume they are Apple controls.
        let uncertain = MenuItemRef(pid: 4, frame: .zero, token: 4)
        let knownVisible = MenuItemRef(pid: 5, frame: .zero, token: 5, visibleInExtrasBar: true)
        let behind = [slot(1100), slot(1150), anchor]
        let withoutFrames = [uncertain, knownVisible, parked]
        bar.start(pins: MenuBarPins())
        scan([a] + withoutFrames, [left] + behind)
        precondition(row == [3] && !bar.isDrawerSafe, "Accept only the owner's confirmed overflow")
        for _ in 0..<5 where system.divider?.length == 14 {
            scan([a] + withoutFrames, [left, line] + behind)
            precondition(row == [3], "A slim divider must not admit ambiguous originals")
        }
        scan([hidden] + withoutFrames, behind)
        precondition(bar.placement == .verified && row == [3, 0],
                     "Keep unidentified right slots out of a verified drawer")
        scan([hidden, uncertain, knownVisible, MenuItemRef(pid: 3, frame: .zero, token: 3,
                                                           visibleInExtrasBar: true)], behind)
        precondition(row == [0], "Remove a parked item when its owner confirms visibility")

        bar.start(pins: MenuBarPins())
        scan([a] + withoutFrames, [left] + behind)
        scan([a] + withoutFrames, [left] + behind)
        precondition(bar.placement == .misplaced && row == [3],
                     "Do not mirror unknown originals when the divider never appears")
        bar.start(pins: MenuBarPins())
        scan([uncertain, knownVisible], [anchor])
        precondition(row == [4], "An explicitly visible owner takes precedence over missing window geometry")
        bar.start(pins: MenuBarPins())
        scan([a], [left] + suffix)
        scan([missing], [slot(820).offsetBy(dx: 0, dy: 970)])
        precondition(bar.placement == .unavailable && row.isEmpty, "An unrelated display cannot prove overflow")
        tray.length = 52
        scan([missing], [slot(930), slot(970), slot(1270, 52)])
        precondition(row.isEmpty, "Keep the prior witness after a tray resize and missing bar")
        tray.length = 22

        bar.start(pins: MenuBarPins())
        scan([a], [left] + suffix)
        scan([a], [left, line, anchor])
        precondition(bar.placement == .misplaced && system.divider == nil,
                     "The narrow divider may not discard a previously visible unowned control")

        request()
        clock.advance(0.5)
        let delayed = MenuAccess.take()
        clock.advance(3.0)
        precondition(bar.isDrawerSafe && system.divider == nil && bar.placement == .unverified)
        delayed(ClassicMenuSnapshot(items: [hidden]), suffix)
        precondition(row.isEmpty && system.divider == nil, "Ignore a late response after verification timed out")

        bar.start(pins: MenuBarPins())
        scan([a], [left] + suffix)
        let key = "NSStatusItem Preferred Position Tuckbar.Section"
        let initial = defaults.integer(forKey: key)
        system.divider?.right = 940
        scan([a], [left, slot(926, 14)] + suffix)
        precondition(bar.placement == .misplaced && system.divider == nil)
        scan([a], [left] + suffix)
        precondition(defaults.integer(forKey: key) < initial, "Move the next automatic hint right after a left miss")
        bar.stop()
    }
}
