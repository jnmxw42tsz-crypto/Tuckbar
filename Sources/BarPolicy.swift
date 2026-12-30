import Foundation

/// iStat's status process owns several live meters. They are the readout,
/// so they stay in their native slots instead of becoming numbered copies.
enum BarPolicy {
    // Keep one complete owner read within the shared discovery deadline.
    // Two buttons can require five successful replies of up to 80 ms.
    static let ownerReadLimit: TimeInterval = 0.40

    static func nativeMeter(_ identifier: String) -> Bool {
        let name = identifier.lowercased()
        return name == "com.bjango.istatmenus" || name.hasPrefix("com.bjango.istatmenus.")
    }

    // These app-owned popovers lose their menu bar anchor when filtered.
    // Reacquire the live original before dispatching the first action.
    static func needsVisibleAnchor(_ id: String) -> Bool {
        id == "com.cloudflare.1dot1dot1dot1.macos" || id == "com.jlcodes.cockpit-tools"
    }

    static func recentClick(_ timestamp: TimeInterval, now: TimeInterval) -> Bool {
        let age = now - timestamp
        return age.isFinite && (0...0.30).contains(age)
    }
}

/// Store only the user's exceptions. Keep them in the host allowlist even
/// while an app is closed so it can publish its first button on relaunch.
struct MenuBarPins {
    static let key = "PinnedMenuBarBundleIdentifiers"
    static let liveApps: Set<String> = ["com.openai.codex", "com.openai.chat", "com.tencent.xinWeChat"]
    enum GroupState { case off, mixed, on }
    private(set) var identifiers: Set<String>

    init(saved: [String] = []) {
        identifiers = Set(saved.filter(Self.canPin))
    }

    static func canPin(_ id: String) -> Bool {
        let name = id.lowercased()
        return !name.isEmpty && name.rangeOfCharacter(from: .whitespacesAndNewlines) == nil &&
            !name.hasPrefix("com.apple.") && name != "local.tuckbar.menudrawer" &&
            name != "com.surteesstudios.bartender" && !BarPolicy.nativeMeter(name)
    }

    var saved: [String] { identifiers.sorted() }

    func keepsVisible(_ id: String) -> Bool {
        BarPolicy.nativeMeter(id) || identifiers.contains(id)
    }

    /// A checkmark records a preference. Report a missing slot only for a
    /// verified extra whose current owner has no hosted button on any display.
    func missingSlots(for verified: [pid_t: String], running: [pid_t: String],
                      slots: [pid_t: Int], live: Bool) -> [pid_t: String] {
        guard live, !verified.isEmpty else { return [:] }
        let hosted = Set(slots.compactMap { pid, count in count > 0 ? running[pid] : nil })
        return verified.filter { pid, id in
            identifiers.contains(id) && running[pid] == id && !hosted.contains(id)
        }
    }

    func filter(requested: Set<String>, running: Set<String>, ownID: String)
        -> (hidden: Set<String>, allowed: Set<String>) {
        let hidden = requested.intersection(running).filter {
            // Only the controller's explicit Bartender divider exception
            // may bypass the same exclusions used by discovery and pins.
            (Self.canPin($0) || $0 == "com.surteesstudios.Bartender") &&
                !keepsVisible($0) && $0.caseInsensitiveCompare(ownID) != .orderedSame
        }
        var allowed = running.subtracting(hidden)
        allowed.formUnion(identifiers)
        allowed.formUnion(["com.bjango.istatmenus", "com.bjango.istatmenus.status", ownID])
        return (hidden, allowed)
    }

    /// A move is idempotent. A repeated drop cannot reverse the first one.
    @discardableResult
    mutating func setInDrawer(_ inDrawer: Bool, id: String) -> Bool {
        guard Self.canPin(id) else { return false }
        let old = identifiers
        if inDrawer { identifiers.remove(id) }
        else { identifiers.insert(id) }
        return identifiers != old
    }

