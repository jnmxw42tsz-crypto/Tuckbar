import Foundation

/// The organizer needs evidence for one locked meter row per owner.
/// A timed-out or partial read cannot establish that its last button is gone.
enum MeterReading<Item> {
    case found(Item)
    case absent
    case inconclusive
}

protocol BarMember {
    var pid: pid_t { get }
    var bundleID: String { get }
    var identifier: String { get }
    func sameElement(as other: Self) -> Bool
    func rememberingSiblings(of previous: Self, uniqueReplacement: Bool) -> Self
}

extension BarMember {
    func rememberingSiblings(of previous: Self, uniqueReplacement: Bool) -> Self { self }
}

protocol DirectPressTarget: BarMember {
    associatedtype Handle: Hashable
    // Hosted buttons carry the process object from discovery. A recycled
    // PID and bundle name alone never identify the previous launch.
    associatedtype Launch: Equatable = Never
    var originalOwner: Launch? { get }
    var button: Handle { get }
    var knownButtons: Set<Handle> { get set }
}

extension DirectPressTarget where Launch == Never {
    var originalOwner: Never? { nil }
}

extension DirectPressTarget {
    // As with one complete extras-bar reading, keep a bounded set of
    // handles. Once it overflows, stop collecting and decline substitutions
    // for that button. Its own verified handle is still usable.
    private var historyFull: Bool { knownButtons.count > 64 }

    func rememberingSiblings(of previous: Self, uniqueReplacement: Bool = false) -> Self {
        guard pid == previous.pid, bundleID == previous.bundleID, originalOwner == previous.originalOwner,
              identifier == previous.identifier else { return self }
        var prior = previous.knownButtons
        if !sameElement(as: previous) {
            guard uniqueReplacement, originalOwner != nil, !identifier.isEmpty,
                  !prior.contains(button) else { return self }
            // A button can switch back to its own former handle. Only its
            // siblings should be excluded from a later substitution.
            prior.remove(previous.button)
        }
        var copy = self
        if previous.historyFull {
            copy.knownButtons = prior
            copy.knownButtons.insert(button) // Preserve overflow even after replacing the old handle.
        } else if !prior.isSubset(of: knownButtons) {
            copy.knownButtons.formUnion(prior)
        }
        return copy
    }

    // A temporary reveal also resolves a new host button and an owner's
    // extra. Either can be the original, but neither can be a known sibling.
    func mayRepresentOriginal(_ handle: Handle) -> Bool {
        handle == button || (!historyFull && !knownButtons.contains(handle))
    }

    func replacement(in candidates: [Self]) -> Self? {
        // A reappearing handle can have a changed ID while a sibling
        // inherits the old one. Neither is a safe retry target.
        guard !identifier.isEmpty, !candidates.contains(where: { sameElement(as: $0) }) else { return nil }
        let matches = candidates.filter {
            $0.pid == pid && $0.bundleID == bundleID && $0.identifier == identifier
        }
        // The same replacement handle may have changed identity while
        // reading the host. Counting only matches would miss its other ID.
        // A former sibling can inherit a removed button's identifier.
        // That existing handle is not a replacement for either clicks
        // or live artwork, even when it now has the only matching name.
        guard let match = matches.first, matches.count == 1, mayRepresentOriginal(match.button),
              originalOwner == nil || originalOwner == match.originalOwner,
              candidates.filter({ match.sameElement(as: $0) }).count == 1 else { return nil }
        return match.rememberingSiblings(of: self, uniqueReplacement: true)
    }
}

protocol OwnerExtra: BarMember {
    var isSupplementary: Bool { get }
    func replacement(in candidates: [Self]) -> Self?
}

/// A hidden owner has no host slots to count. First establish the entire
/// original group in a strict extras-bar read, then require two matching
/// nonempty readings before retiring or replacing any of its handles.
struct HiddenMenuGroups<Item: OwnerExtra> {
    private var verified: [pid_t: [Item]] = [:]
    private struct Proposal {
        let original: [Item]
        let replacement: [Item]
    }
    private var pending: [pid_t: Proposal] = [:]

    var confirming: Set<pid_t> { Set(pending.keys) }

    mutating func retain(_ owners: [pid_t: String]) {
        verified = verified.filter { owners[$0.key] == $0.value.first?.bundleID }
        pending = pending.filter { owners[$0.key] == $0.value.original.first?.bundleID }
    }

    mutating func forget(_ pid: pid_t) {
        verified[pid] = nil
        pending[pid] = nil
    }

    mutating func interrupt() { pending.removeAll() }

