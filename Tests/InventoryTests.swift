import Foundation

private struct Extra: OwnerExtra, DirectPressTarget, Equatable {
    let pid: pid_t
    let button: Int
    var isSupplementary = true
    var identifier = ""
    var owner: String?
    var knownButtons = Set<Int>()
    var originalOwner: Int? = 1
    var bundleID: String { owner ?? "example.\(pid)" }
    func sameElement(as other: Extra) -> Bool { pid == other.pid && button == other.button }
}

@main
enum InventoryTests {
    static func main() {
        var checks = 0
        func check(_ condition: Bool, _ message: String) {
            precondition(condition, message)
            checks += 1
        }
        let a = Extra(pid: 1, button: 0)
        let b = Extra(pid: 1, button: 1)
        let c = Extra(pid: 1, button: 2)
        let d = Extra(pid: 2, button: 0)
        let e = Extra(pid: 1, button: 3)
        let baseline = [a, b, c, d]
        let none = BarInventory<Extra>(items: [], slots: [:], live: true)
        let aOnly = BarInventory(items: [a], slots: [1: 1], live: true)
        let merged = aOnly.addingUnseenOwners([b, c, d, d], excluding: [])
        check(merged.items == [a, d], "Don't mix the same owner's host and alternate button representations")
        check(merged.live && merged.slots == aOnly.slots, "Alternate handles must not invent host slots")
        check(aOnly.addingUnseenOwners([d], excluding: [2]).items == [a], "Hidden controls already have a handle")
        check(none.addingUnseenOwners([b, c, b, a], excluding: []).items == [b, c, a],
              "Each real alternate button appears once, in its native order")
        let masked: Set<String> = [a.bundleID, d.bundleID]
        let filtered = none.updating(baseline, hidden: masked)
        check(filtered.items == baseline && filtered.confirm.isEmpty, "Hidden buttons must not disappear")
        let busy = BarInventory(items: [b, d], slots: [1: 3, 2: 1], live: true)
        let partial = busy.updating(baseline, hidden: [])
        check(partial.items == baseline && partial.unresolved, "Retain unresolved siblings")
        let reduced = BarInventory(items: [a, c, d], slots: [1: 2, 2: 1], live: true)
        let first = reduced.updating(baseline, hidden: [])
        check(first.items == baseline && first.confirm.mapValues(\.survivors) == [1: [a, c]], "Confirm visible removal")
        let last = reduced.updating(first.items, hidden: [], confirming: first.confirm)
        check(last.items == [a, c, d] && last.confirm.isEmpty, "Retire only the missing button")
        let absent = none.updating(baseline, hidden: [])
        check(absent.confirm.mapValues(\.survivors) == [1: [], 2: []], "All buttons could be temporarily absent")
        check(none.updating(baseline, hidden: [], confirming: absent.confirm).items.isEmpty,
              "An app may remove all its buttons without quitting")
        let timeout = BarInventory<Extra>(items: [], slots: [:], live: false)
        let stalled = timeout.updating(baseline, hidden: [], confirming: absent.confirm)
        check(stalled.items == baseline && stalled.unresolved && stalled.confirm.isEmpty, "Timeout cannot prove removal")
        let late = BarInventory(items: [e, a, b, c], slots: [1: 4], live: true)
        check(late.updating(baseline, hidden: masked).items == baseline + [e], "Late sibling append")
        let replaced = BarInventory(items: [a, e, d], slots: [1: 2, 2: 1], live: true)
        let replace1 = replaced.updating(baseline, hidden: [])
        let replace2 = replaced.updating(replace1.items, hidden: [], confirming: replace1.confirm)
        check(replace2.items == [a, d, e], "Confirm a replacement and removal in the same scan")
        // Two monitors can report different subsets of the same size.
        // A matching count is not confirmation of the surviving buttons.
        let alternate = BarInventory(items: [b, c, d], slots: [1: 2, 2: 1], live: true)
        let split = alternate.updating(first.items, hidden: [], confirming: first.confirm)
        let repeated = BarInventory(items: [c, b, d], slots: [1: 2, 2: 1], live: true)
        let settled = repeated.updating(split.items, hidden: [], confirming: split.confirm)
        let aliasOnly = BarInventory(items: [e, d], slots: [1: 4, 2: 1], live: true)
        let unresolved = aliasOnly.updating(baseline, hidden: [])
        var failures = 0
        if split.items != baseline || split.confirm.isEmpty {
            print("FAIL: two different partial button lists retired a still-present sibling")
            failures += 1
        }
        if unresolved.items != baseline || !unresolved.unresolved {
            print("FAIL: mixed a partial replacement with the old group and introduced a duplicate")
            failures += 1
        }
        if failures > 0 { exit(1) }
        check(settled.items == [b, c, d] && settled.confirm.isEmpty,
              "Two identical survivor sets confirm removal even if the display order changed")
        check(replace1.items == baseline, "A partial alias must not split the group before confirmation")
        let moved = BarInventory(items: [d, c, a, b], slots: [1: 3, 2: 1], live: true)
        check(moved.updating(baseline, hidden: []).items == baseline, "Space changes don't reorder existing entries")

        // The first app already has a host button when the second app
        // registers. A later owner-only read finds an alias of the first
        // button and a new sibling. Neither display should duplicate it.
        let waiting = BarInventory(items: [a], slots: [1: 1, 2: 1], live: true)
        check(waiting.updating([], hidden: []).unresolved, "Wait for a second app still publishing its button")
        let halfReady = BarInventory(items: [a, d], slots: [1: 2, 2: 1], live: true)
        let staged = waiting.updating([], hidden: [])
        var cached = staged.items
        for _ in 0..<3 {
            let scan = halfReady.updating(cached, hidden: [])
            check(scan.items == [a, d] && scan.incompleteBundles == [a.bundleID] && scan.unresolved,
                  "A cached first button cannot authorize a new filter when another slot appears")
            cached = scan.items
        }
        let preserved = halfReady.updating(cached, hidden: [], retaining: [a.bundleID])
        check(preserved.incompleteBundles == [a.bundleID] && preserved.unresolved,
              "Keeping an extra through a timeout does not prove it is hidden")
        let concealed = halfReady.updating(cached, hidden: [a.bundleID])
        check(concealed.incompleteBundles.isEmpty && !concealed.unresolved && concealed.items == cached,
              "A committed filter can account for missing slots")
        let interrupted = BarInventory(items: [a], slots: [1: 1], live: false)
        let stalledRead = interrupted.updating(cached, hidden: [d.bundleID])
        check(stalledRead.items == cached && stalledRead.incompleteBundles == [a.bundleID],
              "An interrupted read cannot authorize another bundle or lose a hidden one")
        let peer = Extra(pid: 3, button: 0, owner: a.bundleID)
        let shared = BarInventory(items: [a, peer, d], slots: [1: 2, 2: 1, 3: 1], live: true)
        check(shared.updating([], hidden: []).incompleteBundles == [a.bundleID],
              "A complete peer PID cannot authorize the partial PID in the same app")
        let emptyPeer = BarInventory(items: [peer, d], slots: shared.slots, live: true)
        let blocked = emptyPeer.updating([], hidden: []) { $0 == a.pid ? a.bundleID : nil }
        check(blocked.incompleteBundles == [a.bundleID], "A PID may still be missing every button")
        let hiddenPair = none.updating([a, peer, d], hidden: masked)
        check(hiddenPair.items == [a, peer, d] && hiddenPair.incompleteBundles.isEmpty,
              "No slots are expected for either already-hidden PID")
        let pendingPeer = BarInventory<Extra>(items: [], slots: [3: 1], live: true)
        let newPID = pendingPeer.updating([a, d], hidden: masked) { $0 == peer.pid ? peer.bundleID : nil }
        check(newPID.incompleteBundles == [a.bundleID] && newPID.items == [a, d],
              "A new PID with an unreadable slot needs access even when a peer is already hidden")
        let complete = BarInventory(items: [a, b, peer, d], slots: shared.slots, live: true)
        check(complete.updating(blocked.items, hidden: []).incompleteBundles.isEmpty,
              "A full live reading clears the exclusion as soon as every PID is ready")
        var started = [Extra]()
        for _ in 0..<5 {
            let next = halfReady.updating(started, hidden: [])
            guard next.unresolved && next.items == [d] else {
                print("FAIL: a partially discovered app could be hidden before its second button was usable")
                exit(1)
            }
            started = next.items
        }
        let nowReady = BarInventory(items: [a, b, d], slots: [1: 2, 2: 1], live: true)
        check(nowReady.updating(started, hidden: []).items == [d, a, b],
              "A new owner joins as soon as the whole group can be reached")
        let ready = BarInventory(items: [a, d], slots: [1: 1, 2: 1], live: true)
        let originals = ready.updating([a], hidden: [a.bundleID]).items
        check(originals == [a, d], "A delayed first button appears once")
        let alias = Extra(pid: 1, button: 101)
        let sibling = Extra(pid: 1, button: 102)
        let owners = [a.pid: a.bundleID]
        func grow(_ old: [Extra], _ samples: [Extra], request: [pid_t: String]? = nil) -> [Extra] {
            BarInventory.addingSiblings(to: old, from: samples, requested: request ?? owners)
        }
        check(grow(originals, [alias, alias]) == originals, "A second representation alone adds no item")
        let expanded = grow(originals, [alias, sibling, alias, d])
        check(expanded == [alias, sibling, d], "Use both distinct owner buttons from the same source")
        check(grow(originals, [sibling, a]) == [a, sibling, d],
              "An owner can report the new sibling first while an existing handle keeps its ordinal")
        check(grow(expanded, [sibling, alias]) == expanded, "Polling again never reorders a complete group")
        check(grow(expanded, [alias]) == expanded, "An interrupted poll cannot shrink a group")
        check(grow(originals, [alias, sibling], request: [1: "different.bundle"]) == originals,
              "A reused PID cannot receive another bundle's buttons")
        check(grow([d], [alias, sibling]) == [d], "A callback arriving after the owner exits adds nothing")
        check(grow(originals, [alias, sibling], request: [:]) == originals, "Skip unrequested or pinned apps")
        for display in [aOnly, none, timeout, ready] {
            let retained = display.updating(expanded, hidden: masked)
            check(retained.items == expanded, "A partial display must not mix owner handles with host aliases")
        }
        let afterSwitch = BarInventory(items: [a, b, d], slots: [1: 2, 2: 1], live: true)
        let switched = afterSwitch.updating(expanded, hidden: masked).items
        check(switched == [a, b, d], "Switching displays replaces both host aliases in place")
        let partialAlias = BarInventory(items: [sibling, a, d], slots: [1: 2, 2: 1], live: true)
        check(partialAlias.updating(expanded, hidden: masked).items == [a, sibling, d],
              "An exact sibling retains its position if only one alias changes")
        let relaunched = Extra(pid: 9, button: 0)
        check(grow([d, relaunched], [alias, sibling]) == [d, relaunched],
              "The previous owner's delayed result never survives relaunch")

        // Pinning releases the app's filter, but some owners still have no
        // hosted slots. Refresh only the previously verified extras identity.
        let pair = [alias, sibling]
        var reads = 0
        func visible(_ host: BarInventory<Extra>, _ selected: [pid_t: String], _ reply: [Extra])
            -> (inventory: BarInventory<Extra>, deferred: Set<String>) {
            host.recheckingExtras(pair, selected: selected) { pid, id in
                reads += 1
                check(pid == a.pid && id == a.bundleID, "Query only the original process and bundle")
                return reply
            }
        }
        let pinned = visible(none, owners, pair + [alias, d])
        check(pinned.inventory.items == pair && pinned.inventory.slots.isEmpty && pinned.deferred.isEmpty,
              "Pinning keeps verified controls without claiming native slots or accepting foreign extras")
        let resumed = visible(none, owners, pair.reversed())
        check(resumed.inventory.updating(pair, hidden: resumed.deferred).items == pair,
              "Retain stable controls after pause and resume, ready for unpin")
        let incompleteHost = visible(aOnly, owners, pair)
        check(incompleteHost.inventory.items == pair && incompleteHost.inventory.slots == aOnly.slots,
              "Replace a partial host alias with the complete verified group")
        let priorReads = reads
        let completeHost = visible(afterSwitch, owners, [])
        check(completeHost.inventory.items == afterSwitch.items && reads == priorReads,
              "An already complete host never needs a direct read")
        let deferred = visible(aOnly, [:], [])
        check(deferred.deferred == [a.bundleID] && reads == priorReads &&
              deferred.inventory.updating(pair, hidden: deferred.deferred).items == pair,
              "A budget-deferred owner keeps both original controls")
        let stale = visible(none, [a.pid: "new.bundle"], pair)
        check(stale.inventory.items.isEmpty && reads == priorReads,
              "Never revalidate across mismatched identities")
        let uninstalled = visible(none, owners, [relaunched])
        let missing = uninstalled.inventory.updating(pair, hidden: uninstalled.deferred)
        check(missing.items == pair && missing.confirm.mapValues(\.survivors) == [a.pid: []], "A single missing sample remains tentative")
        let extrasTimeout = none.recheckingExtras(pair, selected: owners) { _, _ in nil }
        let kept = extrasTimeout.inventory.updating(pair, hidden: extrasTimeout.deferred, confirming: missing.confirm)
        check(kept.items == pair && kept.confirm.isEmpty && extrasTimeout.deferred == [a.bundleID],
              "An unavailable extras bar cannot complete an earlier empty reading")
        let partialHost = aOnly.recheckingExtras(pair, selected: owners) { _, _ in nil }
        check(partialHost.inventory.updating(pair, hidden: partialHost.deferred, confirming: [a.pid: .init(original: pair, survivors: [a])]).items == pair,
              "A partial host and an inconclusive extras read cannot erase a sibling")
        let retired = visible(none, owners, [])
        check(retired.inventory.updating(pair, hidden: retired.deferred, confirming: missing.confirm).items.isEmpty,
              "Two complete empty reads can still retire an owner's buttons")
        let one = visible(none, owners, [sibling])
        let firstMissing = one.inventory.updating(pair, hidden: one.deferred)
        check(one.inventory.updating(pair, hidden: one.deferred, confirming: firstMissing.confirm).items == [sibling],
              "Retire only a consistently missing sibling")
        let untouched = none.recheckingExtras([], selected: owners) { _, _ in fatalError("Unrelated owner read") }
        check(untouched.inventory.items.isEmpty && untouched.deferred.isEmpty,
              "No fallback reads for an unrelated app")

        // More than one rotation of pinned owners loses a sibling at once.
        // Confirm the missing buttons on consecutive reads without skipping
        // later owners or dropping any of their surviving controls.
        for count in [5, 8, 13, 32, 63, 100] {
            let survivors = (1...count).map { Extra(pid: pid_t($0), button: 0) }
            let launched = Dictionary(uniqueKeysWithValues: survivors.map { ($0.pid, $0.bundleID) })
            var previous = survivors.flatMap { [$0, Extra(pid: $0.pid, button: 1)] }
            var sweep = MenuOwnerSweep()
            var pending = BarInventory<Extra>.Confirmations()
            for _ in 0..<(2 * ((count + 3) / 4)) {
                let selected = sweep.next(launched, confirming: Set(pending.keys))
                let sampled = none.recheckingExtras(previous, selected: selected) { pid, _ in
                    [Extra(pid: pid, button: 0)]
                }
                let update = sampled.inventory.updating(previous, hidden: sampled.deferred, confirming: pending)
                previous = update.items
                pending = update.confirm
            }
            check(previous == survivors && pending.isEmpty, "Every one of \(count) owners retired exactly one button")
        }

        for count in 1...12 {
            let existing = (0..<count).map { Extra(pid: 10, button: $0) }
            for freshCount in 0...14 {
                let current = (0..<freshCount).map { Extra(pid: 10, button: $0) }
                let scan = BarInventory(items: current.reversed(), slots: [10: freshCount], live: true)
                let r1 = scan.updating(existing, hidden: [])
                let r2 = scan.updating(r1.items, hidden: [], confirming: r1.confirm)
                check(r2.items.map(\.button).sorted() == current.map(\.button), "Every verified button exactly once")
                let hidden = scan.updating(existing, hidden: [existing[0].bundleID])
                check(hidden.items.count == max(count, freshCount), "Hidden partial samples retain prior count")
                let incomplete = BarInventory(items: current, slots: [10: freshCount + 1], live: true)
                let delayed = incomplete.updating(existing, hidden: [])
                check(delayed.unresolved && delayed.items.count >= count, "A later sibling needs another scan")
            }
        }
        let liveA = Extra(pid: 1, button: 5, identifier: "alpha")
        let liveB = Extra(pid: 1, button: 6, identifier: "beta")
        let reassigned = Extra(pid: 1, button: 5, identifier: "other")
        let partialA = BarInventory(items: [liveA], slots: [1: 1], live: true)
        let changed = BarInventory(items: [reassigned], slots: [1: 1], live: true)
        let maybe = partialA.updating([liveA, liveB], hidden: [])
        let different = changed.updating(maybe.items, hidden: [], confirming: maybe.confirm)
        guard different.items == [liveA, liveB] && !different.confirm.isEmpty else {
            print("FAIL: a reused button with a different identifier confirmed an unrelated removal")
            exit(1)
        }
        check(changed.updating(different.items, hidden: [], confirming: different.confirm).items == [reassigned],
              "A repeated change can still confirm the new button")
        let newA = Extra(pid: 1, button: 7, identifier: "alpha")
        let partialDisplay = BarInventory(items: [liveB, newA], slots: [1: 2], live: false)
        let oldPair = [liveA, liveB]
        let interruptedSwap = partialDisplay.updating(oldPair, hidden: [liveA.bundleID])
        guard interruptedSwap.items == oldPair else {
            print("FAIL: a partial display read replaced a hidden button while retaining the same slot count")
            exit(1)
        }
        check(interruptedSwap.unresolved && interruptedSwap.confirm.isEmpty,
              "An interrupted display cannot confirm a substitution")
        let allDisplays = BarInventory(items: [liveB, newA], slots: [1: 2], live: true)
        check(allDisplays.updating(interruptedSwap.items, hidden: [liveA.bundleID]).items == [newA, liveB],
              "The next complete display can publish the replacement")
        checkHiddenGroups(check)
        checkRebuiltExtra(check)
        checkRebuiltHistory(check)
        checkKnownSiblings(check)
        checkRebuiltOrder(check)
        print("Automatic grouping passed \(checks) checks.")
    }

