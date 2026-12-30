import AppKit

/// Build independent evidence from running bundles before consulting a switch.
/// No row in the user's preferences can vouch for its own helper relationship.
struct NativeSelection {
    struct Owner {
        let id: String
        let pid: pid_t
        let outer: String?
    }

    let desired: Set<String>
    let owners: [String: String]

    init(evidence: [Owner], pins: Set<String>) {
        let groups = Dictionary(grouping: evidence, by: { $0.id.lowercased() })
        let pinned = Set(pins.map { $0.lowercased() })
        var blocked = pinned
        var verified: [String: String] = [:]
        for (key, group) in groups {
            let parents = Set(group.compactMap { $0.outer?.lowercased() })
            guard let first = group.first, first.pid > 0,
                  let owner = first.outer, MenuBarPins.canPin(owner), MenuBarPins.canPin(first.id),
                  !pinned.contains(key),
                  group.allSatisfy({ $0.pid == first.pid && $0.id == first.id && $0.outer == owner })
            else {
                blocked.insert(key)
                blocked.formUnion(parents)
                continue
            }
            verified[first.id] = owner
        }
        owners = verified.filter { !blocked.contains($0.value.lowercased()) && !blocked.contains($0.key.lowercased()) }
        desired = Set(owners.keys)
    }

    @MainActor
    init(items: [MenuItemRef], pins: MenuBarPins, awaitingButtons: Set<String> = []) {
        let candidates = Dictionary(grouping: items, by: \.pid)
        let running = Dictionary(grouping: NSWorkspace.shared.runningApplications.filter { !$0.isTerminated },
                                 by: { $0.bundleIdentifier?.lowercased() ?? "" })
        // A pinned helper can be running before it has a slot or a button.
        var uncertain = awaitingButtons.union(pins.identifiers).subtracting(items.map(\.bundleID))
        let evidence = candidates.flatMap { pid, group -> [Owner] in
            let ids = Set(group.map(\.bundleID))
            guard ids.count == 1, let id = ids.first, MenuBarPins.canPin(id),
                  let matches = running[id.lowercased()], matches.count == 1,
                  let app = matches.first, app.processIdentifier == pid, app.bundleIdentifier == id,
                  !app.isTerminated, let url = app.bundleURL,
                  let outer = NativeSwitches.outerOwner(for: id, bundleURL: url),
                  !app.isTerminated else {
                uncertain.formUnion(ids)
                return ids.map { Owner(id: $0, pid: pid, outer: nil) }
            }
            return [Owner(id: id, pid: pid, outer: outer)]
        }
        // A stale switch may still list only the parent. Multiple copies
        // of a helper cannot authorize a write, but each verified installation
        // can veto its own parent's switch, just like a late first button.
        var blocked = pins.identifiers.union(awaitingButtons)
        for pending in uncertain {
            for app in running[pending.lowercased()] ?? [] {
                guard let id = app.bundleIdentifier, let url = app.bundleURL,
                      let owner = NativeSwitches.outerOwner(for: id, bundleURL: url) else { continue }
                blocked.insert(owner)
            }
        }
        self.init(evidence: evidence, pins: blocked)
    }
}
