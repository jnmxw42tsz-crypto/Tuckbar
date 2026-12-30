import Foundation

/// Keep only the identities of switches this session changed. A replacement
/// must compare the current bytes with its first argument before writing and
/// verify the new value before reporting success.
@MainActor
final class NativeSession {
    enum Error: Swift.Error { case invalidJournal, unresolvedRecovery, conflict, sessionBusy }

    private typealias Claim = NativeSwitches.Claim
    private struct Journal: Codable, Equatable {
        let version: Int
        let committed: [Claim]
        let staged: [Claim]?

        // A crash can happen on either side of the preferences write. Undo
        // both sets. An already-enabled switch is left exactly as found.
        var undo: [Claim] {
            var result = committed
            var seen = Set(committed)
            for claim in staged ?? [] where seen.insert(claim).inserted { result.append(claim) }
            return result
        }
    }

    private let read: () throws -> Data
    private let replace: (Data, Data) throws -> Void
    private let journalURL: URL
    private var directory: FileHandle?
    private var journal: Journal?
    private var claims: [Claim] = []
    private var temporarilyRevealed: Claim?
    private var overrides = Set<Claim>()
    private var held: Set<String> { heldIDs(overrides) }
    private func heldIDs(_ protected: Set<Claim>) -> Set<String> {
        protected.reduce(into: []) { ids, claim in
            ids.insert(claim.owner)
            ids.formUnion(claim.members)
        }
    }
    private(set) var hidden = Set<String>()
    private(set) var recoveryPending = false
    /// A previous launch may have claims to recover even when hidden is empty.
    var active: Bool { recoveryPending || !claims.isEmpty || temporarilyRevealed != nil }

    // The journal is independent of preferences. No switch value or domain
    // snapshot is ever stored in the app's defaults.
    convenience init(defaults _: UserDefaults, journalURL: URL? = nil,
                     read: @escaping () throws -> Data, replace: @escaping (Data, Data) throws -> Void) {
        let url = journalURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Tuckbar/NativeSwitches-v1.json")
        self.init(journalURL: url, read: read, replace: replace)
    }

    init(journalURL: URL, read: @escaping () throws -> Data, replace: @escaping (Data, Data) throws -> Void) {
        self.read = read
        self.replace = replace
        self.journalURL = journalURL
        // This hint costs no writes at launch. Recheck under the lock before
        // using any claims, including when another copy has already quit.
        var info = stat()
        recoveryPending = lstat(journalURL.path, &info) == 0 || errno != ENOENT
    }

    func resetHolds() { overrides.removeAll() }

    /// A deliberate move back into the drawer can release this one exact
    /// switch. A shared switch or a changed helper owner remains protected.
    func resetHold(for id: String, owner: String) {
        overrides.remove(Claim(owner: owner, members: [id]))
    }

    /// Abandon a temporary reveal when its original process or owner has
    /// disappeared. The switch is left enabled and held so a refresh cannot
    /// silently hide a replacement process.
    func cancelTemporaryReveal(_ id: String) {
        guard let target = temporarilyRevealed, target.members == [id] else { return }
        temporarilyRevealed = nil
        overrides.insert(target)
        releaseIfIdle()
    }

    /// Preview never writes a switch. If this is the first read to observe
    /// a manual re-enable, retire the stale undo record here too, before a
    /// later user disable could be mistaken for one of our own.
    func availableForOrganizer(owners: [String: String]) throws -> Set<String> {
        guard !recoveryPending, !owners.isEmpty else { return [] }
        let before = try read()
        func makePreview() throws -> NativeSwitches.Plan {
            // Simulate an explicit drag only for holds resetHold could clear.
            // Do not let a former group or a newly reassigned helper inherit it.
            let protected = overrides.filter { claim in
                guard claim.members.count == 1, let id = claim.members.first else { return true }
                return owners[id] != claim.owner
            }
            return try NativeSwitches.plan(data: before, desired: Set(owners.keys), owners: owners,
                                           previous: claims, held: heldIDs(protected))
        }
        var preview = try makePreview()
        if claims.contains(where: { preview.held.contains($0.owner) }) {
            defer { releaseIfIdle() }
            try respectOverrides(preview.held)
            // Re-evaluate explicit moves against the same snapshot.
            preview = try makePreview()
        }
        guard !preview.unresolved else { return [] }
        // One drag must never move a sibling. Check both the actual switch
        // and the independently verified live owners, including pinned apps.
        let groups = Dictionary(grouping: owners.values, by: { $0.lowercased() })
        return Set(preview.claims.compactMap { claim in
            guard claim.members.count == 1, let id = claim.members.first,
                  owners[id] == claim.owner, groups[claim.owner.lowercased()]?.count == 1,
                  preview.hidden.contains(id) else { return nil }
            return id
        })
    }

