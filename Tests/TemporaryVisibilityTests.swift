
// Compiled with Visibility.swift and no Objective-C bridge. All host,
// workspace and permission calls below stay inside this test process.
@MainActor
private final class NSWorkspace {
    struct Application {
        let bundleIdentifier: String?
        let isTerminated: Bool
    }
    static let shared = NSWorkspace()
    var runningApplications: [Application] {
        reads += 1
        return running.map { Application(bundleIdentifier: $0, isTerminated: terminated.contains($0)) }
    }
    var running: Set<String> = []
    var terminated: Set<String> = []
    var reads = 0
}

// Workspace enumeration and the per-bundle lookup can briefly disagree.
// Keep both lookups synthetic, including a PID reused by a different launch.
@MainActor
private struct NSRunningApplication {
    static var matches: [Self] = []
    static var current: Self?
    static var queries: [String] = []
    let bundleIdentifier: String?
    let isTerminated: Bool
    var processIdentifier: pid_t { 41 }
    private let launch: UUID

    init(_ id: String, terminated: Bool = false) {
        launch = UUID()
        bundleIdentifier = id
        isTerminated = terminated
    }
    init?(processIdentifier: pid_t) {
        guard let app = Self.current, app.processIdentifier == processIdentifier else { return nil }
        self = app
    }
    func isEqual(_ other: Self) -> Bool { launch == other.launch }
    static func runningApplications(withBundleIdentifier id: String) -> [Self] {
        queries.append(id)
        return matches
    }
}

@MainActor
private func AXIsProcessTrusted() -> Bool { TBMenuVisibility.trusted }

@MainActor
private final class TBMenuVisibility {
    static var supported = true
    static var trusted = true
    static var requests: [TBMenuVisibility] = []
    static var last: TBMenuVisibility { requests.last! }
    static var active: [TBMenuVisibility] { requests.filter { $0.live } }
    static var releases = 0
    var live = false
    var invalidated = false
    private(set) var allowed = Set<String>()
    private var completion: (@MainActor (NSError?) -> Void)?

    func showOnlyBundles(_ identifiers: [String], completion: @escaping @MainActor (NSError?) -> Void) {
        precondition(identifiers == Set(identifiers).sorted() && self.completion == nil)
        allowed = Set(identifiers)
        self.completion = completion
        Self.requests.append(self)
    }

    func reply(_ success: Bool = true) {
        if success && !invalidated { live = true }
        // Deliberately deliver late replies, even after cancellation.
        completion?(success ? nil : NSError(domain: "test", code: 1))
    }

    func invalidate() {
        precondition(!invalidated)
        let wasLive = live
        live = false
        invalidated = true
        if wasLive && Self.active.isEmpty { Self.releases += 1 }
    }
}

private extension Visibility {
    func expireForTest() { timeout!.perform() }
}

