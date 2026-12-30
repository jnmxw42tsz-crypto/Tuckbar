import Foundation

@main
enum ProbeTests {
    static func main() {
        var moved = MenuBarPins()
        let warp = "com.cloudflare.1dot1dot1dot1.macos"
        let cockpit = "com.jlcodes.cockpit-tools"
        precondition(BarPolicy.needsVisibleAnchor(warp) && BarPolicy.needsVisibleAnchor(cockpit))
        precondition(!BarPolicy.needsVisibleAnchor(warp + ".fake") && !BarPolicy.needsVisibleAnchor("com.openai.chat"))
        precondition(moved.setInDrawer(false, id: warp) && !moved.setInDrawer(false, id: warp))
        precondition(moved.keepsVisible(warp) && !moved.keepsVisible(cockpit))
        moved = MenuBarPins(saved: moved.saved)
        precondition(moved.keepsVisible(warp) && moved.setInDrawer(true, id: warp))
        precondition(!moved.setInDrawer(true, id: warp) && moved.saved.isEmpty)
        precondition(!moved.setInDrawer(false, id: "com.apple.menuextra.controlcenter-BentoBox-1"))
        precondition(!moved.setInDrawer(false, id: "com.bjango.istatmenus.status"))
        var checks = 0
        func check(_ ok: Bool, _ why: String) {
            precondition(ok, why)
            checks += 1
        }
        let portable = URL(fileURLWithPath: "/Volumes/External/Tools/Widget.app")
        let installed = URL(fileURLWithPath: "/Applications/Installed.app")
        let meter = URL(fileURLWithPath: "/Library/Application Support/iStat Menus 6/iStat Menus Status.app")
        var probes = PendingMenuProbes()
        for id in ["com.bjango.istatmenus", "com.bjango.istatmenus.status", "COM.BJANGO.ISTATMENUS.Status",
                   "com.bjango.istatmenus.sensors", "com.apple.MenuBarAgent", "local.tuckbar.MenuDrawer",
                   "com.surteesstudios.Bartender", ""] {
            probes.add(pid: 42, bundleID: id, url: meter)
            check(probes.nextDeadline == nil, "No automatic checks for native or excluded owners")
        }
        for url in [URL(fileURLWithPath: "/System/Applications/Example.app"),
                    URL(fileURLWithPath: "/Applications/../System/Applications/Example.app"),
                    URL(fileURLWithPath: "/tmp/helper.xpc"), URL(string: "https://example.org/item.app")!] {
            probes.add(pid: 20, bundleID: "example.app", url: url)
            check(probes.nextDeadline == nil, "Only local non-system applications need this fallback")
        }
        probes.add(pid: 2, bundleID: "two", url: portable, at: 100)
        probes.add(pid: 3, bundleID: "three", url: installed, at: 100)
        let first = probes.ready(at: 100)
        check(first.map(\.pid) == [2, 3] && first.map(\.bundleID) == ["two", "three"],
              "Probe installed and portable apps using their original process and bundle")
        check(first[0].readBudget(remaining: 0.45) == 0.24 && first[1].readBudget(remaining: 0.20) == nil,
              "Do not spend a launch attempt on an already exhausted scan")
        probes.add(pid: 4, bundleID: "four", url: portable, at: 101)
        probes.discovered(pid: 2, bundleID: "two")
        probes.completed(first, at: 101)
        check(probes.ready(at: 101).map(\.pid) == [4] && !probes.contains(2), "Keep later arrivals pending")
        probes.completed(probes.ready(at: 101), at: 101)
        check(probes.ready(at: 102.9).isEmpty && probes.nextDeadline == 103, "No immediate retry loop")
        probes.retain([2, 3])
        check(!probes.contains(4), "Drop exited processes before retry")
        for due: Double in [103, 107, 112, 118] {
            probes.add(pid: 3, bundleID: "three", url: installed, at: due - 0.25)
            check(probes.nextDeadline == due && probes.ready(at: due - 0.1).isEmpty,
                  "A duplicate launch or unrelated scan cannot consume a scheduled retry")
            let batch = probes.ready(at: due)
            check(batch.map(\.pid) == [3], "Recheck the delayed installed app on schedule")
            check(batch[0].readBudget(remaining: 0.45) == 0.40 &&
                  batch[0].readBudget(remaining: 0.18) == nil,
                  "Give a retry its own turn when a slow neighbor consumed the shared deadline")
            probes.completed(batch, at: due + 0.1)
        }
        check(probes.nextDeadline == nil, "Each launch uses at most five reads")
        probes.add(pid: 8, bundleID: "old", url: portable, at: 120)
        let older = probes.ready(at: 120)
        probes.retain([])
        probes.add(pid: 8, bundleID: "new", url: portable, at: 121)
        probes.discovered(pid: 8, bundleID: "old")
        probes.completed(older, at: 121)
        check(probes.ready(at: 121).map(\.bundleID) == ["new"], "An old result cannot retire a recycled PID")
        probes.completed(probes.ready(at: 121), at: 131)
        check(probes.nextDeadline == 133, "Skip stale windows after a slow read")
        probes.discovered(pid: 8, bundleID: "new")
        check(probes.nextDeadline == nil, "Host discovery cancels future checks immediately")

        for pid: pid_t in [18, 17, 16, 15, 14, 13] {
            probes.add(pid: pid, bundleID: "app.\(pid)", url: portable, at: 200 + Double(18 - pid) / 10)
        }
        let burst = probes.ready(at: 201)
        check(burst.map(\.pid) == [18, 17, 16, 15], "Limit each scan and prioritize the oldest due launches")
        probes.completed(Array(burst.prefix(2)), at: 201)
        probes.add(pid: 1, bundleID: "new", url: installed, at: 201)
        check(probes.ready(at: 201).map(\.pid) == [16, 15, 14, 13],
              "Keep unserved owners first after a slow batch and another launch")
        probes.completed(probes.ready(at: 201), at: 201)
        probes.completed(probes.ready(at: 201), at: 201)
        probes.add(pid: 2, bundleID: "newer", url: installed, at: 203)
        check(probes.ready(at: 203).map(\.pid) == [18, 2], "The older request wins when deadlines coincide")
        probes.retain([18])
        probes.completed(probes.ready(at: 203), at: 225)
        check(probes.nextDeadline == nil, "Long pauses must not cause catch-up bursts")

        // One timer covers every confirmed owner, even if a filtered host
        // never announces that another button has appeared.
        var sweep = MenuOwnerSweep()
        var hidden = Dictionary(uniqueKeysWithValues: (1...11).map { (pid_t($0), "app.\($0)") })
        var seen = Set<pid_t>()
        for _ in 0..<3 {
            let batch = sweep.next(hidden)
            check(batch.count == 4, "Each poll has a fixed bound")
            seen.formUnion(batch.keys)
        }
        check(seen == Set(hidden.keys), "Every concealed owner gets a turn")
        hidden[82] = "new"
        check(sweep.next(hidden)[82] == "new", "A newly hidden app gets an early check for delayed siblings")
        var visited = Set<pid_t>()
        for id in 90...100 {
            hidden[pid_t(id)] = "arriving.\(id)"
            visited.formUnion(sweep.next(hidden).keys)
        }
        check(visited.isSuperset(of: seen), "Repeated new launches cannot starve older owners")
        hidden.removeValue(forKey: 2)
        hidden[3] = "replacement"
        for _ in 0..<3 {
            let batch = sweep.next(hidden)
            check(batch[2] == nil && batch.allSatisfy { hidden[$0.key] == $0.value },
                  "Use only the current process and bundle after a relaunch")
        }
        check(sweep.next([:]).isEmpty, "No checks remain after the last owner exits")
        check(sweep.next([82: "new"]) == [82: "new"], "Discover a later owner after an empty bar")

        var visibleSweep = MenuOwnerSweep()
        let firstBatch = visibleSweep.next(hidden)
        let agreeing = visibleSweep.next(hidden, confirming: Set(firstBatch.keys))
        check(agreeing == firstBatch, "A full batch awaiting confirmation gets two consecutive reads")
        let rotating = visibleSweep.next(hidden)
        check(rotating.count == 4 && Set(rotating.keys).isDisjoint(with: agreeing.keys),
              "Resume rotating after confirming the first batch")
        let onePending = rotating.keys.sorted().first!
        let priority = visibleSweep.next(hidden, confirming: [onePending, 9999])
        check(priority.count == 4 && priority[onePending] == hidden[onePending] && priority[9999] == nil,
              "Keep one pending confirmation, ignore exits and rotate the remaining capacity")

        let own = "local.tuckbar.MenuDrawer"
        let app = "com.example.widgets"
        let weChat = "com.tencent.xinWeChat"
        let pinned = MenuBarPins(saved: [app])
        let verified: [pid_t: String] = [21: app]
        let launched: [pid_t: String] = [21: app, 22: app, 23: weChat]
        let possible = pinned.missingSlots(for: verified, running: launched, slots: [23: 1], live: true)
        check(possible == verified, "A fresh pinned extra with no host slot is eligible for confirmation")
        check(pinned.missingSlots(for: possible, running: launched, slots: [:], live: true) == verified,
              "An independent second complete snapshot confirms missing slots")
        for slots: [pid_t: Int] in [[21: 1], [22: 2]] {
            check(pinned.missingSlots(for: possible, running: launched, slots: slots, live: true).isEmpty,
                  "A native slot in either process clears the warning for the whole bundle")
        }
        check(pinned.missingSlots(for: possible, running: launched, slots: [:], live: false).isEmpty,
              "An incomplete second reading proves nothing")
        check(pinned.missingSlots(for: [:], running: launched, slots: [:], live: true).isEmpty,
              "A saved preference without a fresh owner extra cannot trigger a warning")
        for current: [pid_t: String] in [[:], [21: weChat], [22: app]] {
            check(pinned.missingSlots(for: possible, running: current, slots: [:], live: true).isEmpty,
                  "Exit, PID reuse and relaunch invalidate the first reading")
        }
        check(MenuBarPins().missingSlots(for: possible, running: launched, slots: [:], live: true).isEmpty,
              "Unpinning cancels an outstanding confirmation")

        // Startup and edits made while paused share the bounded launch path.
        var recovery = PendingMenuProbes()
        let apps: [(pid_t, String, URL)] = [(21, app, installed), (22, app, portable), (23, weChat, installed)]
        recovery.notePins(pinned)
        recovery.recover(apps, skipping: [22], at: 400)
        check(recovery.ready(at: 400).map(\.pid) == [21] && recovery.pendingPins.isEmpty,
              "A restored pin checks only a running owner missing from the catalog")
        recovery.discovered(pid: 21, bundleID: app)
        recovery.notePins(MenuBarPins(), replacing: pinned)
        check(recovery.pendingPins == [app] && recovery.ready(at: 500).isEmpty,
              "Paused edits defer all probes until the next active scan")
        recovery.recover(apps, skipping: [], at: 500)
        check(recovery.ready(at: 500).map(\.pid) == [21, 22], "Unpinning recovers every matching owner")
        recovery.completed(recovery.ready(at: 500), at: 501)
        recovery.recover(apps, skipping: [], at: 502)
        check(recovery.nextDeadline == 503, "A later scan cannot restart recovery or exhaust the retry budget")
        recovery.retain([])
        let group = MenuBarPins(saved: [app] + Array(MenuBarPins.liveApps))
        recovery.notePins(pinned, replacing: group)
        recovery.recover(apps, skipping: [], at: 510)
        check(recovery.ready(at: 510).map(\.pid) == [23],
              "Removing the chat shortcut recovers running chat apps and leaves unrelated pins alone")
        recovery.retain([])
        check(recovery.nextDeadline == nil && recovery.pendingPins.isEmpty, "Exit cancels pin recovery")
        let running: Set<String> = [own, app, weChat, "com.apple.MenuBarAgent", "com.bjango.istatmenus.status"]
        var pins = MenuBarPins()
        check(pins.saved.isEmpty && pins.groupState == .off, "New installs group apps automatically")
        let initial = pins.filter(requested: running, running: running, ownID: own)
        check(initial.hidden == [app, weChat] && initial.allowed.isSuperset(of: running.subtracting(initial.hidden)),
              "Keep iStat, Tuckbar and macOS items on the native bar")
        let protected: Set<String> = ["", "invalid id", "COM.APPLE.MenuBarAgent", own.uppercased(),
                                      "COM.BJANGO.ISTATMENUS.Status", "com.surteesstudios.BARTENDER"]
        let divider = "com.surteesstudios.Bartender"
        let mixed = protected.union([app, divider])
        let validated = pins.filter(requested: mixed, running: mixed, ownID: own)
        check(validated.hidden == [app, divider], "Only valid app IDs and the explicit divider exception can be hidden")
        for id in ["", "   ", "invalid id", "com.apple.MenuBarAgent", own, "com.surteesstudios.Bartender",
                   "com.bjango.istatmenus", "COM.BJANGO.ISTATMENUS.Status"] {
            pins.toggle(id)
            check(pins.saved.isEmpty, "Reserved and invalid exceptions never enter preferences")
        }
        pins.toggle(app)
        pins.toggle(weChat)
        check(pins.groupState == .mixed, "One native chat app leaves the shortcut mixed")
        let visible = [app, app, weChat, "com.bjango.istatmenus.status"].filter { !pins.keepsVisible($0) }
        check(visible.isEmpty, "No copies or badge inputs when every app is pinned")
        check(pins.filter(requested: running, running: running, ownID: own).hidden.isEmpty,
              "Pinning every app releases the filter")
        let saved = pins.saved
        pins = MenuBarPins(saved: saved + [app, "", own])
        check(pins.saved == saved, "Restore the same choices and deduplicate persisted IDs")
        let absent = pins.filter(requested: [app, "new"], running: [own, "new"], ownID: own)
        check(absent.allowed.isSuperset(of: [app, weChat, "com.bjango.istatmenus.status"]) && absent.hidden == ["new"],
              "An absent pinned owner stays allowed so its first button can appear immediately")
        pins.toggleLiveApps()
        check(pins.groupState == .on && pins.identifiers.isSuperset(of: MenuBarPins.liveApps),
              "The shortcut includes both ChatGPT identifiers and WeChat")
        pins.toggleLiveApps()
        check(pins.groupState == .off && pins.saved == [app], "The shortcut preserves unrelated pins")
        pins.toggle(app)
        check(pins.saved.isEmpty && pins.filter(requested: running, running: running, ownID: own).hidden == initial.hidden,
              "Unpinning restores automatic grouping without another launch")
        check(BarPolicy.recentClick(7, now: 7.1), "A fresh, verified clock click can continue")
        for time: Double in [5, 7.2, -.infinity, .infinity, .nan] {
            check(!BarPolicy.recentClick(time, now: 7.1), "Delayed and invalid events must leave the bar untouched")
        }
        checkPlaceholders(check)
        print("Menu discovery and clock timing passed \(checks) checks.")
    }