    func isVerified(_ items: [Item]) -> Bool {
        guard let first = items.first, let prior = verified[first.pid],
              items.allSatisfy({ $0.isSupplementary == prior.first?.isSupplementary }),
              distinctHandles(items) else { return false }
        return matches(items, prior)
    }

    /// Each requested PID contributes a complete, stable AXExtrasMenuBar
    /// batch or nothing. An absent batch breaks that owner's confirmation.
    mutating func updating(_ current: [Item], complete: [Item], requested: [pid_t: String]) -> [Item]? {
        let groups = Dictionary(grouping: current, by: \.pid)
        let batches = Dictionary(grouping: complete, by: \.pid)
        var growth: [Item] = []
        var changed: [pid_t: [Item]] = [:]
        for (pid, owner) in requested {
            let proposal = pending.removeValue(forKey: pid)
            guard let old = groups[pid], old.allSatisfy({ $0.bundleID == owner }) else {
                verified[pid] = nil
                continue
            }
            if !isVerified(old) { verified[pid] = nil }
            guard let fresh = batches[pid], fresh.allSatisfy({ $0.isSupplementary && $0.bundleID == owner }),
                  distinctHandles(fresh) else { continue }
            if fresh.count > old.count {
                growth += fresh
                verified[pid] = fresh
                continue
            }
            guard old.allSatisfy({ $0.isSupplementary == old[0].isSupplementary }),
                  distinctHandles(old) else { continue }
            if matches(old, fresh) {
                // After pinning, the catalog can hold native references to
                // these same controls. Keep their original click paths and
                // labels. A complete extras bar must match every handle.
                verified[pid] = old.count > 1 ? old : nil
                continue
            }
            guard old.count == 1 || verified[pid] != nil, safeChange(from: old, to: fresh) else { continue }
            guard let proposal else {
                pending[pid] = Proposal(original: old, replacement: fresh)
                continue
            }
            // A conflicting second observation releases the priority slot
            // so a constantly changing owner cannot starve other owners.
            guard proposal.original.first?.isSupplementary == old[0].isSupplementary,
                  matches(proposal.original, old), matches(proposal.replacement, fresh) else { continue }
            // A shorter bar has lost evidence of the retired siblings.
            // Keep each survivor's original handle and known buttons.
            let retained = fresh.count == old.count ? fresh : old.filter { item in
                fresh.contains { $0.sameElement(as: item) }
            }
            changed[pid] = retained
            verified[pid] = retained.count > 1 ? retained : nil
        }
        guard !growth.isEmpty || !changed.isEmpty else { return nil }
        let grown = BarInventory.addingSiblings(to: current, from: growth, requested: requested)
        return grown.compactMap { old in
            guard let fresh = changed[old.pid] else { return old }
            if let exact = fresh.first(where: { old.sameElement(as: $0) }) {
                return exact.rememberingSiblings(of: old, uniqueReplacement: false)
            }
            return old.isSupplementary ? old.replacement(in: fresh) : nil
        }
    }

    private func distinctHandles(_ items: [Item]) -> Bool {
        items.indices.allSatisfy { index in !items[..<index].contains { items[index].sameElement(as: $0) } }
    }

    private func matches(_ lhs: [Item], _ rhs: [Item]) -> Bool {
        lhs.count == rhs.count && lhs.allSatisfy { item in
            rhs.contains {
                item.bundleID == $0.bundleID && item.identifier == $0.identifier && item.sameElement(as: $0)
            }
        }
    }

    private func safeChange(from old: [Item], to fresh: [Item]) -> Bool {
        for group in [old, fresh] {
            let ids = group.map(\.identifier).filter { !$0.isEmpty }
            guard Set(ids).count == ids.count else { return false }
        }
        // A lone extras-bar button has no surviving sibling to anchor it.
        // Only two complete, identical reads of its unique, nonempty ID can
        // replace its handle. A native slot keeps its original click path.
        if old.count == 1 {
            return old[0].isSupplementary && fresh.count == 1 && old[0].replacement(in: fresh) != nil
        }
        let survivors = fresh.filter { item in old.contains { $0.sameElement(as: item) } }
        guard !survivors.isEmpty, survivors.allSatisfy({ item in
            old.contains { $0.sameElement(as: item) && $0.identifier == item.identifier }
        }) else { return false }
        // Shrink only by subtraction. At equal count, allow exactly one
        // changed handle for the same uniquely identified button.
        if fresh.count < old.count { return survivors.count == fresh.count }
        guard old[0].isSupplementary, survivors.count == old.count - 1,
              let missing = old.first(where: { item in !fresh.contains { $0.sameElement(as: item) } }) else { return false }
        return missing.replacement(in: fresh) != nil
    }
}