    /// Keep the same verified enclosing owner throughout a reveal. The
    /// controller compares it with the live application before both writes.
    func singleOwner(for id: String) -> String? {
        guard !recoveryPending else { return nil }
        if let target = temporarilyRevealed, target.members == [id] { return target.owner }
        return claims.first { $0.members == [id] }?.owner
    }

    /// The caller also verifies a single live button. An app-wide switch
    /// covering several members can never be opened one member at a time.
    func canRevealOnly(_ id: String) -> Bool {
        hidden.contains(id) && singleOwner(for: id) != nil
    }

    /// True only for a confirmed change to the requested switch. Never run a
    /// general apply or recovery pass in response to a drawer click.
    @discardableResult
    func revealOnly(_ id: String) throws -> Bool {
        guard temporarilyRevealed == nil, canRevealOnly(id),
              let target = claims.first(where: { $0.members == [id] }) else { return false }
        defer { releaseIfIdle() }
        try verifyJournal()
        let before = try read()
        guard try reconcile(before), hidden.contains(id), claims.contains(target) else { return false }

        // Supply just this claim to the restore planner. Even if another row
        // changes ownership it cannot be written as part of this operation.
        let single = try NativeSwitches.plan(data: before, desired: [], owners: [:],
                                             previous: [target], held: held)
        guard !single.unresolved, single.claims.isEmpty, single.data != before else { return false }
        let plan = NativeSwitches.Plan(data: single.data, claims: claims.filter { $0 != target },
                                       hidden: hidden.subtracting([id]), held: single.held, unresolved: false)
        try commit(plan, before: before)
        temporarilyRevealed = target
        return true
    }

    /// Only a matching, in-memory reveal can authorize a re-hide. An absent,
    /// changed or already-disabled switch is never claimed or retried.
    @discardableResult
    func hideAgain(_ id: String) throws -> Bool {
        guard !recoveryPending, let target = temporarilyRevealed, target.members == [id] else { return false }
        temporarilyRevealed = nil
        var succeeded = false
        defer {
            // A failed return is never retried by a routine scan. Until
            // the next deliberate move the user can keep using the icon.
            if !succeeded && !recoveryPending { overrides.insert(target) }
            releaseIfIdle()
        }
        try verifyJournal()
        let before = try read()
        guard try reconcile(before) else { return false }
        let single = try NativeSwitches.plan(data: before, desired: [id], owners: [id: target.owner],
                                             previous: [], held: held)
        guard !single.unresolved, single.claims == [target], single.hidden == [id], single.data != before else {
            return false
        }
        let updated = (claims + [target]).sorted { $0.owner < $1.owner }
        let plan = NativeSwitches.Plan(data: single.data, claims: updated, hidden: hidden.union([id]),
                                       held: single.held, unresolved: false)
        try commit(plan, before: before)
        succeeded = true
        return true
    }

    /// Reconcile manual re-enables against the latest snapshot. This pass
    /// must be read-only and must not introduce any new claim.
    private func reconcile(_ before: Data) throws -> Bool {
        var owners: [String: String] = [:]
        for claim in claims {
            for member in claim.members { owners[member] = claim.owner }
        }
        let current = try NativeSwitches.plan(data: before, desired: Set(owners.keys), owners: owners,
                                              previous: claims, held: held)
        guard current.data == before, Set(current.claims).isSubset(of: Set(claims)) else { return false }
        try respectOverrides(current.held)
        hidden = current.hidden
        return !current.unresolved && current.claims == claims
    }