    private static func checkPlaceholders(_ check: (Bool, String) -> Void) {
        let id = "example.placeholder"
        let owner: [pid_t: String] = [1: id]
        let slots: [pid_t: Int] = [1: 2]
        var recovery = PlaceholderRecovery()
        recovery.begin([1, 2])
        func sample(_ owners: [pid_t: String] = owner, _ counts: [pid_t: Int] = slots,
                    live: Bool = true, known: Set<pid_t> = [], excluding: Set<String> = []) -> [pid_t: PlaceholderRecovery.Owner] {
            recovery.sample(owners: owners, slots: counts, live: live, known: known, excluding: excluding)
        }
        check(sample([:], slots).isEmpty && sample(owner, [:]).isEmpty && sample(live: false).isEmpty,
              "An inactive host, direct button or disabled app gives no placeholder proof")
        for count in [0, -1, 65] {
            check(sample(owner, [1: count]).isEmpty, "Only a positive bounded group count is usable")
        }
        check(sample(known: [1]).isEmpty && sample(excluding: [id]).isEmpty,
              "Skip an owner already known, launching, pinned or represented by a sibling process")
        check(sample([1: id, 2: id], [1: 2, 2: 2]).isEmpty, "A bundle-wide filter cannot isolate duplicate owners")
        check(sample([3: "late.app"], [3: 1]).isEmpty, "A later launch follows normal launch probes")
        for native in ["com.apple.status", "com.bjango.istatmenus.status", "local.tuckbar.MenuDrawer",
                       "com.surteesstudios.Bartender"] {
            check(sample([1: native]).isEmpty, "Never recover a reserved menu item")
        }

        let first = sample()
        check(first.count == 1 && recovery.ready(first).isEmpty,
              "An empty drawer with live owner slots gets ordinary discovery first")
        recovery.completed([], observing: first)
        check(recovery.ready(sample(owner, [1: 1])).isEmpty && recovery.ready(sample([1: "new.owner"])).isEmpty,
              "Both the owner identity and number of slots must stay unchanged")
        recovery.completed([], observing: [:])
        check(recovery.ready(first).isEmpty, "An interrupted sample breaks the observation sequence")
        recovery.completed([], observing: first)
        let requests = recovery.ready(sample())
        check(requests.count == 1, "Two live host samples can qualify an unresolved owner without other hidden apps")
        let request = requests[0]
        check(request.accepts(owners: owner, slots: slots, buttons: 2), "A complete matching group may be restored")
        for count in [0, 1, 3] {
            check(!request.accepts(owners: owner, slots: slots, buttons: count),
                  "A short or oversized extras group must never expand the filter")
            check(!request.accepts(owners: owner, slots: [1: count], buttons: 2),
                  "Recheck the exact slot count after a slow extras read")
        }
        for changed: [pid_t: String] in [[:], [1: "replacement"], [2: id], [1: id, 2: id]] {
            check(!request.accepts(owners: changed, slots: slots, buttons: 2),
                  "Exit, relaunch, ambiguity or a newly hosted button cancels the result")
        }
        recovery.completed(requests, observing: first)
        check(recovery.ready(sample()).count == 1 && !recovery.hasUntriedOwners,
              "A failed owner may try once more on a later refresh without generating another timer")
        recovery.completed(requests, observing: [:])
        recovery.begin([1, 2])
        check(sample().isEmpty, "Repeated layout changes and resume cannot restart a living owner's allowance")
        recovery.retain([2])
        recovery.begin([1, 2])
        check(!sample().isEmpty && recovery.ready(sample()).isEmpty, "A new process needs fresh evidence")

        let crowded = Dictionary(uniqueKeysWithValues: (1...10).map { (pid_t($0), "owner.\($0)") })
        let counts = crowded.mapValues { _ in 1 }
        recovery.begin(Set(crowded.keys))
        var reads: [pid_t: Int] = [:]
        for _ in 0..<24 {
            let observed = sample(crowded, counts)
            let batch = recovery.ready(observed)
            check(batch.count <= 2, "A crowded bar cannot create a burst of owner reads")
            for request in batch {
                check(reads.isEmpty || reads[request.pid] == nil || reads.count == crowded.count,
                      "Unserved owners take priority over second attempts")
                reads[request.pid, default: 0] += 1
            }
            recovery.completed(batch, observing: observed)
            check(recovery.hasUntriedOwners == (reads.count < crowded.count),
                  "Only owners waiting for their first turn can need an extra follow-up")
        }
        check(reads == crowded.mapValues { _ in 2 } && sample(crowded, counts).isEmpty,
              "Persistent collapsed slots cannot trigger unbounded retries")
    }
}
