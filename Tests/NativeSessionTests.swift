import Foundation

@main
@MainActor
enum NativeSessionTests {
    private static var checks = 0

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        guard condition() else { fatalError("NativeSession: \(message)") }
    }

    private static func location(_ id: String) -> [String: Any] {
        ["bundle": ["_0": id]]
    }

    private static func fixture(_ rows: [(String, Bool, [String])]) -> Data {
        var value: [[String: Any]] = []
        for (owner, allowed, members) in rows {
            value.append(location(owner))
            value.append(["location": location(owner), "isAllowed": allowed,
                           "menuItemLocations": members.map(location)])
        }
        return try! PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
    }

    private static func run() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tuckbar-native-session-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let journal = root.appendingPathComponent("undo.json")
        let app = "com.test.app", helper = "com.test.helper", other = "com.test.other"
        let ownerRows = [(app, true, [app, helper]), (other, true, [other])]
        var current = fixture(ownerRows)
        var blocked = false
        var writes = 0
        let replace: (Data, Data) throws -> Void = { expected, next in
            guard !blocked else { throw NSError(domain: "blocked", code: 1) }
            guard current == expected else { throw NSError(domain: "changed", code: 2) }
            current = next
            writes += 1
        }
        let owners = [helper: app]

        let session = NativeSession(journalURL: journal,
                                    read: { current }, replace: replace)
        try! session.apply([app, helper], owners: owners)
        check(session.active && session.hidden == [app, helper], "initial app and helper are hidden")
        check(!session.recoveryPending && FileManager.default.fileExists(atPath: journal.path), "undo journal survives apply")
        let journalMode = (try? FileManager.default.attributesOfItem(atPath: journal.path)[.posixPermissions] as? NSNumber)?.intValue
        check(journalMode == 0o600, "journal is private")

        let originalJournal = try! Data(contentsOf: journal)
        let journalKeys = try! JSONSerialization.jsonObject(with: originalJournal) as! [String: Any]
        check(Set(journalKeys.keys) == ["version", "committed"], "Only claims are stored, without domain bytes")
        try! session.apply([app, helper], owners: owners)
        check(writes == 1 && (try? Data(contentsOf: journal)) == originalJournal, "No refresh write for an unchanged set")

        // Incremental refresh keeps the original claim, then removes it when
        // the desired set is withdrawn. It must not re-hide an external row.
        try! session.apply([app, helper, other], owners: owners)
        check(session.hidden == [app, helper, other], "new row is hidden")
        try! session.apply([other], owners: owners)
        check(session.hidden == [other], "withdrawn app is restored")
        try! session.restore()
        check(!session.active && session.hidden.isEmpty && !FileManager.default.fileExists(atPath: journal.path), "restore clears session and journal")
        check(writes == 4, "each successful transition is one replacement")

        // Holds survive refreshes and prevent a user-reenabled row from being
        // hidden again. resetHolds is the explicit release point.
        let held = NativeSession(journalURL: journal,
                                 read: { current }, replace: replace)
        try! held.apply([app, helper], owners: owners)
        current = fixture(ownerRows) // simulate external re-enable
        try! held.apply([app, helper], owners: owners)
        check(held.hidden.isEmpty && !held.active, "external re-enable creates holds")
        let externalCount = writes
        try! held.apply([app, helper], owners: owners)
        check(held.hidden.isEmpty && writes == externalCount, "Refresh respects manual re-enable")
        held.resetHolds()
        try! held.apply([app, helper], owners: owners)
        check(held.hidden == [app, helper] && writes == externalCount + 1, "Explicit reset can manage the row again")
        try! held.restore()

        // A replace failure leaves the journal and recovery pending, with no
        // claimed result committed in memory.
        blocked = true
        let failed = NativeSession(journalURL: journal,
                                   read: { current }, replace: replace)
        do { try failed.apply([other], owners: owners); fatalError("blocked apply unexpectedly succeeded") }
        catch { check(failed.recoveryPending, "blocked access keeps recovery pending") }
        check(FileManager.default.fileExists(atPath: journal.path), "blocked access keeps undo journal")
        blocked = false
        try! failed.restore()
        check(!FileManager.default.fileExists(atPath: journal.path), "recovery clears journal after access returns")

        // A new run restores before applying a new request. This is tested by
        // leaving the prior journal on disk and constructing a fresh object.
        let restarted = NativeSession(journalURL: journal, read: { current }, replace: replace)
        do {
            let old = NativeSession(journalURL: journal, read: { current }, replace: replace)
            try! old.apply([app, helper], owners: owners)
            let liveJournal = try! Data(contentsOf: journal)
            let liveBytes = current
            let concurrent = NativeSession(journalURL: journal, read: { current }, replace: replace)
            do { try concurrent.restore(); fatalError("a second copy recovered a live session") }
            catch { check(error as? NativeSession.Error == .sessionBusy, "active session blocks recovery") }
            do { try restarted.apply([other], owners: owners); fatalError("a second copy replaced a live session") }
            catch { check(error as? NativeSession.Error == .sessionBusy, "idle copy must take the lock before applying") }
            check(current == liveBytes && (try? Data(contentsOf: journal)) == liveJournal,
                  "other instances never change live user settings or claims")
            withExtendedLifetime(old) {}
        }
        try! restarted.apply([other], owners: owners)
        check(!restarted.recoveryPending && restarted.hidden == [other], "new run restores before applying")
        try! restarted.restore()

        func flags() -> [Bool] {
            let list = try! PropertyListSerialization.propertyList(from: current, format: nil) as! [[String: Any]]
            return list.compactMap { $0["isAllowed"] as? Bool }
        }
        let manual = "com.test.manual"
        let all = ownerRows + [(manual, false, [manual])]
        func make() -> NativeSession {
            NativeSession(journalURL: journal, read: { current }, replace: replace)
        }

        // An idle session retains manual holds but releases the lock. A
        // different copy can leave a new claim for that same switch.
        do {
            current = fixture(all)
            var refuse = false
            let first = NativeSession(journalURL: journal, read: { current }) { old, new in
                if refuse { throw NativeSession.Error.conflict }
                try replace(old, new)
            }
            try! first.apply([other], owners: owners)
            current = fixture(all)
            try! first.apply([other], owners: owners)
            check(!first.active && first.hidden.isEmpty, "Manual re-enable releases the idle session")
            do {
                let second = make()
                try! second.apply([other], owners: owners)
                check(second.active && flags() == [true, false, false], "Another session acquires the same switch")
            }
            let pending = try! Data(contentsOf: journal)
            refuse = true
            var conflict = false
            do { try first.apply([other], owners: owners) }
            catch { conflict = error as? NativeSession.Error == .conflict }
            check(conflict && first.recoveryPending && (try? Data(contentsOf: journal)) == pending,
                  "An old hold cannot discard another session's undo record on a refused write")
            refuse = false
            try! first.restore()
            check(!first.active && flags() == [true, true, false] && !FileManager.default.fileExists(atPath: journal.path),
                  "Retry restores the interrupted session's switch and clears its journal")
            try! first.apply([other], owners: owners)
            check(!first.active && flags() == [true, true, false], "The original manual hold still prevents a fresh hide")
        }

        // Simulate an abrupt exit just before and just after the mixed write.
        // Both the old and proposed claims must be recoverable. An unrelated
        // pre-existing disabled switch must stay disabled throughout.
        for afterWrite in [false, true] {
            current = fixture(all)
            var crash = false
            do {
                let trial = NativeSession(journalURL: journal, read: { current }) { old, new in
                    if !crash || afterWrite { try replace(old, new) }
                    if crash { throw NSError(domain: "interrupted", code: 1) }
                }
                try! trial.apply([app, helper, manual], owners: owners)
                check(flags() == [false, true, false], "Claim only an enabled app")
                crash = true
                do { try trial.apply([other, manual], owners: owners); fatalError("mixed transaction must stop") }
                catch { check(trial.recoveryPending && trial.hidden.isEmpty, "Unknown outcome stays pending") }
                check(flags() == (afterWrite ? [true, false, false] : [false, true, false]), "Correct interruption point")
            }
            let recovered = make()
            check(recovered.active && recovered.recoveryPending && recovered.hidden.isEmpty, "Restart never assumes hidden rows")
            try! recovered.restore()
            check(flags() == [true, true, false] && !recovered.active, "Either side of a mixed write can be undone")
        }

        // Resetting a session does not make an inaccessible or altered row
        // safe to manage. Restore independent rows and keep the missing one.
        current = fixture(all)
        do {
            let lost = make()
            try! lost.apply([app, helper, other], owners: owners)
            current = fixture([(other, false, [other]), (manual, false, [manual])])
            do { try lost.restore(); fatalError("missing claim must remain pending") }
            catch { check(lost.active && lost.recoveryPending && flags() == [true, false], "Partial recovery restores only exact claims") }
        }
        do {
            let waiting = make()
            do { try waiting.apply([other], owners: owners); fatalError("new hiding must wait") }
            catch { check(error as? NativeSession.Error == .unresolvedRecovery && flags() == [true, false] &&
                          waiting.recoveryPending, "Unresolved recovery blocks new hides") }
        }
        current = fixture([(app, false, [app, helper]), (other, true, [other]), (manual, false, [manual])])
        do {
            let locked = NativeSession(journalURL: journal, read: {
                throw NSError(domain: "blocked", code: 1)
            }, replace: replace)
            let pendingBytes = try! Data(contentsOf: journal)
            do { try locked.restore(); fatalError("read must be blocked") }
            catch { check((error as NSError).domain == "blocked" && locked.recoveryPending &&
                          (try? Data(contentsOf: journal)) == pendingBytes, "Blocked recovery leaves undo data intact") }
        }
        let waiting = make()
        try! waiting.restore()
        check(flags() == [true, true, false] && !waiting.active, "Returning exact row finishes recovery")

        // Discovery sees one missing app and a manual re-enable of the
        // other. The user turns that switch off again before recovery reads.
        do {
            var recovering = false
            var recoveryReads = 0
            let partial = NativeSession(journalURL: journal, read: {
                if recovering {
                    recoveryReads += 1
                    if recoveryReads == 2 { current = fixture([(other, false, [other])]) }
                }
                return current
            }, replace: replace)
            try! partial.apply([app, helper, other], owners: owners)
            let before = writes
            current = fixture([(other, true, [other])])
            recovering = true
            do { try partial.apply([other], owners: [:]); fatalError("Missing owner must block acquisition") }
            catch {
                check(error as? NativeSession.Error == .unresolvedRecovery && writes == before && flags() == [false],
                      "Partial recovery must respect a manual change already seen during planning")
            }
            current = fixture([(app, false, [app, helper]), (other, false, [other]), (manual, false, [manual])])
            try! partial.restore()
            check(flags() == [true, false, false] && !partial.active,
                  "Only the previously missing group belongs to the remaining recovery record")
        }

        // A compare failure before the write cannot give Tuckbar ownership
        // of an externally disabled row.
        current = fixture(all)
        let conflict = NativeSession(journalURL: journal, read: { current }) { _, _ in
            current = fixture([(app, true, [app, helper]), (other, false, [other]), (manual, false, [manual])])
            throw NativeSession.Error.conflict
        }
        do { try conflict.apply([other], owners: owners); fatalError("unexpected overwrite") }
        catch { check(!conflict.active && flags() == [true, false, false], "Conflict rolls back the staged claim") }
        try! make().restore()
        check(flags() == [true, false, false], "A later launch leaves external changes alone")

        // A reader can also observe a concurrent edit between planning and
        // the compare-and-replace callback. It must not issue a replacement.
        current = fixture(all)
        var reads = 0
        let preflight = NativeSession(journalURL: journal, read: {
            reads += 1
            if reads == 2 {
                current = fixture([(app, true, [app, helper]), (other, false, [other]), (manual, false, [manual])])
            }
            return current
        }, replace: { _, _ in fatalError("preflight conflict reached the writer") })
        do { try preflight.apply([other], owners: owners); fatalError("preflight conflict ignored") }
        catch { check(!preflight.active && flags() == [true, false, false], "Preflight cannot claim an external edit") }

        testCompareOverrides(in: root)
        testOrganizerOverride(in: root)
        testReveal(in: root)
        testJournalChanges(in: root)

        // Never follow an unexpected path to another file as an undo journal.
        let target = root.appendingPathComponent("unrelated.json")
        try! originalJournal.write(to: target)
        try! FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try! FileManager.default.createSymbolicLink(at: journal, withDestinationURL: target)
        let linked = make()
        do { try linked.restore(); fatalError("linked journal must be rejected") }
        catch { check(linked.recoveryPending && (try? Data(contentsOf: target)) == originalJournal,
                      "A symlink cannot supply recovery claims") }
        try! FileManager.default.removeItem(at: journal)

        let damaged = Data("not a journal".utf8)
        try! damaged.write(to: journal)
        try! FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: journal.path)
        let unknown = make()
        let beforeDamage = writes
        do { try unknown.apply([app, helper], owners: owners); fatalError("corrupt journal must block") }
        catch { check(unknown.recoveryPending && writes == beforeDamage && (try? Data(contentsOf: journal)) == damaged,
                      "Unreadable undo data is never replaced or discarded") }

        print("Native session passed \(checks) checks")
    }

    // A concurrent change can first become visible at the last comparison.
    // Simulate quitting immediately after that conflict, then restarting
    // after the user has deliberately disabled the same switch again.
    private static func testCompareOverrides(in root: URL) {
        enum Action: CaseIterable { case acquire, quit, reveal, returnIcon }
        let one = "org.example.first", two = "org.example.second"
        var failures = [String]()
        func exercise(_ action: Action, atWrite: Bool) {
            let stage = atWrite ? "backend" : "comparison"
            let url = root.appendingPathComponent("compare-\(action).json")
            func rows(_ first: Bool, _ second: Bool) -> Data {
                fixture([(one, first, [one]), (two, second, [two])])
            }
            var current = rows(true, true)
            let replace: (Data, Data) throws -> Void = { old, new in
                guard current == old else { throw NativeSession.Error.conflict }
                current = new
            }
            let ownedSecond = action == .quit || action == .reveal
            do {
                var compares = 0, comparing = false
                let session = NativeSession(journalURL: url, read: {
                    if comparing {
                        compares += 1
                        if !atWrite && compares == 2 { current = rows(true, !ownedSecond) }
                    }
                    return current
                }, replace: { old, new in
                    if comparing && atWrite {
                        current = rows(true, !ownedSecond)
                        throw NativeSession.Error.conflict
                    }
                    try replace(old, new)
                })
                try! session.apply(action == .acquire ? [one] : [one, two], owners: [:])
                if action == .returnIcon { try! session.revealOnly(two) }
                comparing = true
                do {
                    switch action {
                    case .acquire: try session.apply([one, two], owners: [:])
                    case .quit: try session.restore()
                    case .reveal: try session.revealOnly(two)
                    case .returnIcon: try session.hideAgain(two)
                    }
                    fatalError("Expected a concurrent change at the comparison")
                } catch {
                    check(error as? NativeSession.Error == .conflict, "Reject the stale write")
                }
                if session.hidden.contains(one) { failures.append("\(action) \(stage): stale hidden owner") }
            }
            current = rows(false, !ownedSecond)
            let restart = NativeSession(journalURL: url, read: { current }, replace: replace)
            try! restart.restore()
            let list = try! PropertyListSerialization.propertyList(from: current, format: nil) as! [[String: Any]]
            let flags = list.compactMap { $0["isAllowed"] as? Bool }
            if flags != [false, true] { failures.append("\(action) \(stage): restored \(flags), expected [false, true]") }
            check(!restart.active, "No stale recovery record after restoring independent switches")
        }
        for action in Action.allCases {
            exercise(action, atWrite: false)
            exercise(action, atWrite: true)
        }
        if !failures.isEmpty {
            print("FAIL: manual re-enable observed during compare", failures)
            exit(1)
        }
        // The old process died after the write, before committing the
        // staged journal. A user then finishes recovery during our check.
        let url = root.appendingPathComponent("interrupted.json")
        let initial = fixture([(one, true, [one])])
        var current = initial
        do {
            let interrupted = NativeSession(journalURL: url, read: { current }) { _, next in
                current = next
                throw NSError(domain: "interrupted", code: 1)
            }
            do { try interrupted.apply([one], owners: [:]); fatalError("Expected an interrupted write") }
            catch { check(interrupted.recoveryPending && current != initial, "Preserve a staged write") }
        }
        var reads = 0
        let recovering = NativeSession(journalURL: url, read: {
            reads += 1
            if reads == 2 { current = initial }
            return current
        }, replace: { _, _ in fatalError("Already restored externally") })
        do { try recovering.restore() }
        catch {
            print("FAIL: external restoration still reported as a failed recovery", error)
            exit(1)
        }
        check(!recovering.active && !FileManager.default.fileExists(atPath: url.path),
              "No outstanding recovery once every staged switch is enabled")
        try! recovering.apply([one], owners: [:])
        check(recovering.hidden.isEmpty, "A switch restored by the user stays visible")
    }

    // The organizer may be the only reader to observe a user re-enable
    // before the user disables the same switch again and Tuckbar restarts.
    private static func testOrganizerOverride(in root: URL) {
        let url = root.appendingPathComponent("organizer.json")
        let one = "org.example.first", two = "org.example.second"
        func rows(_ first: Bool, _ second: Bool) -> Data {
            fixture([(one, first, [one]), (two, second, [two])])
        }
        var current = rows(true, true)
        var writes = 0
        func make() -> NativeSession {
            NativeSession(journalURL: url, read: { current }) { expected, next in
                precondition(current == expected)
                current = next
                writes += 1
            }
        }
        let owners = [one: one, two: two]
        var offered: Set<String>, hidden: Set<String>
        do {
            let session = make()
            try! session.apply(Set(owners.keys), owners: owners)
            current = rows(true, false)
            offered = try! session.availableForOrganizer(owners: owners)
            hidden = session.hidden
            check(writes == 1, "Opening the organizer never writes any system switch")
            withExtendedLifetime(session) {}
        }
        current = rows(false, false)
        try! make().restore()
        let list = try! PropertyListSerialization.propertyList(from: current, format: nil) as! [[String: Any]]
        let flags = list.compactMap { $0["isAllowed"] as? Bool }
        guard flags == [false, true] else {
            print("FAIL: restart after organizer observed manual re-enable restored", flags, "expected [false, true]")
            exit(1)
        }
        check(writes == 2 && hidden == [two] && offered == [one, two],
              "Release observed manual overrides while allowing an explicit move back")

        current = rows(true, true)
        let first = make()
        try! first.apply([one], owners: owners)
        current = rows(true, true)
        _ = try! first.availableForOrganizer(owners: owners)
        let second = make()
        do {
            try second.apply([two], owners: owners)
            try second.restore()
        } catch {
            print("FAIL: an idle organizer kept the session lock after the last manual re-enable", error)
            exit(1)
        }
        check(!first.active && !second.active, "Release the directory lock with the final undo record")
    }

    private static func testReveal(in root: URL) {
        let url = root.appendingPathComponent("click.json")
        let app = "com.test.app", helper = "com.test.helper", other = "com.test.other"
        let manual = "com.test.manual", host = "com.test.host", child = "com.test.child"
        let owners = [helper: app, child: host]
        let desired: Set<String> = [app, helper, other, child, manual]
        func rows(_ group: Bool, _ target: Bool, _ sibling: Bool, _ outside: Bool = false) -> Data {
            fixture([(app, group, [app, helper]), (other, target, [other]),
                     (host, sibling, [child]), (manual, outside, [manual])])
        }
        func flags(_ data: Data) -> [Bool] {
            let list = try! PropertyListSerialization.propertyList(from: data, format: nil) as! [[String: Any]]
            return list.compactMap { $0["isAllowed"] as? Bool }
        }
        func committed() -> Set<String> {
            let bytes = try! Data(contentsOf: url)
            let fields = try! JSONSerialization.jsonObject(with: bytes) as! [String: Any]
            let saved = fields["committed"] as! [[String: Any]]
            return Set(saved.map { $0["owner"] as! String })
        }
        var current = rows(true, true, true)
        var writes: [[Bool]] = []
        var reads = 0
        let replace: (Data, Data) throws -> Void = { old, new in
            guard current == old else { fatalError("Unexpected stale replacement") }
            writes.append(flags(new))
            current = new
        }
        func make() -> NativeSession {
            NativeSession(journalURL: url, read: { reads += 1; return current }, replace: replace)
        }
        do {
            let session = make()
            check(!session.canRevealOnly(other) && !(try! session.revealOnly(other)), "An idle click does nothing")
            try! session.apply(desired, owners: owners)
            check(writes == [[false, false, false, false]], "Only eligible enabled switches claimed")
            check(session.canRevealOnly(other) && session.canRevealOnly(child), "Exact singleton and helper are eligible")
            check(session.singleOwner(for: child) == host && session.singleOwner(for: app) == nil,
                  "Only a singleton has an exact switch owner")
            let count = reads
            for id in [app, helper, host, manual, other.uppercased(), "unknown"] {
                check(!session.canRevealOnly(id) && !(try! session.revealOnly(id)), "Reject grouped or unclaimed item \(id)")
            }
            check(reads == count && writes.count == 1, "Ineligible clicks perform no preference I/O")
            check(try! session.revealOnly(other), "Reveal a single claimed switch")
            check(writes.dropFirst() == [[false, true, false, false]], "No intermediate restore-all or second replacement")
            check(session.hidden == [app, helper, child] && committed() == [app, host],
                  "Remaining claims and hidden IDs survive the click")
            check(!session.canRevealOnly(other) && !(try! session.revealOnly(other)), "Repeated click is a no-op")
            try! session.apply(desired, owners: owners)
            check(writes.count == 3 && flags(current) == [false, false, false, false],
                  "A deliberate reveal can be tucked again without reopening other apps")
            check(try! session.revealOnly(child), "Exact helper-only switch can be opened")
            check(session.singleOwner(for: child) == host && !session.canRevealOnly(child),
                  "A temporary release keeps the exact enclosing owner without authorizing a second reveal")
            check(flags(current) == [false, false, true, false] && committed() == [app, other],
                  "A helper click releases its own enclosing switch alone")
            try! session.restore()
        }
        do {
            // A prior claim may have been enabled by the user before a click.
            let session = make()
            try! session.apply(desired, owners: owners)
            current = rows(true, false, false)
            check(try! session.revealOnly(other), "An independent manual override does not block a safe click")
            check(flags(current) == [true, true, false, false] && session.hidden == [child] && committed() == [host],
                  "Drop external re-enables without flipping them")
            try! session.apply(desired, owners: owners)
            check(flags(current) == [true, false, false, false], "Preserve manual override during the ordinary re-hide")
            current = rows(true, true, false)
            let before = writes.count
            check(!(try! session.revealOnly(other)) && writes.count == before, "Already re-enabled target is never written")
            check(!session.canRevealOnly(other) && session.hidden == [child] && committed() == [host],
                  "Manual target is released from the journal")
            try! session.apply(desired, owners: owners)
            check(writes.count == before && session.hidden == [child], "Manual target remains held")
            check(try! session.revealOnly(child), "Final singleton can be opened")
            check(session.active && !FileManager.default.fileExists(atPath: url.path), "Only the temporary marker remains")
            check(try! session.hideAgain(child), "Re-hide even the sole temporarily visible helper")
            check(flags(current) == [true, true, false, false] && committed() == [host], "Only the selected helper is tucked again")
            check(try! session.revealOnly(child), "Open the sole helper once more")
            try! session.restore()
            check(!session.active && !(try! session.hideAgain(child)), "Quit or pause cancels a pending sole re-hide")
        }
        do {
            let session = make()
            try! session.apply(desired, owners: owners)
            let before = writes.count
            current = fixture([(app, false, [app, helper]), (other, false, [other, "com.test.extra"]),
                               (host, false, [child]), (manual, false, [manual])])
            check(!(try! session.revealOnly(other)) && writes.count == before, "New target member blocks a stale click")
            check(!session.canRevealOnly(other), "Stop offering a stale target after the fresh read")
            current = rows(false, false, false)
            try! session.apply(desired, owners: owners)
            current = fixture([(app, false, [app]), (other, false, [other]),
                               (host, false, [child]), (manual, false, [manual])])
            check(!(try! session.revealOnly(other)) && writes.count == before, "Unresolved unrelated row never triggers recovery on click")
            check(committed() == [app, other, host] && !session.recoveryPending, "Ambiguous click preserves prior undo data")
            current = fixture([(host, false, [child]), (manual, true, [manual]),
                               (other, false, [other]), (app, false, [helper, app])])
            check(try! session.revealOnly(other), "Reordered switches and members rebase correctly")
            check(flags(current) == [false, true, true, false] && committed() == [app, host],
                  "No claim acquired for a newly enabled outside row")
            try! session.restore()
        }

        do {
            current = rows(true, true, true)
            let session = make()
            try! session.apply(desired, owners: owners)
            let before = writes.count
            check(try! session.revealOnly(other), "Start temporary reveal")
            check(!(try! session.hideAgain(child)) && !(try! session.revealOnly(child)),
                  "A second request cannot consume or replace a different pending reveal")
            check(try! session.hideAgain(other), "Finish the matching reveal")
            check(Array(writes.dropFirst(before)) == [[false, true, false, false], [false, false, false, false]],
                  "A complete click changes only its own switch in both directions")
            check(!(try! session.hideAgain(other)) && committed() == [app, host, other], "Late completion does nothing")
            check(try! session.revealOnly(child), "Open one helper for a temporary press")
            current = rows(true, false, true, true)
            check(try! session.hideAgain(child), "Manual overrides can be reconciled before a re-hide")
            check(flags(current) == [true, false, false, true] && committed() == [other, host],
                  "Preserve a manual enable and a newly enabled unclaimed app during re-hide")
            check(try! session.revealOnly(other), "Open another singleton")
            try! session.apply([child], owners: owners)
            check(!(try! session.hideAgain(other)) && flags(current) == [true, true, false, true],
                  "An ordinary selection consumes the outstanding marker")
            try! session.restore()
        }
        do {
            current = rows(true, true, true)
            let session = make()
            try! session.apply(desired, owners: owners)
            current = rows(true, true, true)
            try! session.apply(desired, owners: owners)
            check(!session.active, "All manual enables have relinquished their claims")
            let organizerOwners = [app: app, helper: app, other: other, child: host, manual: manual]
            let beforePreview = writes.count
            check(try! session.availableForOrganizer(owners: organizerOwners) == [child, other],
                  "Only the exact singletons can be moved after an external re-enable")
            check(writes.count == beforePreview && !session.active && !FileManager.default.fileExists(atPath: url.path),
                  "Previewing holds does not write, acquire or release a switch")
            current = fixture([(app, true, [app]), (other, false, [other]), ("com.test.new", true, [child])])
            check(try! session.availableForOrganizer(owners: [app: app, other: other, child: "com.test.new"]).isEmpty,
                  "A former group, externally disabled switch or reassigned helper cannot be reset by a drag")
            current = rows(true, true, true)
            session.resetHold(for: child, owner: other)
            session.resetHold(for: other.uppercased(), owner: other)
            session.resetHold(for: helper, owner: app)
            try! session.apply(desired, owners: owners)
            check(flags(current) == [true, true, true, false], "Wrong owner, case or grouped members cannot clear a hold")
            session.resetHold(for: child, owner: host)
            try! session.apply(desired, owners: owners)
            check(flags(current) == [true, true, false, false] && committed() == [host],
                  "Explicitly moving a helper releases exactly its previous switch")
            session.resetHold(for: other, owner: other)
            try! session.apply(desired, owners: owners)
            check(flags(current) == [true, false, false, false], "Independent holds survive an exact reset")
            try! session.restore()
        }

        do {
            // If the original process disappears while a singleton is
            // temporarily revealed, the switch stays enabled and becomes an
            // explicit organizer choice. It must not be hidden again by a
            // later refresh.
            current = rows(true, true, true)
            let session = make()
            try! session.apply(desired, owners: owners)
            check(try! session.revealOnly(other), "Start a singleton reveal for process replacement")
            session.cancelTemporaryReveal(other)
            check(!(try! session.hideAgain(other)) && flags(current) == [false, true, false, false],
                  "A cancelled temporary reveal is never automatically re-hidden")
            let available = try! session.availableForOrganizer(owners: [app: app, helper: app,
                                                                          other: other, child: host,
                                                                          host: host, manual: manual])
            check(available == [other], "A cancelled singleton can be retried while shared owners remain locked")
            let before = writes.count
            try! session.apply(desired, owners: owners)
            check(writes.count == before && flags(current) == [false, true, false, false],
                  "Merely opening the organizer does not cancel the safety hold")
            session.resetHold(for: other, owner: other)
            try! session.apply(desired, owners: owners)
            check(writes.count == before + 1 && flags(current) == [false, false, false, false],
                  "A deliberate reset can return the cancelled singleton without affecting other switches")
            try! session.restore()
            check(!session.active && flags(current) == [true, true, true, false],
                  "Restoring after a cancelled reveal releases only Tuckbar claims")
        }

        for replacement in [
            fixture([(app, false, [app, helper]), (other, false, [other]), ("com.test.new", true, [child])]),
            fixture([(app, false, [app, helper]), (other, false, [other]), (host, true, [child, "com.test.extra"])]),
            fixture([(app, false, [app, helper]), (other, false, [other])]),
            fixture([(app, false, [app]), (other, false, [other]), (host, true, [child])]),
            rows(false, false, false)
        ] {
            current = rows(true, true, true)
            let session = make()
            try! session.apply(desired, owners: owners)
            try! session.revealOnly(child)
            current = replacement
            let before = writes.count
            check(!(try! session.hideAgain(child)) && writes.count == before && current == replacement,
                  "Re-hide refuses changed owners, groups, missing claims and external disables")
            check(committed() == [app, other], "No claim acquired during refused re-hide")
            current = rows(false, false, false)
            check(!(try! session.hideAgain(child)), "Expired temporary markers cannot authorize a later attempt")
            try! session.restore()
            check(flags(current) == [true, true, false, false], "The refused target is excluded from recovery")
        }

        enum Interruption: CaseIterable { case preflight, conflict, beforeWrite, afterWrite }
        for failure in Interruption.allCases {
            current = rows(true, true, true)
            do {
                var finishing = false, comparisons = 0
                let session = NativeSession(journalURL: url, read: {
                    if finishing {
                        comparisons += 1
                        if failure == .preflight && comparisons == 2 { current = rows(false, false, false) }
                    }
                    return current
                }, replace: { old, new in
                    guard finishing else { try replace(old, new); return }
                    check(failure != .preflight, "A stale re-hide never reaches the writer")
                    if failure == .conflict {
                        current = rows(false, false, false)
                        throw NativeSession.Error.conflict
                    }
                    if failure == .afterWrite { try replace(old, new) }
                    throw NSError(domain: "interrupted", code: 1)
                })
                try! session.apply(desired, owners: owners)
                try! session.revealOnly(other)
                finishing = true
                do { try session.hideAgain(other); fatalError("Interrupted re-hide accepted") }
                catch {
                    let uncertain = failure == .beforeWrite || failure == .afterWrite
                    check(session.recoveryPending == uncertain && committed() == [app, host],
                          "Known no-write re-hide rolls back and unknown outcomes remain staged")
                }
                check(flags(current) == [false, failure == .beforeWrite, false, false] && !(try! session.hideAgain(other)),
                      "A failed re-hide never changes an unrelated switch or retries")
            }
            let restart = make()
            try! restart.restore()
            check(flags(current) == [true, failure == .beforeWrite || failure == .afterWrite, true, false],
                  "Recover an uncertain re-hide while preserving an independent external disable")
        }

        do {
            current = rows(true, true, true)
            var recovering = false
            let session = NativeSession(journalURL: url, read: { current }) { old, new in
                if recovering { throw NativeSession.Error.conflict }
                try replace(old, new)
            }
            try! session.apply(desired, owners: owners)
            current = rows(true, false, false)
            recovering = true
            do { try session.restore(); fatalError("Recovery conflict ignored") }
            catch { check(session.recoveryPending && committed() == [other, host],
                          "Recovery drops a manual re-enable before a failed write") }
            current = rows(false, false, false)
            recovering = false
            try! session.restore()
            check(flags(current) == [false, true, true, false], "A later recovery preserves the user's new disable")
        }

        for backend in [false, true] {
            current = rows(true, true, true)
            var clicking = false, attempts = 0, comparisons = 0
            let session = NativeSession(journalURL: url, read: {
                if clicking {
                    comparisons += 1
                    if !backend && comparisons == 2 { current = rows(false, false, false, true) }
                }
                return current
            }, replace: { old, new in
                if clicking {
                    attempts += 1
                    current = rows(false, false, false, true)
                    throw NativeSession.Error.conflict
                }
                try replace(old, new)
            })
            try! session.apply(desired, owners: owners)
            let before = writes.count
            clicking = true
            do { try session.revealOnly(other); fatalError("Stale click accepted") }
            catch { check(error as? NativeSession.Error == .conflict, "Click conflict propagated") }
            check(attempts == (backend ? 1 : 0) && writes.count == before && flags(current) == [false, false, false, true],
                  "Preflight or backend conflict preserves the external edit")
            check(!session.recoveryPending && session.canRevealOnly(other) && committed() == [app, other, host],
                  "Known no-write conflict leaves the original claims intact")
            clicking = false
            try! session.restore()
        }

        for afterWrite in [false, true] {
            current = rows(true, true, true)
            do {
                var clicking = false
                let session = NativeSession(journalURL: url, read: { current }) { old, new in
                    if !clicking || afterWrite { try replace(old, new) }
                    if clicking { throw NSError(domain: "interrupted", code: 1) }
                }
                try! session.apply(desired, owners: owners)
                current = rows(true, false, false)
                clicking = true
                do { try session.revealOnly(other); fatalError("Interrupted click accepted") }
                catch { check(session.recoveryPending && session.hidden.isEmpty, "Uncertain click suppresses further activations") }
                check(flags(current) == [true, afterWrite, false, false] && committed() == [other, host],
                      "No other app is written while a click is interrupted")
                let before = writes.count
                check(!(try! session.revealOnly(child)) && writes.count == before, "An interrupted click cannot start recovery")
            }
            // The externally enabled row was subsequently disabled by the user.
            current = rows(false, afterWrite, false)
            let restart = make()
            check(!restart.canRevealOnly(other) && !(try! restart.revealOnly(other)), "Restart waits for explicit recovery")
            try! restart.restore()
            check(flags(current) == [false, true, true, false] && !restart.active,
                  "A later recovery restores only the claims that still belonged to this session")
        }
    }

    private static func testJournalChanges(in root: URL) {
        let app = "com.test.app"
        let url = root.appendingPathComponent("safety.json")
        var current = fixture([(app, true, [app])])
        var writes = 0
        func make(_ path: URL) -> NativeSession {
            NativeSession(journalURL: path, read: { current }) { old, new in
                guard old == current else { throw NativeSession.Error.conflict }
                writes += 1
                current = new
            }
        }
        let session = make(url)
        try! session.apply([app], owners: [:])
        let original = try! Data(contentsOf: url)
        let damaged = Data("invalid".utf8)
        try! damaged.write(to: url)
        do { try session.revealOnly(app); fatalError("Corrupted journal overwritten") }
        catch { check(writes == 1 && (try? Data(contentsOf: url)) == damaged, "Refuse a damaged active journal") }
        try! original.write(to: url)
        try! session.restore()
        let link = root.appendingPathComponent("alias")
        try! FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        let aliased = make(link.appendingPathComponent("safety.json"))
        do { try aliased.apply([app], owners: [:]); fatalError("Linked journal directory accepted") }
        catch { check(writes == 2 && !FileManager.default.fileExists(atPath: url.path), "A linked directory receives no claims") }

        let duplicate = #"{"version":1,"committed":[],"staged":[{"owner":"com.test.app","members":["com.test.app"]},{"owner":"com.test.app","members":["com.test.app"]}]}"#
        for bytes in [Data(duplicate.utf8), Data(repeating: 32, count: 2 * 1024 * 1024 + 1)] {
            try! bytes.write(to: url)
            try! FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            let invalid = make(url)
            do { try invalid.restore(); fatalError("Malformed journal accepted") }
            catch { check(invalid.recoveryPending && writes == 2 && (try? Data(contentsOf: url)) == bytes,
                          "Duplicate and oversized recovery records must never authorize a write") }
        }
    }

    static func main() { run() }
}