    func apply(_ desired: Set<String>, owners: [String: String]) throws {
        if desired.isEmpty { try restore(); return }
        temporarilyRevealed = nil
        defer { releaseIfIdle() }
        try acquireJournal()
        if recoveryPending { try recover() }
        let before = try read()
        let plan = try NativeSwitches.plan(data: before, desired: desired, owners: owners,
                                           previous: claims, held: held)
        // Recovery reads again. Relinquish known manual changes first so
        // a subsequent user disable cannot look like one of our own.
        try respectOverrides(plan.held)
        if plan.unresolved {
            // Never add claims while identities from a prior update are in
            // doubt. A restore-only pass releases all safe rows first.
            try recover()
            return
        }
        try commit(plan, before: before)
    }

    /// A manual re-enable relinquishes ownership immediately, even if an
    /// independent replacement then fails or the user turns that row off.
    private func respectOverrides(_ updated: Set<String>) throws {
        guard held != updated else { return }
        let remaining = claims.filter { !updated.contains($0.owner) }
        if remaining != claims {
            try save(committed: remaining)
            overrides.formUnion(claims.filter { updated.contains($0.owner) })
            claims = remaining
            hidden.subtract(updated)
        }
    }

    // The last comparison can be the first time we see a manual re-enable.
    // Drop those exact claims before returning a conflict, even on shutdown.
    // An interrupted earlier write can have a larger undo set than claims.
    private func checkedReplace(_ before: Data, with after: Data, previous: [Claim],
                                staged: Bool = false, restoring: Bool = false) throws {
        func abandon(_ latest: Data?) throws {
            var enabled = Set<String>()
            if let latest, !previous.isEmpty,
               let observed = try? NativeSwitches.plan(data: latest, desired: [], owners: [:],
                                                       previous: previous, held: []) {
                enabled = observed.held
            }
            let remaining = previous.filter { !enabled.contains($0.owner) }
            if staged || remaining != previous {
                try save(committed: remaining)
                overrides.formUnion(previous.filter { enabled.contains($0.owner) })
                claims = remaining
                hidden.subtract(enabled)
            }
            recoveryPending = restoring && !remaining.isEmpty
        }

        let latest: Data
        do { latest = try read() }
        catch { try abandon(nil); throw error }
        guard latest == before else {
            try abandon(latest)
            throw Error.conflict
        }
        try verifyJournal()
        do { try replace(before, after) }
        catch Error.conflict {
            // The backend guarantees no write. Observe any manual changes
            // without replaying the request or adopting a proposed switch.
            try abandon(previous.isEmpty ? nil : try? read())
            throw Error.conflict
        } catch {
            // An uncertain write still needs the complete undo journal.
            hidden.removeAll()
            throw error
        }
    }

    private func commit(_ plan: NativeSwitches.Plan, before: Data) throws {
        if plan.data != before {
            // A pure release (including revealOnly) is already covered by
            // the existing undo journal. Stage only newly acquired switches.
            let stage = !Set(plan.claims).isSubset(of: Set(claims))
            if stage { try save(committed: claims, staged: plan.claims) }
            recoveryPending = true
            try checkedReplace(before, with: plan.data, previous: claims, staged: stage)
        }
        if plan.claims != claims || recoveryPending {
            recoveryPending = true
            hidden.removeAll()
            try save(committed: plan.claims)
        }
        claims = plan.claims
        hidden = plan.hidden
        recoveryPending = false
    }

    func restore() throws {
        temporarilyRevealed = nil
        defer { releaseIfIdle() }
        guard active else { return }
        try acquireJournal()
        if active { try recover() }
    }

