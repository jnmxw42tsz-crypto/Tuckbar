import Foundation

// Snapshot fields only. No app, accessibility handle, image or screen is needed.
struct MenuItemRef {
    let bundleID: String
    let identifier: String
    let name: String
    let detail = ""
    let pid: pid_t = 0
}

@main
@MainActor
enum ItemPresentationTests {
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
    }
}