    private static func checkRebuiltOrder(_ check: (Bool, String) -> Void) {
        let left = Extra(pid: 7, button: 1, identifier: "left")
        let right = Extra(pid: 7, button: 2, identifier: "right")
        let newLeft = Extra(pid: 7, button: 3, identifier: "left")
        let newRight = Extra(pid: 7, button: 4, identifier: "right")
        let added = Extra(pid: 7, button: 5, identifier: "added")
        let other = Extra(pid: 8, button: 1, identifier: "right")
        let row = [left, other, right]
        let hidden: Set = [left.bundleID]
        func refresh(_ batch: [Extra], concealed: Bool = true) -> [Extra] {
            let current = BarInventory(items: batch + [other], slots: [7: batch.count, 8: 1], live: true)
            return current.updating(row, hidden: concealed ? hidden : []).items
        }
        let reversed = [newRight, newLeft]
        let larger = BarInventory.addingSiblings(to: row, from: [added] + reversed, requested: [7: left.bundleID])
        var problems = [String]()
        if refresh(reversed) != [newLeft, other, newRight] { problems.append("hidden siblings swapped") }
        if refresh(reversed, concealed: false) != [newLeft, other, newRight] { problems.append("visible siblings swapped") }
        if refresh([newRight, added]) != [added, other, newRight] { problems.append("unnamed gap took right button") }
        if larger != [newLeft, other, newRight, added] { problems.append("growth changed existing row positions") }
        guard problems.isEmpty else {
            print("FAIL: rebuilt menu buttons: " + problems.joined(separator: ", "))
            exit(1)
        }
        check(refresh([right, newLeft]) == [newLeft, other, right],
              "Reserve retained handles before assigning a rebuilt button")
        let duplicate = Extra(pid: 7, button: 6, identifier: "right")
        check(refresh([newRight, duplicate]) == [newRight, other, duplicate],
              "A duplicate identifier cannot reserve either position")
        check(refresh([right, newRight]) == [newRight, other, right],
              "A surviving handle outranks an ambiguous label")
    }