    private func recover() throws {
        recoveryPending = true
        hidden.removeAll()
        guard let previous = journal?.undo, !previous.isEmpty else { throw Error.invalidJournal }
        let before = try read()
        // An idle session can acquire another copy's journal. Only switches
        // observed enabled in this snapshot can be dropped before the write.
        // Keep prior manual holds for subsequent hide requests.
        let plan = try NativeSwitches.plan(data: before, desired: [], owners: [:],
                                           previous: previous, held: [])
        if plan.data != before {
            // Shrink the undo set before retryable work. A user who has
            // re-enabled an app can turn it off again during recovery.
            let remaining = previous.filter { !plan.held.contains($0.owner) }
            if remaining != previous {
                try save(committed: remaining)
                claims = remaining
                overrides.formUnion(previous.filter { plan.held.contains($0.owner) })
            }
            do {
                try checkedReplace(before, with: plan.data, previous: remaining, restoring: true)
            } catch Error.conflict where !active {
                // The last comparison found every remaining switch enabled.
                // The journal is already clear and there is nothing to retry.
                return
            }
        }
        // The old journal is already a superset of this restore-only plan.
        // Keep it in place until the write has been confirmed.
        try save(committed: plan.claims)
        claims = plan.claims
        overrides.formUnion(previous.filter { plan.held.contains($0.owner) })
        recoveryPending = plan.unresolved || !claims.isEmpty
        if recoveryPending { throw Error.unresolvedRecovery }
    }

    // Hold a nonblocking lock on the dedicated journal directory, not the
    // file replaced by rename. A second copy must not "recover" a live
    // session. The OS releases the lock on exit, including an abnormal exit.
    private func acquireJournal() throws {
        if directory != nil { try verifyJournal(); return }
        let url = journalURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw systemError() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else {
            throw Error.invalidJournal
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Error.sessionBusy }
        do {
            journal = try load(in: fd)
            recoveryPending = journal != nil
            directory = handle
        } catch {
            recoveryPending = true
            throw error
        }
    }

    private func releaseIfIdle() {
        if !active { directory = nil }
    }

    private func verifyJournal() throws {
        guard let fd = directory?.fileDescriptor else { throw Error.invalidJournal }
        var locked = stat(), current = stat()
        guard fstat(fd, &locked) == 0,
              lstat(journalURL.deletingLastPathComponent().path, &current) == 0,
              locked.st_dev == current.st_dev, locked.st_ino == current.st_ino,
              current.st_mode & 0o022 == 0, current.st_uid == geteuid(),
              try load(in: fd) == journal else { throw Error.invalidJournal }
    }

    private func systemError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    private static let maximumBytes = 2 * 1024 * 1024

    private func load(in directoryFD: Int32) throws -> Journal? {
        let fd = openat(directoryFD, journalURL.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw systemError()
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_mode & 0o077 == 0, info.st_nlink == 1, (1...Self.maximumBytes).contains(Int(info.st_size)),
              let bytes = try handle.read(upToCount: Int(info.st_size) + 1), bytes.count == info.st_size else {
            throw Error.invalidJournal
        }
        let value = try JSONDecoder().decode(Journal.self, from: bytes)
        guard value.version == 1, !value.undo.isEmpty,
              value.staged.map({ Set($0).count == $0.count }) ?? true else { throw Error.invalidJournal }
        return value
    }

    private func save(committed: [Claim], staged: [Claim]? = nil) throws {
        guard let directoryFD = directory?.fileDescriptor else { throw Error.invalidJournal }
        try verifyJournal()
        if committed.isEmpty && staged == nil {
            guard unlinkat(directoryFD, journalURL.lastPathComponent, 0) == 0 || errno == ENOENT else {
                throw systemError()
            }
            journal = nil
            _ = fsync(directoryFD)
            return
        }
        let value = Journal(version: 1, committed: committed, staged: staged)
        let bytes = try JSONEncoder().encode(value)
        guard bytes.count <= Self.maximumBytes else { throw Error.invalidJournal }
        let temporary = ".native-\(UUID().uuidString)"
        let fd = openat(directoryFD, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw systemError() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close(); _ = unlinkat(directoryFD, temporary, 0) }
        try handle.write(contentsOf: bytes)
        try handle.synchronize()
        guard renameat(directoryFD, temporary, directoryFD, journalURL.lastPathComponent) == 0 else {
            throw systemError()
        }
        journal = value
        // The file itself was synchronized before rename. Also flush the
        // directory entry on filesystems supporting directory sync.
        _ = fsync(directoryFD)
    }
}
