import AppKit

// Compile with the production BadgeCenter and BadgeTotal. No NSApplication,
// status bar, running app, Dock tile or Accessibility request is involved.
@MainActor
final class TestButton: NSObject {
    @objc dynamic var effectiveAppearance = NSAppearance(named: .aqua)!
    var toolTip: String?
    private(set) var label = ""
    private(set) var writes = 0
    var image: TestMark? {
        didSet {
            writes += 1
            // AppKit can notify observers when the status image is replaced.
            // Bound the echo so a regression terminates even on the old code.
            if writes <= 12 { notifyAppearance() }
        }
    }
    func notifyAppearance() {
        willChangeValue(forKey: "effectiveAppearance")
        didChangeValue(forKey: "effectiveAppearance")
    }
    func setAccessibilityLabel(_ text: String) { label = text }
}

@MainActor
final class NSStatusItem {
    static let squareLength: CGFloat = -2
    var button: TestButton? = TestButton()
    var length = squareLength
}

struct TestMark {
    let badge: String?
    let dark: Bool
    var size: CGSize { CGSize(width: badge == nil ? 18 : 28, height: 18) }
}

@MainActor
enum TuckbarMark {
    static var draws = 0
    static func menuImage(badge: String?, dark: Bool) -> TestMark {
        draws += 1
        return TestMark(badge: badge, dark: dark)
    }
}

final class Drawer {
    var values = [String: String]()
    var widthChanges = [CGFloat]()
    func updateBadges(_ values: [String: String]) { self.values = values }
    func statusImageWidthChanged(by delta: CGFloat) { widthChanges.append(delta) }
}

struct NSRunningApplication: Equatable {
    let processIdentifier: pid_t
    let bundleIdentifier: String
    let generation: Int
    static var ended: Int?
    var isTerminated: Bool { generation == Self.ended }
}

struct MenuItemRef {
    let bundleID: String
    let pid: pid_t
    let identifier: String
    var generation = 1
    struct Origin { let application: NSRunningApplication }
    var classic: Origin? { nil }
    var originalOwner: NSRunningApplication? {
        NSRunningApplication(processIdentifier: pid, bundleIdentifier: bundleID, generation: generation)
    }
    func sameElement(as other: Self) -> Bool { pid == other.pid && identifier == other.identifier }
}

enum ItemPresentation {
    static func displayName(for item: MenuItemRef) -> String { item.identifier }
}

func L(_ english: String, _ chinese: String) -> String { english }

struct BadgeState {
    static let weChat = "com.tencent.xinWeChat"
    var weChatLaunch: NSRunningApplication? { launches[Self.weChat] }
    let usesWeChatDock = false
    var owners = [String: pid_t]()
    var values = [String: String]()
    var launches = [String: NSRunningApplication]()
    mutating func watchRunningApps(_ requested: [String: NSRunningApplication]) {
        values = values.filter { requested[$0.key] != nil && launches[$0.key] == requested[$0.key] }
        launches = requested
        owners = requested.mapValues(\.processIdentifier)
    }
    mutating func receiveDock(_ counts: [String: String], from source: [String: pid_t]) {
        precondition(source == owners)
        // A menu-only WeChat count survives a Dock update for a different app.
        let menu = values[Self.weChat]
        values = counts
        if counts[Self.weChat] == nil { values[Self.weChat] = menu }
    }
    mutating func receiveMenu(_ value: String?, from pid: pid_t) {
        precondition(owners[Self.weChat] == pid)
        values[Self.weChat] = value
    }
}

@MainActor
final class DockBadges {
    static weak var source: DockBadges?
    private let send: ([String: String], [String: pid_t]) -> Void
    private var owners = [String: pid_t]()
    init(onChange: @escaping ([String: String], [String: pid_t]) -> Void) { send = onChange }
    private(set) var watches = 0
    func watch(_ owners: [String: pid_t], launches: [String: NSRunningApplication]) {
        precondition(owners == launches.mapValues(\.processIdentifier))
        watches += 1
        self.owners = owners
        Self.source = self
    }
    func stop() { Self.source = nil }
    func publish(_ values: [String: String]) { send(values, owners) }
}

enum MenuItems {
    static func weChatBadge(_ item: MenuItemRef) -> String? { "7" }
}

