import Foundation

@main
enum NativeSwitchesTests {
    static var checks = 0

    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        guard condition() else { fatalError("NativeSwitches: \(message)") }
    }

    static func location(_ id: String) -> [String: Any] {
        ["bundle": ["_0": id]]
    }

    static func fixture(_ rows: [(String, Bool, [String])]) -> Data {
        var result: [Any] = []
        for (owner, allowed, members) in rows {
            result.append(location(owner))
            result.append(["isAllowed": allowed,
                           "location": location(owner),
                           "menuItemLocations": members.map(location)])
        }
        return try! PropertyListSerialization.data(fromPropertyList: result,
                                                   format: .binary, options: 0)
    }

    static func readRows(_ data: Data) -> [(String, Bool)] {
        var format = PropertyListSerialization.PropertyListFormat.binary
        let value = try! PropertyListSerialization.propertyList(from: data,
                                                                 options: [], format: &format) as! [[String: Any]]
        return stride(from: 0, to: value.count, by: 2).map { offset in
            let first = value[offset]
            let second = value[offset + 1]
            let owner = ((first["bundle"] as! [String: String])["_0"]!)
            return (owner, second["isAllowed"] as! Bool)
        }
    }

    // No installed apps or running processes are needed. The ID of a
    // synthetic helper deliberately has no common prefix with its owner.
    static func testOwners() throws {
        let files = FileManager.default
        // Foundation may shorten /private/var to the /var symlink.
        let physical = realpath(files.temporaryDirectory.path, nil)!
        defer { free(physical) }
        let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
            .appendingPathComponent("TuckbarSwitches-\(UUID())", isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let app = "com.example.writer", helper = "org.vendor.tray"
        func fixture(_ name: String, _ id: String, under directory: URL,
                     type: String = "APPL") throws -> URL {
            let bundle = directory.appendingPathComponent(name, isDirectory: true)
            let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
            try files.createDirectory(at: contents, withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": id, "CFBundlePackageType": type,
                        "CFBundleExecutable": "Tray", "CFBundleVersion": "1"]
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            return bundle
        }
        func owner(_ id: String, _ url: URL) -> String? {
            NativeSwitches.outerOwner(for: id, bundleURL: url)
        }
        let parent = try fixture("Writer App.app", app, under: root)
        let login = parent.appendingPathComponent("Contents/Library/LoginItems", isDirectory: true)
        let child = try fixture("Status.app", helper, under: login)
        check(owner(app, parent) == app, "top-level identity requires a matching application")
        check(owner(helper, child) == app, "a login item uses the one containing app")
        check(owner(helper.uppercased(), child) == nil && owner(app, child) == nil,
              "the running identity must exactly match the leaf")
        let other = try fixture("Standalone.app", helper, under: root)
        check(owner(helper, other) == helper, "the same helper ID outside the app has no parent")
        let helperRow = Self.fixture([(app, true, [helper])])
        for url in [child, other] {
            let evidence = [helper: owner(helper, url)!]
            let result = try NativeSwitches.plan(data: helperRow, desired: [helper], owners: evidence,
                                                 previous: [], held: [])
            check((result.data != helperRow) == (url == child), "plist parentage needs independent evidence")
        }
        let grandchild = try fixture("Nested.app", "com.test.nested", under: child.appendingPathComponent("Contents/Helpers"))
        check(owner("com.test.nested", grandchild) == nil, "multiple enclosing apps are ambiguous")
        let same = try fixture("Same.app", app.uppercased(), under: login)
        check(owner(app.uppercased(), same) == nil, "a nested app cannot be its own parent")
        for path in ["Contents/Resources", "Contents/Frameworks/Library/Resources", "Other/Helpers", ""] {
            let nested = try fixture("Unexpected.app", helper, under: parent.appendingPathComponent(path))
            check(owner(helper, nested) == nil, "arbitrary nesting cannot establish containment")
        }
        let invalid = try fixture("Invalid.app", app, under: root, type: "BNDL")
        check(owner(app, invalid) == nil, "only APPL bundles are applications")
        let xpc = try fixture("Agent.xpc", helper, under: root)
        check(owner(helper, xpc) == nil, "a non-app cannot identify a native switch")
        let missing = try fixture("Helper.app", helper, under: root.appendingPathComponent("Missing.app/Contents/Helpers"))
        check(owner(helper, missing) == nil, "an unverifiable enclosing app blocks fallback")
        for (index, id) in ["com.apple.Test", "local.tuckbar.MenuDrawer", "com.bjango.istatmenus",
                            "com.surteesstudios.Bartender", "com.example..invalid"].enumerated() {
            let protected = try fixture("Protected-\(index).app", id, under: root)
            let nested = try fixture("Helper.app", helper, under: protected.appendingPathComponent("Contents/Helpers"))
            check(owner(id, protected) == nil && owner(helper, nested) == nil,
                  "neither a protected app nor its helper can be targeted")
        }
        let alias = root.appendingPathComponent("Alias.app")
        try files.createSymbolicLink(at: alias, withDestinationURL: parent)
        check(owner(app, alias) == nil, "refuse a linked app")
        let folder = parent.appendingPathComponent("Contents/Helpers")
        try files.createSymbolicLink(at: folder, withDestinationURL: login)
        check(owner(helper, folder.appendingPathComponent("Status.app")) == nil,
              "refuse a linked intermediate directory even inside the same app")
        let info = parent.appendingPathComponent("Contents/Info.plist")
        let moved = root.appendingPathComponent("saved.plist")
        try files.moveItem(at: info, to: moved)
        try files.createSymbolicLink(at: info, withDestinationURL: moved)
        check(owner(app, parent) == nil && owner(helper, child) == nil,
              "do not use cached identity or follow a linked Info.plist")
    }

    static func main() throws {
        try testOwners()
        let app = "com.example.writer"
        let helper = "com.example.writer.helper"
        let rows = fixture([(app, true, [app, helper])])

        let first = try! NativeSwitches.plan(data: rows,
                                             desired: [app, helper],
                                             owners: [helper: app],
                                             previous: [], held: [])
        check(first.hidden == [app, helper], "new claim hides every listed member")
        check(first.claims == [NativeSwitches.Claim(owner: app, members: [app, helper])],
              "claim records the complete owner group")
        check(readRows(first.data)[0].1 == false, "new claim only flips isAllowed")

        let stable = try! NativeSwitches.plan(data: first.data,
                                              desired: [app, helper],
                                              owners: [helper: app],
                                              previous: first.claims, held: first.held)
        check(stable.hidden == [app, helper] && stable.claims == first.claims,
              "rebasing an owned false row keeps the claim")

        let preDisabled = fixture([(app, false, [app, helper])])
        let untouched = try! NativeSwitches.plan(data: preDisabled,
                                                 desired: [app, helper],
                                                 owners: [helper: app], previous: [], held: [])
        check(untouched.hidden.isEmpty && untouched.claims.isEmpty,
              "pre-disabled rows are never adopted")
        check(readRows(untouched.data)[0].1 == false, "pre-disabled setting is preserved")

        let missingHelper = try! NativeSwitches.plan(data: rows,
                                                     desired: [app], owners: [helper: app],
                                                     previous: [], held: [])
        check(missingHelper.hidden.isEmpty && !missingHelper.unresolved && missingHelper.data == rows,
              "partial helper requests skipped")

        let userEnabled = try! NativeSwitches.plan(data: rows,
                                                   desired: [app, helper], owners: [helper: app],
                                                   previous: first.claims, held: first.held)
        // `rows` is enabled, while the previous claim says Tuckbar owned the
        // false value. Treat this as an explicit user override.
        check(userEnabled.claims.isEmpty && userEnabled.held == [app, helper],
              "a user re-enable releases the whole claim")

        let restored = try! NativeSwitches.plan(data: first.data,
                                                desired: [], owners: [helper: app],
                                                previous: first.claims, held: first.held)
        check(restored.claims.isEmpty && restored.hidden.isEmpty,
              "an intentional restore removes the claim")
        check(readRows(restored.data)[0].1, "an intentional restore sets isAllowed true")

        let absent = try! NativeSwitches.plan(data: fixture([]), desired: [], owners: [:],
                                              previous: first.claims, held: [])
        check(absent.unresolved && absent.claims == first.claims,
              "a missing row remains recoverable")

        do {
            _ = try NativeSwitches.plan(data: Data([0x01]), desired: [], owners: [:],
                                        previous: [], held: [])
            check(false, "malformed plist throws")
        } catch { check(error as? NativeSwitches.Error == .invalidPropertyList,
                        "malformed plist has a stable error") }

        let unknown = try! NativeSwitches.plan(
            data: rows,
            desired: [app, helper], owners: [:], previous: [], held: [])
        check(unknown.hidden.isEmpty && unknown.claims.isEmpty && !unknown.unresolved && unknown.data == rows,
              "unknown helper does not authorize a write")

        let second = "com.example.other"
        func plan(_ data: Data, _ wanted: Set<String> = [app, helper, second],
                  _ prior: [NativeSwitches.Claim] = [], _ held: Set<String> = []) -> NativeSwitches.Plan {
            try! NativeSwitches.plan(data: data, desired: wanted, owners: [helper: app],
                                     previous: prior, held: held)
        }
        func binary(_ object: Any) -> Data {
            try! PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
        }
        func noWrite(_ data: Data, _ message: String) {
            let value = plan(data)
            check(value.data == data && value.claims.isEmpty && value.hidden.isEmpty &&
                  !value.unresolved, message)
        }
        check(stable.data == first.data, "no-op preserves bytes")
        check(restored.held.isEmpty && plan(restored.data).hidden == [app, helper],
              "intentional temporary reveal can be hidden again")
        check(plan(rows, [app, helper], [], userEnabled.held).data == rows,
              "an external override survives subsequent scans")
        let helperOnly = fixture([(app, true, [helper])])
        let throughHelper = plan(helperOnly, [helper])
        check(throughHelper.hidden == [helper] && throughHelper.claims.first?.owner == app,
              "an outer app can be represented solely by its validated helper")
        // A live helper or parent can appear before macOS updates the
        // switch membership. Leave that app alone while managing others.
        let sibling = "com.example.writer.sibling"
        for (listed, live) in [([app], [app: app, helper: app]),
                               ([helper], [app: app, helper: app]),
                               ([helper], [helper: app, sibling: app]),
                               ([app, helper], [app: app, helper: app, sibling: app])] {
            let data = fixture([(app, true, listed), (second, true, [second])])
            let desired = Set(live.keys).union([second])
            let partial = try NativeSwitches.plan(data: data, desired: desired, owners: live,
                                                  previous: [], held: [])
            check(partial.hidden == [second] && readRows(partial.data).map { $0.1 } == [true, false],
                  "an incomplete app switch cannot cover a newly observed sibling")
        }
        let newSibling = try NativeSwitches.plan(data: throughHelper.data, desired: [helper, sibling],
                                                 owners: [helper: app, sibling: app],
                                                 previous: throughHelper.claims, held: [])
        check(newSibling.claims.isEmpty && newSibling.hidden.isEmpty && readRows(newSibling.data)[0].1,
              "release an exact singleton when a new sibling makes it ambiguous")
        let afterExit = try! NativeSwitches.plan(data: throughHelper.data, desired: [], owners: [:],
                                                  previous: throughHelper.claims, held: [])
        check(readRows(afterExit.data)[0].1 && afterExit.claims.isEmpty && !afterExit.unresolved,
              "an exited helper no longer needs a live mapping for rollback")
        let replaced = fixture([(app, false, [app])])
        let mismatch = plan(replaced, [], first.claims)
        check(mismatch.data == replaced && mismatch.unresolved && mismatch.claims == first.claims &&
              mismatch.hidden.isEmpty, "never restore changed membership")
        let cross = fixture([(app, true, [app, helper]), (second, true, [second, helper])])
        noWrite(cross, "cross-linked helper quarantines both rows")
        noWrite(fixture([(app, true, [app]), (app, true, [app])]), "duplicate owner")
        noWrite(fixture([(app, true, [app, app])]), "duplicate member")
        noWrite(fixture([(app, true, [app, second])]), "unrelated member")
        noWrite(fixture([(app, true, [])]), "missing location")
        let protected = ["com.apple.controlcenter", "COM.APPLE.test", "com.bjango.istatmenus",
                         "com.bjango.istatmenus.status", "local.tuckbar.MenuDrawer",
                         "com.surteesstudios.Bartender", "", " test.app", "foo..app"]
        for id in protected {
            let value = fixture([(id, true, [id])])
            check(plan(value, [id]).data == value, "protected or malformed owner must stay untouched")
        }
        for flag: Any in [1, 0, "true", Data()] {
            let invalid: [String: Any] = ["location": location(app), "menuItemLocations": [location(app)],
                                          "isAllowed": flag]
            noWrite(binary([location(app), invalid]), "reject non-Boolean isAllowed")
        }
        let foreign: [String: Any] = ["adhocBinary": ["_0": ["relative": "file:///example"]]]
        let mixed: [String: Any] = ["location": location(app),
                                     "menuItemLocations": [location(app), foreign], "isAllowed": true]
        noWrite(binary([location(app), mixed]), "unknown locations never authorize mixed writes")
        let custom: [String: Any] = ["location": location(second), "menuItemLocations": [location(second)],
                                     "isAllowed": true, "untouched": [1,2,3]]
        let disallowed: [String: Any] = ["location": location(app), "menuItemLocations": [location(app)],
                                         "isAllowed": false]
        let extras = binary([location(app), disallowed, location(second), custom, foreign,
                             ["location": foreign, "isAllowed": true, "menuItemLocations": [foreign]]])
        let changed = plan(extras)
        let decoded = try! PropertyListSerialization.propertyList(from: changed.data, options: [],
                                                                   format: nil) as! [[String: Any]]
        check(changed.hidden == [second] && !changed.unresolved && decoded[1]["isAllowed"] as? Bool == false &&
              decoded[3]["isAllowed"] as? Bool == false && decoded[3]["untouched"] as? [Int] == [1,2,3] &&
              decoded[5]["isAllowed"] as? Bool == true, "only change the switch of the requested known owner")
        let reordered = fixture([(second, false, [second]), (app, false, [helper, app])])
        let rebase = plan(reordered, [], first.claims)
        check(readRows(rebase.data).map { $0.1 } == [false, true] && !rebase.unresolved,
              "restore exact membership after reordering without changing another user's switch")
        let mixedRestore = fixture([(app, false, [app]), (second, false, [second])])
        let partial = plan(mixedRestore, [], first.claims + [.init(owner: second, members: [second])])
        check(partial.unresolved && partial.claims == first.claims && partial.hidden.isEmpty &&
              readRows(partial.data).map { $0.1 } == [false, true],
              "restore safe rows while preserving changed rows for recovery")
        let caseAlias = fixture([(app, true, [app]), (app.uppercased(), true, [app.uppercased()])])
        noWrite(caseAlias, "case-variant aliases cannot prove a unique switch")
        let missingLocation: [String: Any] = ["menuItemLocations": [location(app)], "isAllowed": true]
        noWrite(binary([location(app), missingLocation]), "a missing owner cannot be inferred from the key")
        let mismatched: [String: Any] = ["location": location(second),
                                         "menuItemLocations": [location(app)], "isAllowed": true]
        noWrite(binary([location(app), mismatched]), "a mismatched owner cannot authorize a switch")
        let untrusted = binary([location(second), mixed, location(app),
                                ["location": location(app), "isAllowed": true, "menuItemLocations": [location(app)]]])
        noWrite(untrusted, "an invalid reference still quarantines an otherwise valid app")
        let selfHelper = fixture([(helper, true, [helper])])
        noWrite(selfHelper, "a helper cannot authorize its own false parentage")
        for map in [[app: second, helper: app], [app: app, helper: second],
                    [helper: app, helper.uppercased(): second], [helper: app, app.uppercased(): app]] {
            let result = try NativeSwitches.plan(data: helperOnly, desired: [helper], owners: map,
                                                 previous: [], held: [])
            check(result.data == helperOnly && result.claims.isEmpty,
                  "contradictory, chained, or case-ambiguous owner evidence cannot authorize a switch")
        }
        let changedParent = try NativeSwitches.plan(data: throughHelper.data, desired: [helper],
                                                    owners: [helper: second], previous: throughHelper.claims, held: [])
        check(changedParent.claims.isEmpty && readRows(changedParent.data)[0].1,
              "a conflicting live parent still permits exact rollback")
        check(plan(helperOnly, [helper], [], [app.uppercased()]).data == helperOnly,
              "case variants cannot bypass holds")
        let partialRef: [String: Any] = ["location": location(second), "isAllowed": true,
                                         "menuItemLocations": [["bundle": ["_1": "  " + helper.uppercased()]]]]
        let active: [String: Any] = ["location": location(app), "isAllowed": true,
                                     "menuItemLocations": [location(helper)]]
        noWrite(binary([location(app), active, location(second), partialRef]),
                "a malformed second location still reserves the helper")
        var extra = active
        extra["alternate"] = location(helper.uppercased())
        noWrite(binary([location(app), extra]), "an unrecognized extra location cannot repeat an existing member")
        var disabled = active
        disabled["isAllowed"] = false
        let disputed = binary([location(app), disabled, location(second), partialRef])
        let pending = plan(disputed, [], throughHelper.claims)
        check(pending.unresolved && pending.claims == throughHelper.claims && pending.data == disputed,
              "a conflicting malformed row keeps an exact claim pending for recovery")
        let withHold = plan(throughHelper.data, [helper], throughHelper.claims, [app])
        check(withHold.hidden.isEmpty && withHold.claims.isEmpty && readRows(withHold.data)[0].1,
              "a held outer owner protects a subordinate switch")
        let encoded = try! PropertyListEncoder().encode(first.claims)
        let decodedClaims = try! PropertyListDecoder().decode([NativeSwitches.Claim].self, from: encoded)
        check(decodedClaims == first.claims, "stable recovery claim coding")
        for invalid in [[app, app], [String]()] {
            let bytes = try JSONSerialization.data(withJSONObject: ["owner": app, "members": invalid])
            do {
                _ = try JSONDecoder().decode(NativeSwitches.Claim.self, from: bytes)
                check(false, "an invalid journal must never be repaired by Set decoding")
            } catch { check(error as? NativeSwitches.Error == .invalidLedger, "malformed membership rejected") }
        }
        let waiting = fixture([(second, true, [second])])
        let blocked = plan(waiting, [second], first.claims)
        check(blocked.data == waiting && blocked.claims == first.claims && blocked.unresolved,
              "recovery must finish before another row is claimed")
        let odd = binary([location(app)])
        for invalid in [odd, binary(["not": "an array"])] {
            do {
                _ = try NativeSwitches.plan(data: invalid, desired: [], owners: [:], previous: [], held: [])
                check(false, "bad root must throw")
            } catch { check(true, "bad root rejected") }
        }
        do {
            _ = try NativeSwitches.plan(data: first.data, desired: [], owners: [:],
                                        previous: first.claims + first.claims, held: [])
            check(false, "duplicate claim should fail")
        } catch { check(error as? NativeSwitches.Error == .invalidLedger, "duplicate claim rejected") }
        print("Native switch planning passed \(checks) checks.")
    }
}