    mutating func toggle(_ id: String) {
        guard Self.canPin(id) else { return }
        if !identifiers.insert(id).inserted { identifiers.remove(id) }
    }

    var groupState: GroupState {
        if identifiers.isDisjoint(with: Self.liveApps) { return .off }
        return identifiers.isSuperset(of: Self.liveApps) ? .on : .mixed
    }

    mutating func toggleLiveApps() {
        if groupState == .on { identifiers.subtract(Self.liveApps) }
        else { identifiers.formUnion(Self.liveApps) }
    }
}

/// Rotate through confirmed owners without keeping handles or queuing
/// retries for apps that have exited. Each visibility state has its own turn.
struct MenuOwnerSweep {
    private var last: pid_t = 0
    private var previous: [pid_t: String] = [:]

    mutating func next(_ owners: [pid_t: String], confirming: Set<pid_t> = [], limit: Int = 4) -> [pid_t: String] {
        let ids = owners.keys.sorted()
        guard limit > 0, !ids.isEmpty else { self = Self(); return [:] }
        let start = ids.firstIndex { $0 > last } ?? 0
        var selected: [pid_t: String] = [:]
        // A missing visible button needs two consecutive readings. Rotating
        // away after the first one could leave a stale control indefinitely.
        for pid in ids where confirming.contains(pid) {
            if selected.count == limit { break }
            selected[pid] = owners[pid]
        }
        // Newly launched helpers often add a sibling just after the first
        // one is tucked. Reserve half the remaining budget for older owners.
        let early = selected.count + (limit - selected.count) / 2
        for pid in ids.reversed() where previous[pid] != owners[pid] {
            if selected.count == early { break }
            selected[pid] = owners[pid]
        }
        previous = owners
        for offset in ids.indices {
            if selected.count == limit { break }
            let pid = ids[(start + offset) % ids.count]
            selected[pid] = owners[pid]
            last = pid
        }
        return selected
    }
}

/// A crowded bar may advertise a running app's slots but expose no button
/// on any display. Wait for two ordinary scans to agree before reading the
/// owner's extras. Never restart the allowance on another layout change.
struct PlaceholderRecovery {
    struct Owner: Equatable {
        let pid: pid_t
        let bundleID: String
        let count: Int

        func accepts(owners: [pid_t: String], slots: [pid_t: Int], buttons: Int) -> Bool {
            owners[pid] == bundleID && owners.values.filter { $0 == bundleID }.count == 1 &&
                slots[pid] == count && count > 0 && buttons == count
        }
    }

    private var initial = Set<pid_t>()
    private var observed: [pid_t: Owner] = [:]
    private var attempts: [pid_t: Int] = [:]
    var hasUntriedOwners: Bool { observed.keys.contains { attempts[$0] == nil } }

    mutating func begin(_ running: Set<pid_t>) {
        initial = running
        observed.removeAll()
        attempts = attempts.filter { running.contains($0.key) }
    }

    mutating func retain(_ running: Set<pid_t>) {
        initial.formIntersection(running)
        observed = observed.filter { initial.contains($0.key) }
        attempts = attempts.filter { initial.contains($0.key) }
    }

    func sample(owners: [pid_t: String], slots: [pid_t: Int], live: Bool,
                known: Set<pid_t>, excluding excluded: Set<String>) -> [pid_t: Owner] {
        guard live else { return [:] }
        var result: [pid_t: Owner] = [:]
        let bundles = Dictionary(grouping: owners.values, by: { $0 })
        for (pid, id) in owners {
            guard pid > 0, initial.contains(pid), !known.contains(pid), !excluded.contains(id),
                  attempts[pid, default: 0] < 2, MenuBarPins.canPin(id), bundles[id]?.count == 1,
                  let count = slots[pid], (1...64).contains(count) else { continue }
            result[pid] = Owner(pid: pid, bundleID: id, count: count)
        }
        return result
    }