    private static func checkRebuiltHistory(_ check: (Bool, String) -> Void) {
        let selected = Extra(pid: 42, button: 1, identifier: "tray", knownButtons: [1, 2])
        let inherited = Extra(pid: 42, button: 2, identifier: "tray", knownButtons: [2])
        let rebuilt = Extra(pid: 42, button: 3, identifier: "tray", knownButtons: [3])
        let owners = [selected.pid: selected.bundleID]
        var groups = HiddenMenuGroups<Extra>()
        func read(_ old: Extra, _ current: Extra) -> Extra? {
            groups.updating([old], complete: [current], requested: owners)?.first
        }
        check(read(selected, rebuilt) == nil, "One read still cannot replace a hidden button")
        guard let next = read(selected, rebuilt), next.button == rebuilt.button else {
            fatalError("Two complete reads should accept the newly rebuilt button")
        }
        let host = BarInventory(items: [rebuilt], slots: [42: 1], live: true)
        let visible = host.updating([selected], hidden: []).items[0]
        let offered = next.replacement(in: [inherited])
        let once = read(next, inherited), twice = read(next, inherited)
        guard offered == nil, once == nil, twice == nil, visible.replacement(in: [inherited]) == nil else {
            print("FAIL: a retired sibling took over after a legitimate same-ID rebuild")
            exit(1)
        }
        check(next.knownButtons == [2, 3] && visible.knownButtons == [2, 3],
              "Only sibling history follows a verified replacement")
        check(next.replacement(in: [selected])?.button == 1,
              "The old handle itself can return without being mistaken for a sibling")
        let extra = Extra(pid: 42, button: 4, identifier: "other", knownButtons: [3, 4])
        var joining = rebuilt
        joining.knownButtons = [3, 4]
        let grown = BarInventory.addingSiblings(to: [selected], from: [extra, joining], requested: owners)
        check(grown[0].knownButtons == [2, 3, 4] && grown[1] == extra,
              "A verified growth keeps both the earlier and newly identified siblings")
        var duplicate = selected
        duplicate.knownButtons = [1, 2, 5]
        let ambiguous = Extra(pid: 42, button: 5, identifier: "tray", knownButtons: [1, 2, 5])
        let twins = Extra(pid: 42, button: 6, identifier: "tray", knownButtons: [6])
        let paired = BarInventory(items: [rebuilt, twins], slots: [42: 2], live: true)
        check(paired.updating([duplicate], hidden: [selected.bundleID]).items == [rebuilt, twins],
              "Do not transfer history to a non-unique new identifier")
        let mixed = BarInventory(items: [rebuilt, extra], slots: [42: 2], live: true)
        check(mixed.updating([duplicate, ambiguous], hidden: [selected.bundleID]).items == [rebuilt, extra],
              "Do not transfer history from a non-unique old identifier")
        for launch: Int? in [nil, 2] {
            var foreign = rebuilt
            foreign.originalOwner = launch
            let newBar = BarInventory(items: [foreign], slots: [42: 1], live: true)
            check(newBar.updating([selected], hidden: []).items == [foreign],
                  "An unverified or restarted process cannot inherit a retired sibling")
            check(read(selected, foreign) == nil && read(selected, foreign) == nil && groups.confirming.isEmpty,
                  "Hidden replacement cannot cross launches or lose ownership evidence")
        }
        var unresolved = selected, anonymousLaunch = rebuilt
        unresolved.originalOwner = nil
        anonymousLaunch.originalOwner = nil
        let noLaunch = BarInventory(items: [anonymousLaunch], slots: [42: 1], live: true)
        check(noLaunch.updating([unresolved], hidden: []).items == [anonymousLaunch],
              "Two unknown launches never establish continuity by PID alone")
    }

