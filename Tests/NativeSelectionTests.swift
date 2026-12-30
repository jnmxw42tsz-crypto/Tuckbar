import Foundation

struct MenuItemRef {
    let pid: pid_t
    let bundleID: String
}

// The candidate collector sees only these synthetic applications.
@MainActor
final class NSWorkspace {
    struct App {
        let processIdentifier: pid_t
        let bundleIdentifier: String?
        let bundleURL: URL?
        var isTerminated: Bool { false }
    }
    static let shared = NSWorkspace()
    var runningApplications = [App]()
}

@main
@MainActor
enum NativeSelectionTests {
    static func main() throws {
        typealias Owner = NativeSelection.Owner
        let main = Owner(id: "org.test.app", pid: 5, outer: "org.test.app")
        let helper = Owner(id: "org.test.helper", pid: 10, outer: "org.test.app")
        let other = Owner(id: "org.test.other", pid: 7, outer: "org.test.other")
        var count = 0
        func expect(_ list: [Owner], _ pins: Set<String>, _ expected: Set<String>) {
            let s = NativeSelection(evidence: list, pins: pins)
            precondition(s.desired == expected && Set(s.owners.keys) == expected)
            count += 1
        }
        expect([main, helper, other], [], [main.id, helper.id, other.id])
        expect([main, helper, other], [main.id.uppercased()], [other.id])
        expect([main, helper, other], [helper.id], [other.id])
        expect([helper, other], [main.id], [other.id])
        expect([main, main, other], [], [main.id, other.id])
        expect([main, Owner(id: main.id, pid: 13, outer: main.id), helper, other], [], [other.id])
        expect([main, Owner(id: main.id.uppercased(), pid: 5, outer: main.id), helper, other], [], [other.id])
        expect([main, Owner(id: helper.id, pid: 0, outer: main.id), other], [], [other.id])
        expect([Owner(id: "org.foo", pid: 2, outer: nil)], [], [])
        for id in ["com.apple.menuextra.controlcenter-BentoBox-1", "com.apple.menuextra.controlcenter-BentoBox-23",
                   "com.apple.menuextra.controlcenter-BentoBox-57", "com.apple.menuextra.controlcenter", "com.bjango.istatmenus.status",
                   "com.surteesstudios.Bartender", "local.tuckbar.MenuDrawer"] {
            expect([Owner(id: id, pid: 4, outer: id), other], [], [other.id])
        }
        count += try checkSharedHelper()
        print("Native selection passed \(count) checks.")
    }