    func ready(_ sample: [pid_t: Owner]) -> [Owner] {
        let stable = sample.values.filter { observed[$0.pid] == $0 && attempts[$0.pid, default: 0] < 2 }
        return Array(stable.sorted {
            let lhs = attempts[$0.pid, default: 0], rhs = attempts[$1.pid, default: 0]
            return lhs == rhs ? $0.pid < $1.pid : lhs < rhs
        }.prefix(2))
    }

    mutating func completed(_ reads: [Owner], observing sample: [pid_t: Owner]) {
        for read in reads where initial.contains(read.pid) { attempts[read.pid, default: 0] += 1 }
        observed = sample.filter { initial.contains($0.key) }
    }
}

/// A new app may publish its first extra well after launch. Use per-launch
/// deadlines so an unrelated burst of host events cannot exhaust its budget.
struct PendingMenuProbes {
    private static let offsets: [TimeInterval] = [0, 3, 7, 12, 18]
    struct Request: Equatable {
        let pid: pid_t
        let bundleID: String
        fileprivate let started: TimeInterval
        fileprivate var attempt = 0
        fileprivate var due: TimeInterval { started + PendingMenuProbes.offsets[attempt] }

        func readBudget(remaining: TimeInterval) -> TimeInterval? {
            // Leave a slow neighbor due for a fresh scan. Spending every
            // retry on a fraction of the budget can lose the app forever.
            let required = attempt == 0 ? 0.24 : BarPolicy.ownerReadLimit
            return remaining >= required ? required : nil
        }
    }
    private var owners: [pid_t: Request] = [:]
    private(set) var pendingPins = Set<String>()
    var nextDeadline: TimeInterval? { owners.values.map(\.due).min() }
    func contains(_ pid: pid_t) -> Bool { owners[pid] != nil }

    // A change made while paused must get a fresh retry window on resume.
    // On startup, pass the saved pins without a previous selection.
    mutating func notePins(_ pins: MenuBarPins, replacing old: MenuBarPins = MenuBarPins()) {
        pendingPins.formUnion(old.identifiers.symmetricDifference(pins.identifiers))
    }

    mutating func recover(_ running: [(pid_t, String, URL)], skipping known: Set<pid_t>,
                          at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        for (pid, id, url) in running where pendingPins.contains(id) && !known.contains(pid) {
            add(pid: pid, bundleID: id, url: url, at: now)
        }
        pendingPins.removeAll()
    }

    func ready(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [Request] {
        let due = owners.values.filter { $0.due <= now }.sorted {
            if $0.due != $1.due { return $0.due < $1.due }
            if $0.started != $1.started { return $0.started < $1.started }
            return $0.pid < $1.pid
        }
        return Array(due.prefix(4))
    }

    mutating func add(pid: pid_t, bundleID: String, url: URL,
                      at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard pid > 0, now.isFinite, MenuBarPins.canPin(bundleID), url.isFileURL,
              url.pathExtension == "app", !url.standardizedFileURL.path.hasPrefix("/System/"),
              owners[pid]?.bundleID != bundleID else { return }
        owners[pid] = Request(pid: pid, bundleID: bundleID, started: now)
    }

    mutating func retain(_ running: Set<pid_t>) {
        owners = owners.filter { running.contains($0.key) }
    }

    mutating func discovered(pid: pid_t, bundleID: String) {
        if owners[pid]?.bundleID == bundleID { owners.removeValue(forKey: pid) }
    }

    mutating func completed(_ checked: [Request], at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        for request in checked where owners[request.pid] == request {
            owners.removeValue(forKey: request.pid)
            var next = request
            // Skip windows missed during sleep instead of sending a burst
            // of back-to-back requests when the machine wakes.
            repeat { next.attempt += 1 }
            while next.attempt < Self.offsets.count && next.due <= now
            if next.attempt < Self.offsets.count { owners[request.pid] = next }
        }
    }
}