    private static func checkKnownSiblings(_ check: (Bool, String) -> Void) {
        // Discovery omitted a hidden sibling but recorded its handle.
        // Later that sibling becomes visible using the missing button's ID.
        let first = Extra(pid: 7, button: 1, identifier: "first", knownButtons: [1, 2])
        let inherited = Extra(pid: 7, button: 2, identifier: "first", knownButtons: [2])
        let rebuilt = Extra(pid: 7, button: 3, identifier: "first", knownButtons: [3])
        let owners = [first.pid: first.bundleID]
        var groups = HiddenMenuGroups<Extra>()
        func read(_ old: [Extra], _ fresh: [Extra]) -> [Extra]? {
            groups.updating(old, complete: fresh, requested: owners)
        }
        check(read([first], [inherited]) == nil && read([first], [inherited]) == nil && groups.confirming.isEmpty,
              "A known sibling cannot inherit a missing button's ID even after two readings")
        var rebuiltWithHistory = rebuilt
        rebuiltWithHistory.knownButtons = [2, 3]
        check(read([first], [rebuilt]) == nil && read([first], [rebuilt]) == [rebuiltWithHistory],
              "A genuinely new handle still replaces a lone named extra after two readings")

        // After a confirmed retirement the survivor still knows which
        // handle belonged to its sibling, even on a now shorter extras bar.
        let second = Extra(pid: 7, button: 2, identifier: "second", knownButtons: [1, 2])
        let pair = [first, second]
        let only = Extra(pid: 7, button: 1, identifier: "first", knownButtons: [1])
        check(read(pair, pair) == nil && read(pair, [only]) == nil, "Confirm a removal before retiring a sibling")
        let smaller = read(pair, [only])!
        check(smaller.map(\.button) == [1], "Only the confirmed survivor remains")
        check(read(smaller, [inherited]) == nil && read(smaller, [inherited]) == nil && groups.confirming.isEmpty,
              "A retired sibling cannot return as a replacement for the survivor")
        check(read(smaller, pair) == pair, "A returning sibling keeps its own button and appears just once")

        // A surviving anchor and a change in child order cannot make a
        // previously hidden sibling into a safe replacement either.
        var original = first
        original.knownButtons.insert(4)
        let anchor = Extra(pid: 7, button: 4, identifier: "anchor", knownButtons: original.knownButtons)
        let visible = [original, anchor]
        check(read(visible, visible) == nil && groups.isVerified(visible), "Verify the original pair")
        check(read(visible, [anchor, inherited]) == nil && read(visible, [inherited, anchor]) == nil &&
              groups.confirming.isEmpty, "The replacement must be new to the missing button")
        rebuiltWithHistory.knownButtons = [2, 3, 4]
        check(read(visible, [rebuilt, anchor]) == nil && read(visible, [anchor, rebuilt]) == [rebuiltWithHistory, anchor],
              "A legitimate replacement keeps its place across reordered complete readings")

        // A refresh can omit a retired button from the new handle set.
        // Losing that history lets it later assume a survivor's identity.
        let live = BarInventory(items: [only], slots: [first.pid: 1], live: true)
        let refreshed = live.updating(smaller, hidden: [first.bundleID]).items
        let left = Extra(pid: 7, button: 1, identifier: "first", knownButtons: [1, 3])
        let third = Extra(pid: 7, button: 3, identifier: "third", knownButtons: [1, 3])
        let expanded = read(smaller, [third, left])!
        let stale = [inherited, third]
        var problems = [String]()
        if refreshed[0].replacement(in: [inherited]) != nil { problems.append("host refresh") }
        if expanded[0].replacement(in: stale) != nil { problems.append("added sibling") }
        if read(expanded, stale) != nil || read(expanded, stale) != nil { problems.append("hidden owner sweep") }
        guard problems.isEmpty else {
            print("FAIL: retired sibling took over the surviving button after " + problems.joined(separator: ", "))
            exit(1)
        }
        check(expanded[0].replacement(in: [Extra(pid: 7, button: 3, identifier: "first")]) == nil,
              "Keep the newly observed sibling too")
        check(expanded[0].replacement(in: [Extra(pid: 7, button: 4, identifier: "first")]) != nil,
              "A genuinely unseen replacement can still be verified")
    }

