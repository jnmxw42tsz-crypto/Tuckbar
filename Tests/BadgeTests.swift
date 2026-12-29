import Foundation

@main
enum BadgeTests {
    static func main() {
        let weChat = "com.tencent.xinWeChat"
        let ignored = ["com.openai.codex", "com.openai.chat", "com.bjango.istatmenus.status", "example.background"]
        var checks = 0
        func check(_ test: Bool, _ message: String) {
            precondition(test, message)
            checks += 1
        }
        check(BarPolicy.nativeMeter("com.bjango.istatmenus.status"), "Leave iStat readings in place")
        check(!BarPolicy.nativeMeter("com.bjango.istatmenus-simulated"), "Respect the app namespace")
        for label in ["•", "🔴", "●", "", "0", "0+", "00", "1/2", "-1", "25%", "3 pending", "active", "2 min"] {
            check(DockBadges.normalize(label) == nil, "Activity is not an unread number")
            check(BadgeTotal.display([weChat: label]) == nil, "No red indicators for invalid labels")
        }
        for i in 1...250 {
            let supplied = String(i)
            let expected = i > 99 ? "99+" : supplied
            check(DockBadges.normalize(supplied) == expected, "Normalize real counts")
            check(BadgeTotal.display([weChat: supplied]) == expected, "Summarize real counts")
            for id in ignored {
                check(BadgeTotal.display([id: supplied]) == nil, "Do not assign a badge to an unrelated app")
                check(BadgeTotal.counts([id: supplied, weChat: "9"]) == [weChat: "9"], "Keep counts with the right app")
            }
        }
        check(BadgeTotal.display([weChat: "7", "com.tencent.qq": "23"]) == "30", "One total for messaging apps")
        check(BadgeTotal.display([weChat: "90", "com.tencent.qq": "23"]) == "99+", "Cap large totals")
        check(BadgeTotal.display([:]) == nil, "Clear the last count")
        check(DockBadges.normalize("９９＋") == "99+", "Full-width counts")
        for (title, status, expected) in [
            ("7", nil, "7"), (nil, "7", "7"), ("", "7", "7"),
            ("WeChat", " ７ ", "7"), ("微信", "８＋", "8+"), ("７", "7", "7"),
            ("120", "１２０", "99+"), ("7", "0", nil), ("０", "7", nil),
            ("7", "8", nil), ("7", "7+", nil), ("120", "125", nil),
            ("7 unread", "7", nil), ("7", "●", nil), ("syncing", "7", nil),
            ("微信", "7%", nil), ("0", nil, nil), (nil, nil, nil)
        ] as [(String?, String?, String?)] {
            check(DockBadges.weChatCount(title: title, status: status) == expected,
                  "A native status count needs an absent, neutral or agreeing title")
        }
        check(DockBadges.statusText(NSNumber(value: 7)) == "7", "Allow a numeric AXStatusLabel")
        check(DockBadges.statusText(NSNumber(value: true)) == nil, "A Boolean is not one message")
        check(DockBadges.statusText(NSNull()) == nil, "A null field is not a label")
        print("Badge and iStat policy passed \(checks) checks.")
    }
}
