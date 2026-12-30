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
}

protocol DirectPressTarget: BarMember {
    associatedtype Handle: Hashable
    var button: Handle { get }
    var knownButtons: Set<Handle> { get }
}

extension DirectPressTarget {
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
        guard let match = matches.first, matches.count == 1, !knownButtons.contains(match.button),
              candidates.filter({ match.sameElement(as: $0) }).count == 1 else { return nil }
        return match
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
            if let exact = fresh.first(where: { old.sameElement(as: $0) }) { return exact }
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
        var result: [Item] = []
        var replaced = Set<pid_t>()
        for item in existing {
            if var group = larger[item.pid] {
                guard replaced.insert(item.pid).inserted else { continue }
                // An extras bar can return its children in the opposite
                // order after a display change. Preserve any known handles.
                for old in groups[item.pid] ?? [] {
                    if let index = group.firstIndex(where: { old.sameElement(as: $0) }) {
                        result.append(group.remove(at: index))
                    }
                }
                result.append(contentsOf: group)
            } else {
                result.append(item)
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
            let count = fresh[pid]?.count ?? 0
            let expected = slots[pid] ?? 0
            guard count < group.count || count < expected else { continue }
            let observed = fresh[pid] ?? []
            if !live || count < expected || preserved.contains(group[0].bundleID) {
                keep.insert(pid)
            } else if confirming[pid]?.confirms(original: group, survivors: observed) != true {
                confirm[pid] = Removal(original: group, survivors: observed)
                incomplete.insert(group[0].bundleID)
                keep.insert(pid)
            }
        }

        // Never combine a partial new representation with old buttons.
        // Keep the group in place until the missing siblings are confirmed.
        var remaining = items.filter { !keep.contains($0.pid) }
        var ordered: [Item] = []
        for item in previous {
            if keep.contains(item.pid) {
                ordered.append(item)
            } else if let index = remaining.firstIndex(where: { item.sameElement(as: $0) }) {
                ordered.append(remaining.remove(at: index))
            } else if preserved.contains(item.bundleID), let replacement = remaining.firstIndex(where: { candidate in
                // Reserve every exact match for its original slot before
                // filling a gap with a new alias from the same owner.
                candidate.pid == item.pid && candidate.bundleID == item.bundleID &&
                    old[item.pid]?.contains(where: { $0.sameElement(as: candidate) }) != true
            }) {
                ordered.append(remaining.remove(at: replacement))
            }
        }
        let updated = ordered + remaining
        if !live { incomplete.formUnion(updated.map(\.bundleID).filter { !hidden.contains($0) }) }
        return Update(items: updated, confirm: confirm, unresolved: unresolved, incompleteBundles: incomplete)
    }
}