    private static func checkRebuiltExtra(_ check: (Bool, String) -> Void) {
        let original = Extra(pid: 7, button: 1, identifier: "stable")
        let rebuilt = Extra(pid: 7, button: 2, identifier: "stable")
        let newer = Extra(pid: 7, button: 3, identifier: "stable")
        let other = Extra(pid: 8, button: 1)
        let owners = [original.pid: original.bundleID]
        var groups = HiddenMenuGroups<Extra>()
        func sample(_ batch: [Extra], _ current: Extra = original) -> [Extra]? {
            groups.retain(owners)
            return groups.updating([other, current], complete: batch, requested: owners)
        }
        check(sample([original]) == nil, "An exact extras-bar read leaves the row alone")
        check(sample([rebuilt]) == nil, "One different handle cannot redirect a click")
        guard sample([rebuilt]) == [other, rebuilt] else {
            print("FAIL: a hidden app rebuilding its sole named button left a stale row handle")
            exit(1)
        }
        check(sample([newer], rebuilt) == nil && sample([], rebuilt) == nil &&
              sample([newer], rebuilt) == nil, "A missing read breaks a replacement sequence")
        groups.interrupt()
        check(sample([newer], rebuilt) == nil && sample([newer], rebuilt) == [other, newer],
              "After interruption a replacement needs two new complete reads")
        let anonymous = Extra(pid: 7, button: 4)
        let renamed = Extra(pid: 7, button: 5, identifier: "different")
        let hosted = Extra(pid: 7, button: 6, isSupplementary: false, identifier: "stable")
        for suspect in [[renamed], [anonymous], [rebuilt, rebuilt], [hosted], [other]] {
            check(sample(suspect, newer) == nil && sample(suspect, newer) == nil,
                  "No ambiguous, incomplete, foreign or differently named replacement")
        }
        check(sample([rebuilt], hosted) == nil && sample([rebuilt], hosted) == nil,
              "The same name cannot turn a native slot into a supplementary button")
        check(sample([original], newer) == nil && sample([rebuilt], newer) == nil,
              "Two different candidates cannot confirm one another")
    }

