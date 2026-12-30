import AppKit
import UniformTypeIdentifiers

// Process identities and icons are synthetic. No workspace, installed app,
// accessibility handle, window or screen is consulted.
struct MenuItemRef {
    let bundleID: String
    let identifier: String
    let name: String
    let detail = ""
    var pid: pid_t = 0
}

final class NSRunningApplication: NSObject {
    static var generation = 1
    static var available = true
    static var picture: NSImage?
    static var reads = 0
    let bundleIdentifier = "test.reader"
    let bundleURL: URL? = nil
    let pid: pid_t
    private let launch = generation
    var isTerminated: Bool { launch != Self.generation }
    var icon: NSImage? { Self.reads += 1; return Self.picture }
    init?(processIdentifier: pid_t) {
        guard Self.available else { return nil }
        pid = processIdentifier
    }
    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? NSRunningApplication else { return false }
        return launch == other.launch && pid == other.pid
    }
    override var hash: Int { launch * 10 + Int(pid) }
}

@MainActor
struct NSWorkspace {
    static let shared = Self()
    func icon(for type: UTType) -> NSImage { NSImage(systemSymbolName: "folder", accessibilityDescription: nil)! }
    func icon(forFile path: String) -> NSImage { preconditionFailure("Unexpected filesystem lookup") }
}

@main
@MainActor
enum ItemPresentationTests {
    static func checkIconRecovery() {
        let item = MenuItemRef(bundleID: "test.reader", identifier: "one", name: "Reader", pid: 7)
        let sibling = MenuItemRef(bundleID: "test.reader", identifier: "two", name: "Reader", pid: 7)
        let first = NSImage(systemSymbolName: "book", accessibilityDescription: nil)!
        let second = NSImage(systemSymbolName: "star", accessibilityDescription: nil)!
        var failures: [String] = []
        func check(_ ok: Bool, _ message: String) { if !ok { failures.append(message) } }
        for initial in [nil, NSWorkspace.shared.icon(for: .applicationBundle)] {
            NSRunningApplication.generation += 1
            NSRunningApplication.picture = initial
            let empty = ItemPresentation.row([item])[0]
            check(!empty.isApplicationIcon, "An unavailable icon became a verified app icon")
            // The app may finish launching after its first menu button.
            NSRunningApplication.picture = first
            let ready = ItemPresentation.row([item, sibling])
            check(ready.allSatisfy { $0.icon === first && $0.isApplicationIcon },
                  "A placeholder survived the app publishing its own icon")
            let reads = NSRunningApplication.reads
            _ = ItemPresentation.row([sibling, item])
            check(NSRunningApplication.reads == reads, "Valid artwork stopped using the cache")
            NSRunningApplication.available = false
            check(!ItemPresentation.row([item])[0].isApplicationIcon, "An unverified PID showed cached artwork")
            NSRunningApplication.available = true
            check(ItemPresentation.row([item])[0].icon === first, "A missed PID lookup blocked recovery")
            NSRunningApplication.generation += 1
            NSRunningApplication.picture = second
            check(ItemPresentation.row([item])[0].icon === second, "PID reuse retained the earlier launch's artwork")
        }
        for failure in failures { print("FAIL", failure) }
        if !failures.isEmpty { exit(1) }
        print("Icon recovery passed for absent and generic icons, siblings, PID lookup and relaunch.")
    }

    static func main() {
        let prefix = "com.apple.menuextra.controlcenter"
        let group = prefix + "-BentoBox-57"
        let circles = "2x2 网格中的四个圆圈"
        func info(_ id: String, _ label: String, identifier: String? = nil) -> (name: String, symbol: String) {
            let item = MenuItemRef(bundleID: id, identifier: identifier ?? id, name: label)
            return ItemPresentation.systemInfo(for: item)
        }
        let expected = L("Control Center group (four circles)", "控制中心分组（四个圆圈）")
        for label in [circles, "2×2 网格中的四个圆圈", "2x2网格中的四个圆圈",
                      "2×2网格中的四个圆圈", "Four circles in a 2x2 grid",
                      "Four circles in a 2 by 2 grid", " circle.grid.2x2 "] {
            for id in [group, prefix + "-BentoBox-1", prefix + "-BentoBox-23"] {
                precondition(info(id, label) == (expected, "circle.grid.2x2"))
            }
            precondition(info(group, label, identifier: prefix).symbol == "switch.2")
        }
        let generic = L("Control Center group", "控制中心分组")
        for label in ["", group, "controlcenter-BentoBox-57", "BentoBox-57", "com.apple.menuextra.test"] {
            precondition(info(group, label) == (generic, "switch.2"))
        }
        precondition(info(group, "Star") == (generic + " · Star", "switch.2"))
        precondition(info(group, "2x2网格中的四个圆圈（其他）").symbol == "switch.2")
        precondition(info(prefix, circles) == (L("Control Center", "控制中心"), "switch.2"))
        for suffix in ["-other", "-BentoBox-", "-BentoBox-0", "-BentoBox-057", "-BentoBox--57", "-BentoBox-57-extra"] {
            precondition(info(prefix + suffix, circles).symbol == "switch.2")
        }
        print("Control Center group presentation passed (\(expected))")
        checkIconRecovery()
    }
}