/// A layout can contain slots whose owning process hasn't published a
/// usable button yet. Keep those counts separate from verified buttons.
struct BarInventory<Item: BarMember> {
    let items: [Item]
    let slots: [pid_t: Int]
    let live: Bool

    /// A partial group can move between displays. Equal counts alone
    /// cannot prove that the same buttons disappeared on both readings.
    struct Removal {
        let original: [Item]
        let survivors: [Item]

        func confirms(original group: [Item], survivors latest: [Item]) -> Bool {
            func sameGroup(_ before: [Item], _ after: [Item]) -> Bool {
                guard before.count == after.count else { return false }
                var remaining = after
                for item in before {
                    guard let index = remaining.firstIndex(where: {
                        $0.bundleID == item.bundleID && $0.identifier == item.identifier &&
                            $0.sameElement(as: item)
                    }) else { return false }
                    remaining.remove(at: index)
                }
                return true
            }
            return sameGroup(original, group) && sameGroup(survivors, latest)
        }
    }

    typealias Confirmations = [pid_t: Removal]

    struct Update {
        let items: [Item]
        let confirm: Confirmations
        let unresolved: Bool
        // A retained handle can preserve order without proving the whole
        // app is ready for a new bundle-wide filter or native switch.
        let incompleteBundles: Set<String>
    }

    /// The host and the owning process can expose two representations of
    /// the same menu extra. Never combine those representations for one PID.
    func addingUnseenOwners(_ extra: [Item], excluding known: Set<pid_t>) -> Self {
        guard !extra.isEmpty else { return self }
        let skip = known.union(items.map(\.pid))
        var merged = items
        for item in extra where !skip.contains(item.pid) && !merged.contains(where: { $0.sameElement(as: item) }) {
            merged.append(item)
        }
        return Self(items: merged, slots: slots, live: live)
    }

    /// An allowed app can expose a complete extras bar with no host slots.
    /// Revalidate only owners previously discovered that way. Preserve a
    /// deferred group until its turn, without inventing visible host slots.
    /// A nil reply is inconclusive. Only a complete [] can confirm removal.
    func recheckingExtras(_ previous: [Item], selected: [pid_t: String],
                          read: (pid_t, String) -> [Item]?) -> (inventory: Self, deferred: Set<String>) {
        guard !previous.isEmpty else { return (self, []) }
        let hosted = Dictionary(grouping: items, by: \.pid)
        var deferred = Set<String>()
        var extras: [Item] = []
        for (pid, group) in Dictionary(grouping: previous, by: \.pid) {
            let current = hosted[pid] ?? []
            guard let owner = group.first?.bundleID, current.count < group.count,
                  current.allSatisfy({ $0.bundleID == owner }) else { continue }
            guard selected[pid] == owner, let reply = read(pid, owner) else {
                deferred.insert(owner)
                continue
            }
            extras += reply.filter { $0.pid == pid && $0.bundleID == owner }
        }
        let complete = Self.addingSiblings(to: items, from: extras, requested: selected)
        let verified = Self(items: complete, slots: slots, live: live)
        return (verified.addingUnseenOwners(extras, excluding: []), deferred)
    }

    /// Place a complete, freshly read group in the previous row order.
    /// Reserve exact handles first, then names unique on both sides. An
    /// unrecognized gap must never take a later sibling's only match. This
    /// determines presentation order only, never which handle to press.
    private static func places(for previous: [Item], in current: [Item], preserving: Set<String>)
        -> (matches: [Int: Item], remainder: [Item]) {
        var matches = [Int: Item]()
        var remaining = current
        for (index, old) in previous.enumerated() {
            if let i = remaining.firstIndex(where: { old.bundleID == $0.bundleID && old.sameElement(as: $0) }) {
                matches[index] = remaining.remove(at: i).rememberingSiblings(of: old, uniqueReplacement: false)
            }
        }
        for (index, old) in previous.enumerated() where matches[index] == nil && !old.identifier.isEmpty {
            func sameID(_ item: Item) -> Bool {
                item.pid == old.pid && item.bundleID == old.bundleID && item.identifier == old.identifier
            }
            if let i = remaining.firstIndex(where: sameID),
               previous.filter(sameID).count == 1, current.filter(sameID).count == 1 {
                let next = remaining.remove(at: i)
                matches[index] = next.rememberingSiblings(of: old, uniqueReplacement: true)
            }
        }
        for (index, old) in previous.enumerated() where matches[index] == nil && preserving.contains(old.bundleID) {
            if let i = remaining.firstIndex(where: { $0.pid == old.pid && $0.bundleID == old.bundleID }) {
                matches[index] = remaining.remove(at: i)
            }
        }
        return (matches, remaining)
    }