    private static func checkHiddenGroups(_ check: (Bool, String) -> Void) {
        let first = Extra(pid: 1, button: 1, identifier: "one")
        let second = Extra(pid: 1, button: 2, identifier: "two")
        let third = Extra(pid: 1, button: 3, identifier: "three")
        let other = Extra(pid: 2, button: 1)
        let hosted = Extra(pid: 1, button: 1, isSupplementary: false, identifier: "one")
        let alias = Extra(pid: 1, button: 4, identifier: "two")
        let owners = [first.pid: first.bundleID]
        let pair = [first, second]
        let row = [first, other, second]
        var groups = HiddenMenuGroups<Extra>()
        func read(_ batch: [Extra], _ current: [Extra] = row) -> [Extra]? {
            groups.updating(current, complete: batch, requested: owners)
        }
        check(read([first]) == nil && read([first]) == nil && groups.confirming.isEmpty,
              "Never shrink a previously unverified owner")
        check(read(pair, [hosted, other]) == pair + [other] && groups.isVerified(pair),
              "A complete owner view replaces host aliases and verifies the enlarged group")
        check(read([first]) == nil && groups.confirming == [1], "One reading cannot retire a hidden sibling")
        check(read([]) == nil && groups.confirming.isEmpty, "An empty or failed owner read breaks confirmation")
        check(read([first]) == nil && read(pair.reversed()) == nil && groups.confirming.isEmpty,
              "A returning button cancels the proposed removal")
        check(read([first]) == nil && read([second]) == nil, "Two readings must agree on the exact surviving handle")
        check(read([second]) == nil && read([second]) == [other, second],
              "A removed first button leaves the exact second button in its original position")
        check(read(pair, [other, second]) == [other, second, first], "A returning sibling appears once")
        let rebuilt = [first, other, alias]
        check(read([alias, first]) == nil && read([first, alias]) == rebuilt,
              "A replacement handle with a unique stable ID retains the old row position")
        check(read(pair, rebuilt) == nil && read(pair, rebuilt) == row,
              "A second replacement also needs two matching readings")

        let sameID = Extra(pid: 1, button: 2, identifier: "one")
        let renamed = Extra(pid: 1, button: 1, identifier: "renamed")
        for ambiguous in [[], [other], [alias], [first, first], [hosted], [renamed], [first, sameID],
                          [first, third], [alias, third], [first, Extra(pid: 1, button: 5)]] {
            check(read([first]) == nil && read(ambiguous) == nil && groups.confirming.isEmpty,
                  "Partial, foreign, conflicting or ambiguous readings cancel any proposed removal")
            check(read(ambiguous) == nil && groups.confirming.isEmpty, "Ambiguity never proves a removal")
        }
        check(read([first]) == nil, "Start a new hidden confirmation")
        groups.interrupt()
        check(read([first]) == nil, "A dropped in-flight read invalidates the first sample")
        groups.retain([1: "other.app"])
        check(read([first]) == nil && groups.confirming.isEmpty, "Discard prior evidence after reuse of a PID")
        check(read(pair) == nil && groups.isVerified(pair), "A complete sample can verify an existing owner group")
        check(read([second], [hosted, second]) == nil && read([second], [hosted, second]) == nil &&
              !groups.isVerified(pair), "Never prune a mixed host and owner group")

        // Pinning can put the host's references back into the catalog. An
        // exact owner view after unpinning may verify those same handles.
        let nativeSecond = Extra(pid: 1, button: 2, isSupplementary: false, identifier: "two")
        let nativePair = [nativeSecond, hosted]
        let unpinned = [nativeSecond, other, hosted]
        check(read(pair, [hosted, second]) == nil && !groups.isVerified([hosted, second]),
              "A mixed group cannot establish native proof")
        for incomplete in [[first], [first, alias], [renamed, second], [first, first], [first, nativeSecond]] {
            check(read(incomplete, unpinned) == nil && !groups.isVerified(nativePair),
                  "A partial owner view, ID match alone or invalid role cannot verify native controls")
        }
        check(read(pair, unpinned) == nil && groups.isVerified(nativePair) && !groups.isVerified(pair),
              "The same handles and IDs in a complete owner view verify the original native group in place")
        check(read([first, alias], unpinned) == nil && read([first, alias], unpinned) == nil &&
              groups.confirming.isEmpty, "An identifier cannot replace a native click target")
        check(read([second], unpinned) == nil && groups.confirming == [1], "First native removal stays tentative")
        groups.interrupt()
        check(read([second], unpinned) == nil && read([second], unpinned) == [nativeSecond, other],
              "Two new samples after interruption retain the exact native button and row order")
        check(read(pair, unpinned) == nil && read([first], unpinned) == nil &&
              read([first], unpinned) == [other, hosted], "Either native button can be the sole survivor")
        check(read(pair, unpinned) == nil && read([second], unpinned) == nil, "Begin another native confirmation")
        check(read([second], pair) == nil && groups.confirming.isEmpty,
              "Changing the catalog source between samples invalidates prior proof")

        let three = [first, second, third]
        check(read(three, three) == nil && read([first, alias], three) == nil && groups.confirming.isEmpty,
              "A new alias and simultaneous shrink do not identify a safe removal")
        check(read([third, first], three) == nil && read([first, third], three) == [first, third],
              "Strict matching ignores child order while preserving surviving row order")
        let otherButton = Extra(pid: 2, button: 2)
        let both = [first.pid: first.bundleID, other.pid: other.bundleID]
        let original = pair + [other, otherButton]
        check(groups.updating(original, complete: original, requested: both) == nil, "Verify two hidden groups")
        let sample = [first, other, otherButton, Extra(pid: 2, button: 3)]
        let larger = pair + Array(sample.dropFirst())
        check(groups.updating(original, complete: sample, requested: both) == larger,
              "A new hidden sibling does not delay another owner's confirmation")
        let mixed = [first, other, otherButton, Extra(pid: 2, button: 3), Extra(pid: 2, button: 4)]
        check(groups.updating(larger, complete: mixed, requested: both) == mixed,
              "Simultaneous growth and removal still update the row when the total count is unchanged")
    }
}