@main
@MainActor
private enum TemporaryVisibilityTests {
    static var checks = 0
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        guard condition() else { fatalError("Visibility: \(message)") }
    }

    static func main() {
        typealias Host = TBMenuVisibility
        let workspace = NSWorkspace.shared
        let target = "test.app", other = "test.sentinel", pinned = "test.pin"
        let pair: Set<String> = [target, other]
        let pins = MenuBarPins(saved: [pinned])
        let filter = Visibility()
        var replies: [Bool] = []
        let record: (Bool) -> Void = { replies.append($0) }
        let obsolete: (Bool) -> Void = { _ in fatalError("A superseded callback ran") }
        func expect(_ value: Bool, _ reason: String) {
            check(replies == [value], reason)
            replies.removeAll()
        }
        func only(_ handle: Host, hidden: Set<String>, exposed: String?) {
            check(Host.active.count == 1 && Host.active.first === handle, "One active assertion")
            check(filter.isFiltering && filter.hidden == hidden, "Committed hidden set")
            check(filter.temporaryBundle == exposed, "Current temporary exception")
            check(Host.releases == 0, "No interval without a filter during replacement")
        }
        func apply(_ hidden: Set<String>, _ done: @escaping (Bool) -> Void) {
            filter.apply(hidden, keeping: pins, completion: done)
        }

        workspace.running = pair.union([pinned, "test.visible"])
        filter.revealTemporarily(target, completion: record)
        expect(false, "Needs an active filter")
        filter.endTemporaryReveal(completion: record)
        expect(true, "Ending an absent reveal succeeds")
        apply(pair, obsolete)
        let original = Host.last
        apply(pair, record)
        check(Host.requests.count == 1, "Identical normal requests coalesce")
        filter.revealTemporarily(target) { allowed in check(!allowed, "No reveal during normal staging") }
        original.reply()
        expect(true, "Initial filter")
        only(original, hidden: pair, exposed: nil)
        check(original.allowed.contains(pinned) && original.allowed.isDisjoint(with: pair), "Pin and hidden group")
        let initialReads = workspace.reads
        workspace.running.insert("test.newcomer")
        for invalid in [pinned, "test.visible", "test.unknown", "com.apple.clock", ""] {
            filter.revealTemporarily(invalid, completion: record)
            expect(false, "Reject an unhidden bundle")
        }
        Host.trusted = false
        filter.revealTemporarily(target, completion: record)
        expect(false, "Require trust before staging")
        Host.trusted = true
        check(Host.requests.count == 1, "Rejected requests never reach the host")

        filter.revealTemporarily(target, completion: record)
        let showing = Host.last
        check(showing.allowed == original.allowed.union([target]), "Admit just the selected bundle")
        only(original, hidden: pair, exposed: target)
        filter.revealTemporarily(other) { allowed in check(!allowed, "No overlapping reveal") }
        showing.reply()
        expect(true, "Reveal completed")
        only(showing, hidden: [other], exposed: target)
        filter.revealTemporarily(other, completion: record)
        expect(false, "Cannot stack exceptions")
        filter.endTemporaryReveal(completion: obsolete)
        let returning = Host.last
        filter.endTemporaryReveal(completion: record)
        check(Host.last === returning && returning.allowed == original.allowed, "Exact restoration, one request")
        only(showing, hidden: [other], exposed: target)
        returning.reply()
        expect(true, "Restore completed")
        only(returning, hidden: pair, exposed: nil)
        check(workspace.reads == initialReads, "Temporary requests use the saved filter")

        filter.revealTemporarily(target, completion: obsolete)
        let cancelled = Host.last
        filter.endTemporaryReveal(completion: record)
        expect(true, "Cancel while showing")
        cancelled.reply()
        check(cancelled.invalidated && Host.last === cancelled, "Startup cancellation needs no replacement")
        only(returning, hidden: pair, exposed: nil)
        for failure in ["error", "timeout", "permission"] {
            filter.revealTemporarily(target, completion: record)
            let attempt = Host.last
            if failure == "permission" { Host.trusted = false }
            if failure == "timeout" { filter.expireForTest() }
            else { attempt.reply(failure != "error") }
            Host.trusted = true
            expect(false, "Reveal failure: \(failure)")
            attempt.reply()
            check(attempt.invalidated && replies.isEmpty, "Ignore a late reveal")
            only(returning, hidden: pair, exposed: nil)
        }

        filter.revealTemporarily(target, completion: record)
        let exposed = Host.last
        exposed.reply()
        expect(true, "Can reveal after earlier failures")
        for failure in ["error", "timeout", "permission"] {
            filter.endTemporaryReveal(completion: record)
            let attempt = Host.last
            check(attempt.allowed == original.allowed, "Retries retain the baseline")
            if failure == "permission" { Host.trusted = false }
            if failure == "timeout" { filter.expireForTest() }
            else { attempt.reply(failure != "error") }
            Host.trusted = true
            expect(false, "Restoration failure: \(failure)")
            attempt.reply()
            check(attempt.invalidated && replies.isEmpty, "Ignore a late restoration")
            only(exposed, hidden: [other], exposed: target)
        }
        filter.endTemporaryReveal(completion: record)
        Host.last.reply()
        expect(true, "Restore retry completed")
        only(Host.last, hidden: pair, exposed: nil)

        apply([target], record)
        Host.last.reply()
        expect(true, "Single hidden application")
        let single = Host.last
        filter.revealTemporarily(target, completion: record)
        check(Host.last.allowed == single.allowed.union([target]), "Single app also gets a replacement filter")
        Host.last.reply()
        expect(true, "Single app shown")
        only(Host.last, hidden: [], exposed: target)
        filter.endTemporaryReveal(completion: record)
        Host.last.reply()
        expect(true, "Single app hidden again")
        only(Host.last, hidden: [target], exposed: nil)

        filter.revealTemporarily(target, completion: obsolete)
        let pendingReveal = Host.last
        apply(pair, record)
        pendingReveal.reply()
        check(pendingReveal.invalidated && replies.isEmpty, "Normal apply supersedes a reveal")
        Host.last.reply()
        expect(true, "Updated filter wins")
        only(Host.last, hidden: pair, exposed: nil)
        filter.revealTemporarily(target, completion: record)
        Host.last.reply()
        expect(true, "Start final reveal")
        filter.endTemporaryReveal(completion: obsolete)
        let pendingHide = Host.last
        apply([other], record)
        expect(true, "User chooses a filter identical to the temporary one")
        pendingHide.reply()
        check(pendingHide.invalidated, "Stale hide cancelled")
        only(Host.active.first!, hidden: [other], exposed: nil)
        filter.revealTemporarily(other, completion: obsolete)
        let pendingQuit = Host.last
        filter.restore()
        pendingQuit.reply()
        check(!filter.isFiltering && filter.hidden.isEmpty && filter.temporaryBundle == nil, "Explicit release")
        check(Host.active.isEmpty && Host.releases == 1, "No stale callback revives a filter after quit")
        testOmittedOwner()
        testOmittedMeter()
        testTemporaryMeter()
        print("Temporary visibility passed \(checks) checks.")
    }

    private static func testTemporaryMeter() {
        typealias Host = TBMenuVisibility
        let target = "test.hidden", peer = "test.peer", other = "test.newcomer"
        let first = "com.bjango.istatmenus.first", second = "com.bjango.istatmenus.second"
        let filter = Visibility(), pair: Set = [target, peer]
        NSWorkspace.shared.running = pair
        filter.apply(pair, keeping: MenuBarPins()) { check($0, "Applied original filter") }
        Host.last.reply()
        let original = Host.last.allowed
        filter.rememberMeters([first, other])
        filter.revealTemporarily(target) { check($0, "Opened temporary exception") }
        let expanded = Host.last
        expanded.reply()
        filter.rememberMeters([second, other])
        filter.endTemporaryReveal { check($0, "Restored temporary exception") }
        let restored = Host.last
        restored.reply()
        guard expanded.allowed == original.union([first, target]),
              restored.allowed == original.union([first, second]) else {
            print("FAIL: temporary reveal lost a new meter, reveal=\(expanded.allowed.contains(first)), " +
                  "restore=\(restored.allowed.contains(second))")
            exit(1)
        }
        check(filter.hidden == pair && filter.temporaryBundle == nil && !filter.needsMeterRefresh,
              "Only meter exemptions survive the return to the saved filter")
        filter.restore()
    }

    private static func testOmittedMeter() {
        typealias Host = TBMenuVisibility
        let meter = "com.bjango.istatmenus.helper", other = "test.removable", target = "test.hidden"
        let workspace = NSWorkspace.shared
        workspace.terminated = []
        workspace.running = [meter, other, target]
        let filter = Visibility()
        func apply() {
            filter.apply([target], keeping: MenuBarPins()) { result in check(result, "Apply succeeded") }
        }
        apply()
        let first = Host.last
        workspace.running.remove(meter)
        apply()
        check(Host.last === first, "An omitted meter cannot interrupt a pending filter")
        first.reply()
        workspace.running.remove(other)
        apply()
        check(Host.last !== first && Host.last.allowed.contains(meter), "Keep an observed native meter visible")
        check(Host.last.allowed.isDisjoint(with: [target, other]), "Never remember ordinary apps as meters")
        Host.last.reply()
        filter.restore()
        apply()
        check(Host.last.allowed.contains(meter), "Retain the exemption across a host restart")
        Host.last.reply()
        filter.restore()
    }

    private static func testOmittedOwner() {
        typealias Host = TBMenuVisibility
        typealias App = NSRunningApplication
        let workspace = NSWorkspace.shared
        let filter = Visibility()
        let id = "test.target", visible = "test.visible", peer = "test.peer"
        let live = App(id)
        var replies: [Bool] = []
        func apply(_ ids: Set<String>) {
            filter.apply(ids, keeping: MenuBarPins()) { replies.append($0) }
        }
        workspace.running = [id, visible]
        App.matches = [live]
        App.current = live
        apply([id])
        Host.last.reply()
        let original = Host.last, releases = Host.releases
        check(App.queries.isEmpty, "No probes for listed targets")
        workspace.running.remove(id)
        apply([id])
        guard filter.hidden == [id], filter.isFiltering, Host.last === original,
              replies == [true, true], Host.releases == releases else {
            print("FAIL: identical request released a verified live owner on a workspace omission")
            exit(1)
        }
        check(App.queries == [id], "Probe only missing requested bundle identifiers")
        check(Visibility.runningTargets([id]) == [id], "Change detection agrees with the active filter")
        workspace.running.insert(peer)
        apply([id, peer])
        check(Host.last.allowed.contains(visible) && !Host.last.allowed.contains(id), "Retain a live omitted member")
        Host.last.reply()
        check(filter.hidden == [id, peer] && Host.releases == releases, "Replace the filter without a gap")
        App.queries.removeAll()
        apply([])
        check(!filter.isFiltering && App.queries.isEmpty, "An explicit release never probes or retains an owner")

        let dead = App(id, terminated: true), other = App("test.other")
        let writes = Host.requests.count
        for (found, current) in [(dead, dead), (other, other), (live, App(id)), (live, other), (live, nil)] {
            App.matches = [found]
            App.current = current
            apply([id])
            check(!filter.isFiltering && Host.requests.count == writes, "Reject stale, reused or mismatched owners")
            check(Visibility.runningTargets([id]).isEmpty, "Change detection rejects the same stale owner")
        }
        workspace.running.insert(id)
        apply([id])
        Host.last.reply()
        check(filter.isFiltering, "A fresh listed owner can be hidden")
        workspace.terminated = [id]
        App.matches = []
        apply([id])
        check(!filter.isFiltering && Host.active.isEmpty, "A confirmed exit releases the last claim")
    }
}
