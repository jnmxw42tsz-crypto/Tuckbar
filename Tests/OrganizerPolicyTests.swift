import AppKit

// Use synthetic snapshots and opaque image tokens. No running app, AX
// element, workspace, preferences, status item, or window is consulted.
struct MenuItemRef {
    let bundleID: String
    let name: String
    let detail: String
    let customGroup: Bool
    let icon = NSImage(size: NSSize(width: 16, height: 16))

    init(_ id: String, _ name: String, _ detail: String = "", group: Bool = false) {
        bundleID = id
        self.name = name
        self.detail = detail
        customGroup = group
    }
}

@MainActor
enum ItemPresentation {
    struct Row {
        let item: MenuItemRef
        let title: String
        let icon: NSImage
    }

    static func row(_ items: [MenuItemRef]) -> [Row] {
        items.map { Row(item: $0, title: $0.name + $0.detail, icon: $0.icon) }
    }

    static func displayName(for item: MenuItemRef) -> String { item.name }
    static func isCustomGroup(_ item: MenuItemRef) -> Bool { item.customGroup }
}

private var chinese = false
func L(_ english: String, _ simplified: String) -> String { chinese ? simplified : english }

@main
@MainActor
enum OrganizerPolicyTests {
    static func main() {
        for language in [false, true] {
            chinese = language
            testCatalog()
            testPlacement()
        }
        print("Organizer policy passed in English and Simplified Chinese.")
    }

    private static func entries(_ items: [MenuItemRef], extras: [MenuItemRef] = [], drawer: Set<String> = [],
                                pins: [String] = [], mode: BarMode = .hosted, native: Bool = false,
                                paused: Bool = false, unavailable: Set<String> = [],
                                awaiting: Set<String> = []) -> [IconOrganizer.Entry] {
        OrganizerPolicy.entries(catalog: items, extras: extras, inDrawer: drawer, pins: MenuBarPins(saved: pins),
                                mode: mode, native: native, paused: paused, unavailable: unavailable,
                                awaitingButtons: awaiting)
    }

    private static func testCatalog() {
        let first = MenuItemRef("example.reader", "Reader", " · 120 new")
        let second = MenuItemRef(first.bundleID, "Reader", " · 99+")
        let copy = MenuItemRef("example.other", "reader")
        let alpha = MenuItemRef("example.alpha", "  Alpha  ")
        let meter = MenuItemRef("com.bjango.istatmenus.status", "iStat Menus")
        let group = MenuItemRef("com.apple.menuextra.controlcenter-BentoBox-9", "Control Center group", group: true)
        let ignored = [MenuItemRef("local.tuckbar.MenuDrawer", "Tuckbar"),
                       MenuItemRef("com.surteesstudios.Bartender", "Bartender"),
                       MenuItemRef("com.apple.menuextra.clock", "Clock"),
                       MenuItemRef("", "Empty"), MenuItemRef("invalid id", "Spaces")]
        let apps = [first, second, copy, alpha, meter, meter] + ignored
        let result = entries(apps, extras: [group, group, ignored[2], MenuItemRef("extra.app", "Other")],
                             drawer: [first.bundleID, meter.bundleID, "missing.app"],
                             pins: [copy.bundleID, "missing.app"])
        precondition(result.count == 5 && result.first?.name == "Alpha")
        precondition(result.map(\.id) == [alpha.bundleID, group.bundleID, meter.bundleID, copy.bundleID, first.bundleID])
        let reader = result.first { $0.id == first.bundleID }!
        precondition(reader.icon === first.icon && reader.inDrawer && reader.movable)
        precondition(reader.name == "Reader · example.reader" && reader.note == nil)
        precondition(result[3].name == "reader · example.other" && !result[3].inDrawer && result[3].movable)
        for fixed in result[1...2] {
            precondition(!fixed.movable && fixed.note?.isEmpty == false)
        }
        precondition(!result[1].inDrawer && !result[2].inDrawer)
        // A hidden Control Center group has no usable button in either column.
        let hidden = entries(apps, extras: [group, group], drawer: [first.bundleID, group.bundleID],
                             pins: [copy.bundleID, "missing.app"])
        precondition(hidden.map(\.id) == result.map(\.id).filter { $0 != group.bundleID })
        precondition(hidden.filter(\.inDrawer).map(\.id) == [first.bundleID])
        for (native, paused) in [(true, false), (false, true), (true, true)] {
            let fixed = entries([meter], extras: [group, group], native: native, paused: paused)
            precondition(fixed.map(\.id) == [group.bundleID, meter.bundleID])
            precondition(fixed.allSatisfy { !$0.inDrawer && !$0.movable && $0.note != nil })
        }
        let mainMeter = MenuItemRef("com.bjango.istatmenus", "iStat Menus")
        let helperMeter = MenuItemRef("com.bjango.istatmenus.helper", "iStat Menus Helper")
        for catalog in [[meter, mainMeter, helperMeter], [helperMeter, mainMeter, meter], [mainMeter, meter]] {
            let rows = entries(catalog + [first], drawer: [first.bundleID])
            guard rows.filter({ BarPolicy.nativeMeter($0.id) }).map(\.id) == [meter.bundleID],
                  rows.count == 2, rows.filter(\.inDrawer).map(\.id) == [first.bundleID] else {
                print("FAIL: iStat main and helper processes produced multiple locked rows")
                exit(1)
            }
        }
        let fallback = entries([helperMeter, mainMeter], paused: true)
        precondition(fallback.count == 1 && fallback[0].id == mainMeter.bundleID &&
                     !fallback[0].movable && !fallback[0].inDrawer)
        precondition(entries([], drawer: [first.bundleID], pins: [copy.bundleID]).isEmpty)
        let nameless = MenuItemRef("test.empty", " \n ")
        precondition(entries([nameless]).first?.name == nameless.bundleID)
        let alias = MenuItemRef(first.bundleID.uppercased(), "Other")
        let conflicts = entries([first, alias], drawer: [first.bundleID])
        precondition(conflicts.count == 2 && conflicts.allSatisfy { !$0.movable && $0.note != nil })
        // A third app may have the same literal title as the disambiguated
        // label of one of two helpers sharing a parent name.
        let literal = MenuItemRef("example.literal", "Reader · example.reader")
        let colliding = entries([literal, first, copy], paused: true)
        guard Set(colliding.map { $0.name.lowercased() }).count == 3 else {
            print("FAIL: distinct apps still have identical organizer labels", colliding.map(\.name))
            exit(1)
        }
        precondition(entries([copy, first, literal], paused: true).map(\.name) == colliding.map(\.name))
        for item in [copy, first, literal] {
            precondition(colliding.first { $0.id == item.bundleID }?.originalName == item.name,
                         "A display suffix must not change the app's searchable name")
        }
    }

