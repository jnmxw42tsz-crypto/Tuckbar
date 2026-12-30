import Foundation

/// Plan changes to the nested trackedApplications value. Always rebase on
/// a fresh read. A Claim records only a switch we changed from true to false.
enum NativeSwitches {
    struct Claim: Codable, Equatable, Hashable {
        let owner: String
        let members: Set<String>
        fileprivate var ids: Set<String> { members.union([owner]) }

        init(owner: String, members: Set<String>) {
            self.owner = owner
            self.members = members
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            owner = try fields.decode(String.self, forKey: .owner)
            // Decoding directly into a Set silently merges duplicate IDs.
            // A malformed recovery record must never become an exact match.
            let listed = try fields.decode([String].self, forKey: .members)
            members = Set(listed)
            guard !listed.isEmpty, listed.count == members.count else { throw Error.invalidLedger }
        }
    }

    struct Plan: Equatable {
        let data: Data
        /// Includes unresolved earlier claims so they survive for recovery.
        let claims: [Claim]
        /// Only exact, currently managed menu item IDs, excluding unresolved claims.
        let hidden: Set<String>
        /// An external re-enable is respected until the end of the session.
        let held: Set<String>
        let unresolved: Bool
    }

    enum Error: Swift.Error { case invalidPropertyList, invalidPairCount, invalidLedger }
    private typealias Dict = [String: Any]
    private struct Row {
        let offset: Int
        let claim: Claim
        let allowed: Bool
    }

    /// Use the running process's actual installation as independent evidence.
    /// Never infer parentage from the switch that would be changed. If an
    /// enclosing app is present but cannot be verified, do not fall back to
    /// treating its helper as a standalone app.
    static func outerOwner(for id: String, bundleURL: URL) -> String? {
        installation(for: id, bundleURL: bundleURL)?.owner
    }

    static func installation(for id: String, bundleURL: URL) -> (owner: String, path: String)? {
        guard eligible(id), bundleURL.isFileURL, bundleURL.host == nil || bundleURL.host == "",
              bundleURL.query == nil, bundleURL.fragment == nil,
              bundleURL.pathExtension == "app", bundleURL.path.hasPrefix("/"),
              !bundleURL.path.utf8.contains(0) else { return nil }
        let components = bundleURL.pathComponents
        guard !components.contains("."), !components.contains(".."),
              components.dropFirst().first?.lowercased() != "system",
              applicationID(at: bundleURL) == id else { return nil }
        let parents = components.indices.dropLast().filter { components[$0].lowercased().hasSuffix(".app") }
        guard let parent = parents.first else { return (id, bundleURL.path) }
        guard parents.count == 1 else { return nil }
        let folders = components[(parent + 1)...].dropLast()
        guard folders.first == "Contents", let group = folders.dropFirst().first,
              ["Helpers", "Library", "Frameworks", "PlugIns", "MacOS", "XPCServices"].contains(group),
              !folders.contains(where: { $0.lowercased() == "resources" }) else { return nil }
        let root = URL(fileURLWithPath: NSString.path(withComponents: Array(components[...parent])),
                       isDirectory: true)
        guard let owner = applicationID(at: root), eligible(owner),
              owner.lowercased() != id.lowercased() else { return nil }
        return (owner, root.path)
    }

    /// Read fresh metadata without loading code or using Bundle's cached
    /// identifier. The kernel rejects links anywhere in the path, including
    /// in an intermediate directory or the Info.plist itself.
    private static func applicationID(at url: URL) -> String? {
        let path = url.appendingPathComponent("Contents/Info.plist").path
        let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (1...4_194_304).contains(info.st_size),
              let data = try? file.read(upToCount: Int(info.st_size) + 1), data.count == info.st_size,
              let value = try? PropertyListSerialization.propertyList(from: data, format: nil) as? Dict,
              value["CFBundlePackageType"] as? String == "APPL" else { return nil }
        return value["CFBundleIdentifier"] as? String
    }