@MainActor
enum MenuAccess {
    static var reply: (() -> Void)?
    static func read<T>(_ operation: @escaping () -> T, then completion: @escaping @MainActor (T) -> Void) {
        let result = operation()
        reply = { completion(result) }
    }
}

@main
enum AppearanceRegression {
    // KVO enqueues work on the main queue. Use FIFO boundaries, never sleeps.
    @MainActor static func drain() async {
        for _ in 0..<16 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    @MainActor static func main() async {
        let status = NSStatusItem(), drawer = Drawer()
        let button = status.button!
        let center = BadgeCenter(status: status, drawer: drawer)
        let first = "com.hnc.Discord", second = "com.tencent.qq"
        center.watch([MenuItemRef(bundleID: first, pid: 1, identifier: "Alpha"),
                      MenuItemRef(bundleID: second, pid: 2, identifier: "Beta")])
        let source = DockBadges.source!
        @MainActor func check(_ ok: Bool, _ reason: String) {
            guard ok else {
                print("Badge appearance failed. \(reason) (\(button.writes) image writes, \(TuckbarMark.draws) draws)")
                exit(1)
            }
        }
        @MainActor func verify(_ values: [String: String], _ total: String?, dark: Bool, _ text: String) {
            check(center.values == values && drawer.values == values, "Drawer values disagreed")
            check(button.image?.badge == total && button.image?.dark == dark, "Incorrect badge or contrast")
            check(button.label == text, "Stale accessible label: \(button.label)")
            check(button.toolTip == (values.isEmpty ? "Tuckbar · Click for hidden items" : text), "Stale tooltip")
        }
        let initial = [first: "2"], initialLabel = "Tuckbar · Alpha · 2 unread"
        source.publish(initial)
        await drain()
        check(button.writes == 1 && TuckbarMark.draws == 1, "An image write triggered another render")
        verify(initial, "2", dark: false, initialLabel)
        for _ in 0..<50 { button.notifyAppearance() }
        await drain()
        check(button.writes == 1 && TuckbarMark.draws == 1, "Identical notifications redrew the badge")
        // Preparing both display replicas within one main-queue turn must
        // not repaint when the settled contrast is the original one.
        button.effectiveAppearance = NSAppearance(named: .darkAqua)!
        button.effectiveAppearance = NSAppearance(named: .aqua)!
        await drain()
        check(button.writes == 1 && TuckbarMark.draws == 1, "A transient contrast change redrew the badge")
        button.effectiveAppearance = NSAppearance(named: .darkAqua)!
        await drain()
        verify(initial, "2", dark: true, initialLabel)
        check(button.writes == 2 && TuckbarMark.draws == 2, "A dark switch should redraw exactly once")
        button.effectiveAppearance = NSAppearance(named: .aqua)!
        await drain()
        verify(initial, "2", dark: false, initialLabel)
        check(button.writes == 3 && TuckbarMark.draws == 3, "A light switch should redraw exactly once")
        source.publish([first: "5"])
        await drain()
        verify([first: "5"], "5", dark: false, "Tuckbar · Alpha · 5 unread")
        // The total is unchanged, but the owner and spoken details have changed.
        source.publish([second: "5"])
        await drain()
        verify([second: "5"], "5", dark: false, "Tuckbar · Beta · 5 unread")
        button.notifyAppearance()
        source.publish([:])
        let cleared = button.writes
        button.effectiveAppearance = NSAppearance(named: .darkAqua)!
        await drain()
        verify([:], nil, dark: false, "Tuckbar")
        check(button.writes == cleared && status.length == NSStatusItem.squareLength, "Empty badge redrew")
        source.publish([second: "5"])
        await drain()
        verify([second: "5"], "5", dark: true, "Tuckbar · Beta · 5 unread")
        let widthChanges = drawer.widthChanges
        let next = TestButton()
        status.button = next
        center.restoreButton()
        await drain()
        check(next.image?.badge == "5" && next.image?.dark == false && next.writes == 1,
              "The replacement button should immediately show the existing count")
        check(next.label == "Tuckbar · Beta · 5 unread" && next.toolTip == next.label,
              "Replacement button lost its spoken description")
        next.effectiveAppearance = NSAppearance(named: .darkAqua)!
        await drain()
        check(next.writes == 2 && next.image?.dark == true, "Replacement lost its appearance observer")
        next.image = nil
        center.restoreButton()
        await drain()
        check(next.image?.badge == "5" && next.writes == 4 && drawer.widthChanges == widthChanges,
              "Restoring an unchanged count must not shift the tray exclusion region")
        // A replacement can have the same PID, identifier and number as
        // the old process. Its first valid reading must still be independent.
        source.publish([first: "2", second: "5"])
        let before = source.watches
        center.watch([MenuItemRef(bundleID: first, pid: 1, identifier: "Alpha"),
                      MenuItemRef(bundleID: second, pid: 2, identifier: "Beta", generation: 2)])
        check(source.watches == before + 1, "Recycled PID kept polling the old launch")
        check(center.values == [first: "2"] && drawer.values == center.values,
              "The new launch inherited a stale count from a recycled PID")
        source.publish([first: "2", second: "5"])
        check(center.values == [first: "2", second: "5"], "The replacement cannot publish its own count")
        // A process may quit between a successful read and delivery to the main queue.
        NSRunningApplication.ended = 2
        source.publish([first: "2", second: "9"])
        let lateDock = center.values
        center.watch([MenuItemRef(bundleID: BadgeState.weChat, pid: 3, identifier: "Chat", generation: 3)])
        guard let reply = MenuAccess.reply else { preconditionFailure("Missing simulated WeChat read") }
        NSRunningApplication.ended = 3
        reply()
        MenuAccess.reply = nil
        check(lateDock == [first: "2"] && center.values.isEmpty,
              "Exited owners published delayed counts: Dock \(lateDock[second] ?? "-"), WeChat \(center.values[BadgeState.weChat] ?? "-")")
        // One source can publish while a cached value from the other
        // source still refers to a launch that has just ended.
        for ended in [4, 5] {
            center.stop()
            NSRunningApplication.ended = nil
            center.watch([MenuItemRef(bundleID: BadgeState.weChat, pid: 3, identifier: "Chat", generation: 4),
                          MenuItemRef(bundleID: second, pid: 2, identifier: "Beta", generation: 5)])
            guard let menu = MenuAccess.reply else { preconditionFailure("Missing mixed-source read") }
            MenuAccess.reply = nil
            if ended == 4 {
                menu()
                check(center.values == [BadgeState.weChat: "7"], "Missing initial menu count")
                NSRunningApplication.ended = ended
                source.publish([second: "2"])
            } else {
                source.publish([second: "2"])
                check(center.values == [second: "2"], "Missing initial Dock count")
                NSRunningApplication.ended = ended
                menu()
            }
            let live = ended == 4 ? [second: "2"] : [BadgeState.weChat: "7"]
            let detail = ended == 4 ? "Beta · 2 unread" : "Chat · 7 unread"
            check(center.values == live && drawer.values == live && next.image?.badge == live.values.first &&
                  next.label == "Tuckbar · \(detail)" && next.toolTip == next.label,
                  "Generation \(ended) survived the other source's update: \(center.values)")
        }
        // An appearance event or a replacement button can redraw before
        // the next menu or Dock reading arrives.
        var staleRedraws = [String]()
        for trigger in ["restore", "contrast"] {
            center.stop()
            NSRunningApplication.ended = nil
            center.watch([MenuItemRef(bundleID: second, pid: 2, identifier: "Beta", generation: 6)])
            source.publish([second: "2"])
            await drain()
            check(next.image?.badge == "2", "Expected a badge before \(trigger)")
            NSRunningApplication.ended = 6
            if trigger == "restore" { center.restoreButton() }
            else { next.effectiveAppearance = NSAppearance(named: .aqua)! }
            await drain()
            if !center.values.isEmpty || !drawer.values.isEmpty || next.image?.badge != nil ||
                next.label != "Tuckbar" || next.toolTip != "Tuckbar · Click for hidden items" {
                staleRedraws.append(trigger)
            }
        }
        check(staleRedraws.isEmpty, "Redrew an exited owner during \(staleRedraws)")
        center.stop()
        await drain()
        check(center.values.isEmpty && drawer.values.isEmpty && next.label == "Tuckbar" &&
              next.image?.badge == nil && status.length == NSStatusItem.squareLength,
              "Clear after reattachment failed")
        print("Badge appearance passed. Contrasts, replacement, clearing, PID reuse and delayed replies.")
    }
}