    private static func testPlacement() {
        let app = MenuItemRef("example.test", "Example")
        let id = app.bundleID
        let selected: Set<String> = [id]
        for mode in [BarMode.hosted, .mirror] {
            let pinned = entries([app], pins: [id], mode: mode)[0]
            let added = entries([app], drawer: selected, mode: mode)[0]
            precondition(!pinned.inDrawer && pinned.movable && added.inDrawer && added.movable)
            let pending = entries([app], drawer: selected, pins: [id], mode: mode)[0]
            precondition(pending.inDrawer && !pending.movable && pending.note != nil)
        }
        for native in [true, false] {
            let pending = entries([app], native: native, awaiting: selected)[0]
            precondition(!pending.inDrawer && !pending.movable &&
                         pending.note == L("Waiting for icons · ⌘R to retry", "图标尚未就绪 · ⌘R 重试"))
            let unverified = entries([app], native: native, unavailable: selected, awaiting: selected)[0]
            precondition(unverified.note == pending.note && !unverified.movable)
            let paused = entries([app], native: native, paused: true, awaiting: selected)[0]
            precondition(paused.inDrawer && paused.movable)
            let pinned = entries([app], pins: [id], native: native, awaiting: selected)[0]
            precondition(!pinned.inDrawer && pinned.movable)
        }
        let failedRelease = entries([app], drawer: selected, pins: [id], native: true)[0]
        precondition(failedRelease.inDrawer && failedRelease.movable)
        let absent = entries([app], pins: [id], unavailable: selected)[0]
        precondition(!absent.inDrawer && absent.movable && absent.note == L("No menu bar button detected", "未检测到顶栏按钮"))
        let native = entries([app], drawer: selected, native: true)[0]
        precondition(native.inDrawer && native.movable && native.note == nil)
        let held = entries([app], native: true)[0]
        precondition(!held.inDrawer && held.movable && held.note != nil)
        for pins in [[String](), [id]] {
            let locked = entries([app], pins: pins, native: true, unavailable: selected)[0]
            precondition(!locked.inDrawer && !locked.movable && locked.note == L("No separate macOS switch", "没有可单独操作的 macOS 开关"))
            let shared = entries([app], drawer: selected, pins: pins, native: true, unavailable: selected)[0]
            precondition(shared.inDrawer && !shared.movable && shared.note == locked.note)
            let paused = entries([app], pins: pins, native: true, paused: true)[0]
            precondition(paused.inDrawer == pins.isEmpty && paused.movable)
            precondition(paused.note == L("Applies when hiding resumes", "恢复隐藏后生效"))
        }
        let blocked = entries([app], mode: .classic)[0]
        precondition(!blocked.inDrawer && !blocked.movable && blocked.note != nil)
        let tucked = entries([app], drawer: selected, mode: .classic)[0]
        precondition(tucked.inDrawer && tucked.movable && tucked.note != nil)
        let visible = entries([app], pins: [id], mode: .classic)[0]
        precondition(!visible.inDrawer && visible.movable && visible.note == tucked.note)
        let mirrored = entries([app], drawer: selected, mode: .mirror)[0]
        precondition(mirrored.inDrawer && mirrored.movable && mirrored.note == L("Original stays in the menu bar", "原图标保留在菜单栏"))
        let unsupported = entries([app], drawer: selected, mode: .unavailable, paused: true)[0]
        precondition(!unsupported.inDrawer && !unsupported.movable && unsupported.note != nil)
    }
}