    private static func eligible(_ id: String) -> Bool {
        let lower = id.lowercased()
        return MenuBarPins.canPin(id) && lower != "com.apple" &&
            lower != "local.tuckbar" && !lower.hasPrefix("local.tuckbar.") &&
            !lower.hasPrefix("com.surteesstudios.bartender.") &&
            !id.hasPrefix(".") && !id.hasSuffix(".") &&
            !id.contains("..") && id.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) ||
                    (48...57).contains($0) || $0 == 45 || $0 == 46
            }
    }

    private static func bundle(_ raw: Any?) -> String? {
        guard let location = raw as? Dict, location.count == 1,
              let payload = location["bundle"] as? Dict, payload.count == 1 else { return nil }
        return payload["_0"] as? String
    }

    /// Even an ineligible or partially malformed row can cross-reference a
    /// different owner. Reserve recognizable IDs before validating the row.
    private static func referenced(_ raw: Any, inLocation: Bool = false) -> Set<String> {
        if let dict = raw as? Dict {
            return dict.reduce(into: Set<String>()) { ids, pair in
                let location = inLocation || ["bundle", "location", "menuItemLocations"].contains(pair.key)
                ids.formUnion(referenced(pair.value, inLocation: location))
            }
        }
        if let list = raw as? [Any] {
            return list.reduce(into: Set<String>()) { $0.formUnion(referenced($1, inLocation: inLocation)) }
        }
        if inLocation, let text = raw as? String {
            return [text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
        }
        return []
    }

    /// The caller supplies real button owners in desired and a verified
    /// helper-to-parent mapping in owners. A helper-only switch need not list
    /// its parent in desired. Omit helpers of any pinned parent at the source.
    /// Skipping an ineligible new row is safe. A prior unresolved claim must
    /// stay journaled until it can be matched, even on an empty restore plan.
    static func plan(data: Data, desired: Set<String>, owners: [String: String],
                     previous: [Claim], held: Set<String>) throws -> Plan {
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard let value = try? PropertyListSerialization.propertyList(from: data, options: [], format: &format),
              format == .binary, var list = value as? [Any] else { throw Error.invalidPropertyList }
        guard list.count.isMultiple(of: 2) else { throw Error.invalidPairCount }
        var claimed = Set<String>()
        for claim in previous {
            let ids = Set(claim.ids.map { $0.lowercased() })
            guard !claim.members.isEmpty, claim.ids.allSatisfy(eligible),
                  ids.count == claim.ids.count, claimed.isDisjoint(with: ids) else { throw Error.invalidLedger }
            claimed.formUnion(ids)
        }
        var seen = Set<String>(), conflicts = Set<String>()
        var rows: [Row] = []
        for offset in stride(from: 1, to: list.count, by: 2) {
            let ids = referenced(list[offset - 1], inLocation: true).union(referenced(list[offset]))
            conflicts.formUnion(ids.intersection(seen))
            seen.formUnion(ids)
            guard let owner = bundle(list[offset - 1]), eligible(owner),
                  let entry = list[offset] as? Dict, bundle(entry["location"]) == owner,
                  let flag = entry["isAllowed"] as? NSNumber,
                  CFGetTypeID(flag) == CFBooleanGetTypeID(),
                  let locations = entry["menuItemLocations"] as? [Any], !locations.isEmpty else { continue }
            // An extra nested reference is ambiguous even if it repeats
            // the owner or uses a different spelling of an existing member.
            let extras = entry.filter { $0.key != "location" && $0.key != "menuItemLocations" }
            guard referenced(extras).isEmpty else { continue }
            let members = Set(locations.compactMap(bundle))
            let claim = Claim(owner: owner, members: members)
            guard members.count == locations.count, members.allSatisfy(eligible),
                  ids == Set(claim.ids.map({ $0.lowercased() })), ids.count == claim.ids.count else { continue }
            rows.append(Row(offset: offset, claim: claim, allowed: flag.boolValue))
        }
        let safe = rows.filter { row in row.claim.ids.allSatisfy { !conflicts.contains($0.lowercased()) } }
        let indexed = Dictionary(uniqueKeysWithValues: safe.map { ($0.claim.owner, $0) })
        var claims: [Claim] = [], hidden = Set<String>(), holds = held
        var unresolved = false, changed = false
        func flip(_ row: Row) {
            var entry = list[row.offset] as! Dict
            entry["isAllowed"] = !row.allowed
            list[row.offset] = entry
            changed = true
        }
        // A live app may use a different case spelling to the switch,
        // or two processes may disagree about the same identity. Do not
        // silently treat such a helper as a standalone app.
        let identities = desired.union(owners.keys).union(owners.values)
        let spellings = Dictionary(grouping: identities, by: { $0.lowercased() })
        let liveGroups = Dictionary(grouping: owners, by: { $0.value.lowercased() })
        var heldIDs = Set(held.map { $0.lowercased() })
        func wanted(_ claim: Claim) -> Bool {
            // A switch covers the entire app. A stale list can omit a
            // newly observed helper, or the parent may now have its own
            // button. Neither case is safe to treat as a singleton.
            guard claim.members.isSubset(of: desired),
                  !desired.contains(claim.owner) || claim.members.contains(claim.owner),
                  liveGroups[claim.owner.lowercased()]?.allSatisfy({ claim.members.contains($0.key) }) != false,
                  owners[claim.owner] == nil || owners[claim.owner] == claim.owner else { return false }
            return claim.ids.allSatisfy { id in
                let key = id.lowercased()
                return !heldIDs.contains(key) && spellings[key] == [id] &&
                    (id == claim.owner || owners[id] == claim.owner)
            }
        }
        for claim in previous {
            guard let row = indexed[claim.owner], row.claim == claim else {
                unresolved = true
                claims.append(claim)
                continue
            }
            if row.allowed {
                holds.formUnion(claim.ids)
                heldIDs.formUnion(claim.ids.map { $0.lowercased() })
            } else if wanted(claim) {
                claims.append(claim)
                hidden.formUnion(claim.members)
            } else {
                // A prior exact claim is enough to undo even after the
                // helper exits and the live owner map is empty.
                flip(row)
            }
        }
        for row in safe where !unresolved && row.allowed && wanted(row.claim) {
            guard row.claim.ids.allSatisfy({ !claimed.contains($0.lowercased()) }) else { continue }
            flip(row)
            claims.append(row.claim)
            hidden.formUnion(row.claim.members)
        }
        claims.sort { $0.owner < $1.owner }
        let output = changed ? try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0) : data
        return Plan(data: output, claims: claims, hidden: hidden, held: holds, unresolved: unresolved)
    }
}