    /// An app can add another button while all of its host slots are hidden.
    /// Replace an owner's group as a unit only when its own extras bar has
    /// more distinct buttons. A host button and its extras-bar counterpart
    /// can have different AX identities even when they open the same menu.
    static func addingSiblings(to existing: [Item], from extra: [Item],
                               requested: [pid_t: String]) -> [Item] {
        guard !extra.isEmpty, !requested.isEmpty else { return existing }
        let groups = Dictionary(grouping: existing, by: \.pid)
        var batches: [pid_t: [Item]] = [:]
        for item in extra {
            let pid = item.pid
            guard requested[pid] == item.bundleID, groups[pid]?.first?.bundleID == item.bundleID,
                  batches[pid]?.contains(where: { $0.sameElement(as: item) }) != true else { continue }
            batches[pid, default: []].append(item)
        }
        let larger = batches.filter { pid, batch in batch.count > (groups[pid]?.count ?? 0) }
        guard !larger.isEmpty else { return existing }
        let sorted = places(for: existing, in: larger.values.flatMap { $0 }, preserving: Set(requested.values))
        let added = Dictionary(grouping: sorted.remainder, by: \.pid)
        var last = [pid_t: Int]()
        for (index, item) in existing.enumerated() { last[item.pid] = index }
        var result: [Item] = []
        for (index, item) in existing.enumerated() {
            result.append(sorted.matches[index] ?? item)
            // Keep intervening apps in place. Add new siblings only
            // after the last row position already owned by this app.
            if last[item.pid] == index, let siblings = added[item.pid] {
                result.append(contentsOf: siblings)
            }
        }
        return result
    }

    /// The caller drops terminated processes first. Missing slots in a
    /// concealed application are expected. Shrinking a visible group needs
    /// two complete, consistent reads to survive Space and display changes.
    func updating(_ previous: [Item], hidden: Set<String>, retaining: Set<String> = [],
                  confirming: Confirmations = [:], bundleForPID: (pid_t) -> String? = { _ in nil }) -> Update {
        let old = Dictionary(grouping: previous, by: \.pid)
        let fresh = Dictionary(grouping: items, by: \.pid)
        var confirm = Confirmations()
        var keep = Set<pid_t>()
        var unresolved = !live
        var incomplete = Set<String>()
        let preserved = hidden.union(retaining)
        for (pid, count) in slots where (fresh[pid]?.count ?? 0) < count {
            if let bundle = old[pid]?.first?.bundleID, hidden.contains(bundle) { continue }
            // Even a PID with zero readable buttons can share an app's
            // bundle ID with another PID whose buttons are all ready.
            if let id = fresh[pid]?.first?.bundleID ?? old[pid]?.first?.bundleID ?? bundleForPID(pid) {
                incomplete.insert(id)
            }
            if old[pid] == nil { keep.insert(pid) }
            unresolved = true
        }
        for (pid, group) in old {
            // An interrupted host can return just as many buttons while
            // omitting one original and adding an alias from another copy.
            if !live { keep.insert(pid); continue }
            let count = fresh[pid]?.count ?? 0
            let expected = slots[pid] ?? 0
            guard count < group.count || count < expected else { continue }
            let observed = fresh[pid] ?? []
            if count < expected || preserved.contains(group[0].bundleID) {
                keep.insert(pid)
            } else if confirming[pid]?.confirms(original: group, survivors: observed) != true {
                confirm[pid] = Removal(original: group, survivors: observed)
                incomplete.insert(group[0].bundleID)
                keep.insert(pid)
            }
        }

        // Never combine a partial new representation with old buttons.
        // Keep the group in place until the missing siblings are confirmed.
        let available = items.filter { !keep.contains($0.pid) }
        let sorted = Self.places(for: previous, in: available, preserving: preserved)
        let ordered = previous.enumerated().compactMap { index, item in
            keep.contains(item.pid) ? item : sorted.matches[index]
        }
        let updated = ordered + sorted.remainder
        if !live { incomplete.formUnion(updated.map(\.bundleID).filter { !hidden.contains($0) }) }
        return Update(items: updated, confirm: confirm, unresolved: unresolved, incompleteBundles: incomplete)
    }
}
