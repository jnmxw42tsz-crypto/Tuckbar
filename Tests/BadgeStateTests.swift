import Foundation

/// Simulate discovery and delayed badge samples without querying running apps.
@main
enum BadgeStateTests {
    static func main() {
        let chat = BadgeState.weChat
        let qq = "com.tencent.qq"
        let ignored = ["com.openai.chat", "com.openai.codex", "example.status"]
        var state = BadgeState()
        var checks = 0
        func check(_ test: Bool, _ description: String) {
            precondition(test, description)
            checks += 1
        }

        var initial: [String: pid_t] = [chat: 11, qq: 12]
        for id in ignored { initial[id] = 13 }
        state.watch(initial)
        let original = state.owners
        check(original == [chat: 11, qq: 12], "Only messaging clients should be queried")
        state.receiveMenu("3", from: 11)
        check(state.values == [chat: "3"], "Use a verified menu count before Dock confirmation")
        state.receiveDock([qq: "7"], from: original)
        check(state.values == [chat: "3", qq: "7"], "An unrelated Dock badge cannot disable the menu")
        state.receiveDock([chat: "4", qq: "7"], from: original)
        check(state.usesWeChatDock && state.values[chat] == "4", "A real Dock count takes priority")

        // The old process can quit and its replacement be discovered in one scan.
        let relaunched: [String: pid_t] = [chat: 21, qq: 12]
        state.watch(relaunched)
        check(state.values == [qq: "7"] && !state.usesWeChatDock, "Clear only the replaced owner")
        state.receiveDock([chat: "4"], from: original)
        state.receiveMenu("3", from: 11)
        check(state.values == [qq: "7"] && !state.usesWeChatDock, "Reject old in-flight reads")
        state.receiveMenu("８", from: 21)
        state.receiveDock([qq: "7"], from: relaunched)
        check(state.values == [chat: "8", qq: "7"], "The new process can use its own menu preference")
        state.receiveDock([chat: "9", qq: "7"], from: relaunched)
        state.receiveDock([:], from: relaunched)
        state.receiveMenu("8", from: 21)
        check(state.values.isEmpty && state.usesWeChatDock, "Never revive a stale title after Dock clear or failure")

        state.watch([chat: 21])
        state.receiveMenu("8", from: 21)
        check(state.values.isEmpty && state.usesWeChatDock, "Keep Dock authority through unrelated app changes")
        state.receiveDock([chat: "10"], from: state.owners)
        check(state.values == [chat: "10"], "Recover on the next verified Dock read")
        state.watch([:])
        state.receiveDock([chat: "99"], from: [chat: 21])
        state.receiveMenu("7", from: 21)
        check(state.values.isEmpty && !state.usesWeChatDock, "No results after stopping")
        state.watch([chat: 22])
        for label in ["0", "0+", "●", "1/2", "99%", "active", "3 pending"] {
            state.receiveMenu(label, from: 22)
            var input = [chat: label, qq: "12"]
            for id in ignored { input[id] = "42" }
            state.receiveDock(input, from: state.owners)
            check(state.values.isEmpty && !state.usesWeChatDock, "Reject invalid and unwatched badges")
        }

        // Launch tokens are independent of PIDs. Pinning and pausing remove
        // owners temporarily, while the same WeChat process can remain alive.
        var scoped = LaunchBadgeState<Int>()
        scoped.watch(relaunched, weChatLaunch: 1)
        scoped.receiveDock([chat: "4", qq: "7"], from: relaunched)
        scoped.receiveDock([qq: "7"], from: relaunched)
        scoped.watch([qq: 12])
        scoped.receiveMenu("4", from: 21)
        scoped.receiveDock([chat: "4"], from: relaunched)
        check(scoped.values == [qq: "7"] && !scoped.usesWeChatDock, "Pinned WeChat cleared independently")
        scoped.watch(relaunched, weChatLaunch: 1)
        scoped.receiveDock([qq: "7"], from: relaunched)
        scoped.receiveMenu("4", from: 21)
        check(scoped.usesWeChatDock && scoped.values == [qq: "7"], "Unpin cannot revive a cleared title")
        scoped.receiveDock([chat: "8"], from: relaunched)
        scoped.watch([:])
        scoped.watch([:])
        check(scoped.values.isEmpty && scoped.weChatLaunch == nil, "Pause retained an active owner or count")
        scoped.watch(relaunched, weChatLaunch: 1)
        scoped.receiveMenu("8", from: 21)
        check(scoped.usesWeChatDock && scoped.values.isEmpty, "Resume remembers authority without keeping a count")
        scoped.receiveDock([chat: "3", qq: "7"], from: relaunched)
        check(scoped.values[chat] == "3", "Fresh Dock count accepted after resume")
        scoped.watch(relaunched, weChatLaunch: 2)
        check(!scoped.usesWeChatDock && scoped.values == [qq: "7"], "A recycled PID must clear only its old count")
        scoped.receiveMenu("6", from: 21)
        check(scoped.values[chat] == "6", "A new launch may use its own menu title")
        scoped.receiveDock([chat: "1"], from: relaunched)
        scoped.watch([:])
        scoped.watch(relaunched, weChatLaunch: 3)
        scoped.receiveMenu("5", from: 21)
        check(scoped.values[chat] == "5" && !scoped.usesWeChatDock, "Launch changed while pinned")
        scoped.receiveDock([chat: "1"], from: relaunched)
        scoped.watch([:])
        scoped.watch(relaunched)
        check(!scoped.usesWeChatDock && scoped.values.isEmpty, "A PID alone cannot restore historical authority")
        // PID reuse by one client cannot carry its number into another
        // launch or disturb a second client's authority.
        scoped.watch(relaunched, launches: [chat: 3, qq: 4])
        scoped.receiveDock([chat: "3", qq: "8"], from: relaunched)
        scoped.watch(relaunched, launches: [chat: 3, qq: 5])
        check(scoped.usesWeChatDock && scoped.values == [chat: "3"], "A new QQ launch inherited an old number")
        scoped.receiveDock([chat: "3", qq: "8"], from: relaunched)
        scoped.watch(relaunched, launches: [chat: 4, qq: 5])
        check(!scoped.usesWeChatDock && scoped.values == [qq: "8"], "A WeChat replacement affected QQ")
        print("Badge state passed \(checks) checks.")
    }
}
