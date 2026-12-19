import Foundation

struct MenuItemRef {
    let pid: pid_t
    let bundleID: String
}
@main
enum NativeSelectionTests {
    static func main() {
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
        print("Native selection passed \(count) checks.")
    }
}