    static func checkSharedHelper() throws -> Int {
        let files = FileManager.default
        // The production reader rejects every symlink, including /var.
        let physical = realpath(files.temporaryDirectory.path, nil)!
        defer { free(physical) }
        let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
            .appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            NSWorkspace.shared.runningApplications = []
            try? files.removeItem(at: root)
        }
        func app(_ id: String, _ pid: pid_t, _ path: String) throws -> NSWorkspace.App {
            let bundle = root.appendingPathComponent(path, isDirectory: true)
            let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
            try files.createDirectory(at: contents, withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            return .init(processIdentifier: pid, bundleIdentifier: id, bundleURL: bundle)
        }
        let main = "org.example.app", helper = "org.vendor.helper", other = "org.example.other"
        let parent = try app(main, 1, "Main.app")
        let first = try app(helper, 2, "Main.app/Contents/Helpers/Helper.app")
        let separate = try app(other, 3, "Other.app")
        let second = NSWorkspace.App(processIdentifier: 4, bundleIdentifier: helper, bundleURL: first.bundleURL)
        let items = [MenuItemRef(pid: 1, bundleID: main), MenuItemRef(pid: 2, bundleID: helper),
                     MenuItemRef(pid: 3, bundleID: other)]
        NSWorkspace.shared.runningApplications = [parent, first, separate]
        let unique = NativeSelection(items: items, pins: MenuBarPins())
        precondition(unique.owners == [main: main, helper: main, other: other])
        let incomplete = NativeSelection(items: items, pins: MenuBarPins(), awaitingButtons: [helper])
        NSWorkspace.shared.runningApplications.append(second)
        let duplicate = NativeSelection(items: items, pins: MenuBarPins())
        let pinned = NativeSelection(items: items, pins: MenuBarPins(saved: [helper]))
        // The system's stale app-wide switch may not list the helper yet.
        let rows: [[String: Any]] = [main, other].flatMap { id -> [[String: Any]] in
            let location = ["bundle": ["_0": id]]
            return [location, ["location": location, "menuItemLocations": [location], "isAllowed": true]]
        }
        let data = try PropertyListSerialization.data(fromPropertyList: rows, format: .binary, options: 0)
        // A saved pin still protects the parent before the helper publishes
        // its first slot. A pin alone cannot establish that relationship.
        let parentOnly = items.filter { $0.bundleID != helper }
        let saved = MenuBarPins(saved: [helper])
        NSWorkspace.shared.runningApplications = [parent, first, separate]
        let noSlot = NativeSelection(items: parentOnly, pins: saved)
        // A running helper can outlive its bundle during an in-place update.
        // A path inside the verified app may veto, but never grant, a hide.
        let updating = NSWorkspace.App(processIdentifier: 2, bundleIdentifier: helper,
                                      bundleURL: root.appendingPathComponent("Main.app/Contents/Helpers/Old.app"))
        NSWorkspace.shared.runningApplications = [parent, updating, separate]
        let updatingPin = NativeSelection(items: parentOnly, pins: saved)
        let updatingButton = NativeSelection(items: items, pins: MenuBarPins())
        let updatingPending = NativeSelection(items: parentOnly, pins: MenuBarPins(), awaitingButtons: [helper])
        NSWorkspace.shared.runningApplications = [parent, separate]
        let stopped = NativeSelection(items: parentOnly, pins: saved)
        let standalone = try app(helper, 5, "Standalone.app")
        NSWorkspace.shared.runningApplications.append(standalone)
        let unrelated = NativeSelection(items: parentOnly, pins: saved)
        for selection in [stopped, unrelated] {
            let plan = try NativeSwitches.plan(data: data, desired: selection.desired, owners: selection.owners,
                                               previous: [], held: [])
            precondition(plan.hidden == [main, other], "An absent or standalone helper blocked an unrelated switch")
        }
        let scenarios = [incomplete, duplicate, pinned, noSlot, updatingPin, updatingButton, updatingPending]
        let hidden = try scenarios.map {
            try NativeSwitches.plan(data: data, desired: $0.desired, owners: $0.owners,
                                    previous: [], held: []).hidden
        }
        guard scenarios.allSatisfy({ $0.owners == [other: other] }), hidden.allSatisfy({ $0 == [other] }) else {
            print("FAIL: incomplete, duplicate, pinned or updating helper permitted parent hide", hidden)
            exit(1)
        }
        // A helper-only switch is still scoped to the containing app.
        // A running copy without a button will not appear in the catalog.
        let copy = try app(main, 6, "Copy.app")
        let sibling = try app("org.vendor.sibling", 7, "Copy.app/Contents/Helpers/Sibling.app")
        let helperOnly = items.filter { $0.bundleID != main }
        let ownerLocation = ["bundle": ["_0": main]]
        let childLocation = ["bundle": ["_0": helper]]
        let otherLocation = ["bundle": ["_0": other]]
        let cases: [(String, [NSWorkspace.App], Bool)] = [
            ("no running parent", [], true),
            ("matching parent", [parent], true),
            ("two running parents", [parent, copy], false),
            ("different installation", [copy], false),
            ("helpers from different installations", [sibling], false)
        ]
        var failures = [String]()
        for (name, additional, safe) in cases {
            NSWorkspace.shared.runningApplications = [first, separate] + additional
            var visible = helperOnly, locations = [childLocation]
            if additional.contains(where: { $0.processIdentifier == sibling.processIdentifier }) {
                visible.append(MenuItemRef(pid: sibling.processIdentifier, bundleID: sibling.bundleIdentifier!))
                locations.append(["bundle": ["_0": sibling.bundleIdentifier!]])
            }
            let input: [[String: Any]] = [
                ownerLocation, ["location": ownerLocation, "menuItemLocations": locations, "isAllowed": true],
                otherLocation, ["location": otherLocation, "menuItemLocations": [otherLocation], "isAllowed": true]
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: input, format: .binary, options: 0)
            let selected = NativeSelection(items: visible, pins: MenuBarPins())
            let plan = try NativeSwitches.plan(data: data, desired: selected.desired, owners: selected.owners,
                                               previous: [], held: [])
            let expected: Set<String> = safe ? [other, helper] : [other]
            if selected.desired != expected || plan.hidden != expected { failures.append(name) }
        }
        guard failures.isEmpty else {
            print("FAIL: helper switch did not isolate parent installations", failures)
            exit(1)
        }
        return 3 + scenarios.count + cases.count
    }
}
