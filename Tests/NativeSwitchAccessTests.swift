// Concatenate with NativeSwitchAccess.swift, then link NativeSession, NativeSwitches
// and BarPolicy. No GUI or user defaults.
// TUCKBAR_TEST_NATIVE_PREFERENCES=1 also exercises the real bookmark
// and CFPreferences services with a unique, private temporary plist only.
import AppKit
import Foundation

func L(_ english: String, _ chinese: String) -> String { english }

private final class FixtureStore: NativeSwitchAccess.BookmarkStore { var saved: Data? }

private final class FixturePanel: NativeSwitchAccess.PanelPresenter {
    var expectedURL: URL?
    var response: URL?
    var presents = 0
    var delay = false
    var reply: ((URL?) -> Void)?

    @MainActor
    func present(expectedURL: URL, completion: @escaping (URL?) -> Void) {
        presents += 1
        self.expectedURL = expectedURL
        if delay { reply = completion } else { completion(response) }
    }
}

private final class FixtureBookmarks: NativeSwitchAccess.BookmarkAccess {
    var created: [URL] = []
    var afterCreation: (() -> Void)?
    var resolved: URL?
    var stale = false
    var renewalFails = false

    func makeBookmark(for url: URL) throws -> Data {
        if renewalFails { throw NativeSwitchAccess.AccessError.unavailable }
        created.append(url)
        afterCreation?()
        return Data((url.path + "#\(created.count)").utf8)
    }

    func withAuthorizedURL<T>(_ bookmark: Data, expectedURL: URL,
                              operation: (URL, Bool) throws -> T) throws -> T {
        guard let resolved else { throw NativeSwitchAccess.AccessError.staleBookmark }
        guard resolved.standardizedFileURL == expectedURL.standardizedFileURL else {
            throw NativeSwitchAccess.AccessError.wrongFile
        }
        return try operation(resolved, stale)
    }
}

private final class FixturePreferences: NativeSwitchAccess.PreferenceAccess {
    var values: [String: Data] = [:]
    var syncCount = 0
    var writes: [(String, String, Data)] = []
    var synchronizeResult = true
    var afterWrite: Data?
    var afterRead: (() -> Void)?
    var failAtSync: Int?
    var cacheOnly = false
    var pendingFlush: (() -> Void)?

    func synchronize(domain: String) -> Bool {
        syncCount += 1
        if let flush = pendingFlush {
            pendingFlush = nil
            flush()
        }
        return synchronizeResult && failAtSync != syncCount
    }

    func value(domain: String, key: String) -> Data? {
        defer { afterRead?() }
        return values[domain + "|" + key]
    }

    func setValue(_ value: Data, domain: String, key: String) -> Bool {
        writes.append((domain, key, value))
        values[domain + "|" + key] = afterWrite ?? value
        if !cacheOnly {
            try! saveFixture(afterWrite ?? value, at: URL(fileURLWithPath: domain + ".plist"))
        }
        return true
    }
}

private func saveFixture(_ value: Any, at file: URL, marker: String = "original") throws {
    let dictionary: [String: Any] = ["trackedApplications": value, "untouched": marker,
                                      "nested": ["flags": [true, false], "bytes": Data([0x42])]]
    try PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0)
        .write(to: file, options: .atomic)
}

@main
@MainActor
private enum NativeSwitchAccessTests {
    static var checks = 0

    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        guard condition() else { fatalError("NativeSwitchAccess: \(message)") }
    }

    static func expect(_ expected: NativeSwitchAccess.AccessError, _ operation: () throws -> Void) {
        do {
            try operation()
            fatalError("Expected a rejected operation")
        } catch let error as NativeSwitchAccess.AccessError {
            check(error == expected, "unexpected access failure")
        } catch {
            fatalError("Unexpected non-access failure")
        }
    }

    static func main() throws {
        let systemTest = ProcessInfo.processInfo.environment["TUCKBAR_TEST_NATIVE_PREFERENCES"] == "1"
        let path = systemTest ? "/private/tmp" : FileManager.default.temporaryDirectory.path
        let physical = realpath(path, nil)!
        defer { free(physical) }
        let fixtureRoot = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
            .appendingPathComponent("tuckbar-native-switch-fixture-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: fixtureRoot, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: fixtureRoot) }

        let store = FixtureStore()
        let panel = FixturePanel()
        let bookmarks = FixtureBookmarks()
        let preferences = FixturePreferences()
        let expected = NativeSwitchAccess.expectedPreferencesFileURL(home: fixtureRoot)
        let access = NativeSwitchAccess(store: store, expectedFile: expected, panelPresenter: panel,
                                        bookmarks: bookmarks, preferences: preferences)

        check(!access.hasBookmark, "starts without consent")
        expect(.noConsent) { _ = try access.read() }
        expect(.noConsent) { try access.replace(Data([1]), with: Data([2])) }
        check(preferences.syncCount == 0 && panel.presents == 0, "no prompt or domain access without consent")
        var completion: [Bool] = []
        panel.response = nil
        access.request { completion.append($0) }
        check(completion == [false], "cancel is a no-op")
        check(!access.hasBookmark && bookmarks.created.isEmpty && panel.presents == 1,
              "cancel writes nothing")

        let parent = expected.deletingLastPathComponent()
        try! FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let old = Data([1, 2]), new = Data([3, 4])
        try saveFixture(old, at: expected)
        let alternate = parent.appendingPathComponent("unrelated.plist")
        try Data([0]).write(to: alternate)
        for wrong in [alternate, parent, expected.appendingPathExtension("bak"),
                      URL(string: expected.absoluteString + "?other")!,
                      URL(string: expected.absoluteString + "#other")!] {
            panel.response = wrong
            completion.removeAll()
            access.request { completion.append($0) }
            check(completion == [false] && !access.hasBookmark && bookmarks.created.isEmpty, "reject wrong file")
        }
        panel.response = expected
        completion.removeAll()
        access.request { completion.append($0) }
        check(completion == [true] && access.hasBookmark && bookmarks.created == [expected],
              "chosen exact file stores bookmark")
        check(panel.expectedURL == expected,
              "production chooser is pinned to the exact path")

        // The injected bookmark resolves only the fixture URL. The preference
        // domain is still a private in-memory map, never the real CFPreferences domain.
        let prior = store.saved
        panel.response = nil
        completion.removeAll()
        access.request { completion.append($0) }
        check(completion == [false] && store.saved == prior, "cancel preserves an existing bookmark")
        bookmarks.resolved = alternate
        expect(.wrongFile) { _ = try access.read() }
        check(preferences.syncCount == 0, "redirected bookmark never reaches the domain")
        bookmarks.resolved = expected
        let domain = expected.deletingPathExtension().path
        check(domain == fixtureRoot.path + "/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter",
              "Only the exact fixture domain without the plist suffix is used")
        let key = "trackedApplications"
        expect(.readFailed) { _ = try access.read() }
        preferences.values[domain + "|" + key] = old
        check(try! access.read() == old && preferences.syncCount == 0,
              "agreed reads and missing cache entries never flush cached settings")
        try! access.replace(old, with: new)
        check(preferences.writes.count == 1 && preferences.writes[0].0 == domain &&
              preferences.writes[0].1 == key && preferences.writes[0].2 == new &&
              preferences.syncCount == 2, "replace uses one key and verifies after sync")

        do {
            try access.replace(old, with: Data([9]))
            fatalError("conflict was not rejected")
        } catch NativeSwitchAccess.AccessError.conflict {
            check(preferences.writes.count == 1, "conflict does not write")
        } catch {
            fatalError("unexpected conflict error \(error)")
        }

        preferences.values[domain + "|" + key] = new
        bookmarks.stale = true
        bookmarks.renewalFails = true
        expect(.staleBookmark) { _ = try access.read() }
        check(store.saved == prior, "failed renewal preserves the old grant for recovery")
        bookmarks.renewalFails = false
        panel.response = expected
        completion.removeAll()
        bookmarks.stale = false
        access.request { completion.append($0) }
        check(completion == [true] && bookmarks.created.count == 2, "explicit regrant after stale bookmark")
        try access.replace(new, with: new)
        check(preferences.writes.count == 1, "unchanged data avoids a write")
        preferences.synchronizeResult = false
        expect(.synchronizeFailed) { try access.replace(new, with: old) }
        check(preferences.writes.count == 1, "synchronization failure prevents writes")
        preferences.synchronizeResult = true
        preferences.values.removeAll()
        expect(.readFailed) { try access.replace(new, with: old) }
        preferences.values[domain + "|" + key] = new
        try saveFixture("wrong type", at: expected)
        expect(.readFailed) { _ = try access.read() }
        expect(.readFailed) { try access.replace(new, with: old) }
        try Data([0, 1]).write(to: expected, options: .atomic)
        expect(.readFailed) { _ = try access.read() }

        let previousGrant = store.saved
        try saveFixture(old, at: expected, marker: "changed by another writer")
        bookmarks.stale = true
        expect(.conflict) { _ = try access.read() }
        check(store.saved != previousGrant, "safe atomic replacement renews scope even with a stale cache")
        bookmarks.stale = false
        expect(.conflict) { try access.replace(new, with: old) }
        expect(.conflict) { try access.replace(old, with: new) }
        check(preferences.writes.count == 1, "neither a stale caller nor a stale cache may overwrite disk")
        try saveFixture(new, at: expected)
        preferences.afterWrite = Data([7])
        expect(.verificationFailed) { try access.replace(new, with: old) }
        check(preferences.writes.count == 2, "no blind retry when verification fails")
        preferences.afterWrite = nil
        preferences.failAtSync = preferences.syncCount + 2
        expect(.writeFailed) { try access.replace(Data([7]), with: new) }
        check(preferences.writes.count == 3, "failed commit does not replay a write")
        preferences.failAtSync = nil
        preferences.cacheOnly = true
        expect(.verificationFailed) { try access.replace(new, with: old) }
        expect(.conflict) { _ = try access.read() }
        try verifyFixture(expected, value: new, marker: "original")
        preferences.cacheOnly = false
        preferences.values[domain + "|" + key] = new
        check(try! access.read() == new, "reads resume when cache and disk agree")
        check(NativeSwitchAccess.AccessError.synchronizeFailed.guaranteesNoWrite &&
              NativeSwitchAccess.AccessError.readFailed.guaranteesNoWrite &&
              NativeSwitchAccess.AccessError.conflict.guaranteesNoWrite &&
              !NativeSwitchAccess.AccessError.writeFailed.guaranteesNoWrite &&
              !NativeSwitchAccess.AccessError.verificationFailed.guaranteesNoWrite,
              "preflight failures and uncertain commits use different journal policies")

        let fm = FileManager.default
        let saved = parent.appendingPathComponent("saved.plist")
        let latestGrant = store.saved
        bookmarks.stale = true
        try fm.moveItem(at: expected, to: saved)
        try fm.createSymbolicLink(at: expected, withDestinationURL: saved)
        expect(.wrongFile) { _ = try access.read() }
        completion.removeAll()
        access.request { completion.append($0) }
        check(completion == [false] && store.saved == latestGrant, "symlink cannot replace consent")
        bookmarks.stale = false
        try fm.removeItem(at: expected)
        try fm.linkItem(at: saved, to: expected)
        expect(.wrongFile) { _ = try access.read() }
        try fm.removeItem(at: expected)
        try fm.moveItem(at: saved, to: expected)
        let moved = parent.deletingLastPathComponent().appendingPathComponent("moved", isDirectory: true)
        try fm.moveItem(at: parent, to: moved)
        try fm.createSymbolicLink(at: parent, withDestinationURL: moved)
        expect(.wrongFile) { _ = try access.read() }
        try fm.removeItem(at: parent)
        try fm.moveItem(at: moved, to: parent)
        preferences.afterRead = {
            try! fm.moveItem(at: expected, to: saved)
            try! fm.createSymbolicLink(at: expected, withDestinationURL: saved)
        }
        expect(.wrongFile) { try access.replace(new, with: old) }
        check(preferences.writes.count == 4, "substitution after the fresh read blocks the write")
        preferences.afterRead = nil
        try fm.removeItem(at: expected)
        try fm.moveItem(at: saved, to: expected)
        panel.delay = true
        completion.removeAll()
        access.request { completion.append($0) }
        access.request { completion.append($0) }
        check(completion == [false], "overlapping request does not open a second panel")
        access.forget()
        panel.reply?(expected)
        check(completion == [false, false] && !access.hasBookmark, "late selection cannot undo forget")
        check(preferences.writes.count == 4, "forget removes only local consent")
        try checkCacheOnlyRecovery(in: fixtureRoot)
        try checkConcurrentEdits(in: fixtureRoot)
        if systemTest {
            try checkSystemBackend(in: fixtureRoot)
        }
        print("NativeSwitchAccess checks=\(checks)")
    }

    static func checkConcurrentEdits(in root: URL) throws {
        let file = root.appendingPathComponent("race.plist")
        let keys = file.deletingPathExtension().path + "|trackedApplications"
        let store = FixtureStore(), panel = FixturePanel(), bookmarks = FixtureBookmarks()
        let preferences = FixturePreferences()
        let access = NativeSwitchAccess(store: store, expectedFile: file, panelPresenter: panel,
                                        bookmarks: bookmarks, preferences: preferences)
        let cached = Data([1]), external = Data([2]), proposed = Data([3])
        try saveFixture(cached, at: file)
        panel.response = file
        bookmarks.resolved = file
        access.request { granted in check(granted, "Created original fixture grant") }
        let original = store.saved
        preferences.values[keys] = cached
        check(try! access.read() == cached, "Initial comparison agreed")
        try saveFixture(external, at: file)
        // A synchronization can flush pending local edits. An already
        // observable mismatch must be rejected before that side effect.
        preferences.pendingFlush = { try! saveFixture(cached, at: file) }
        var refused = false
        do { try access.replace(cached, with: proposed) }
        catch NativeSwitchAccess.AccessError.conflict { refused = true }
        let preserved = refused && preferences.syncCount == 0 && preferences.writes.isEmpty

        // A valid selection can disappear while the new bookmark is made.
        // The previous grant must remain available for recovery.
        bookmarks.afterCreation = { try! FileManager.default.removeItem(at: file) }
        var granted = false
        access.request { granted = $0 }
        let keptGrant = !granted && store.saved == original
        guard preserved && keptGrant else {
            print("FAIL: stale cache syncs=\(preferences.syncCount) writes=\(preferences.writes.count)",
                  "old grant preserved=\(keptGrant)")
            exit(1)
        }
        checks += 2
    }

    static func checkCacheOnlyRecovery(in root: URL) throws {
        let file = root.appendingPathComponent("pending.plist")
        let journal = root.appendingPathComponent("session/undo.json")
        let id = "org.example.target"
        let location = ["bundle": ["_0": id]]
        let row: [String: Any] = ["location": location, "menuItemLocations": [location], "isAllowed": true]
        let initial = try PropertyListSerialization.data(fromPropertyList: [location, row], format: .binary, options: 0)
        try saveFixture(initial, at: file)
        let bookmarks = FixtureBookmarks(), preferences = FixturePreferences(), panel = FixturePanel()
        let access = NativeSwitchAccess(store: FixtureStore(), expectedFile: file, panelPresenter: panel,
                                        bookmarks: bookmarks, preferences: preferences)
        panel.response = file
        bookmarks.resolved = file
        access.request { granted in check(granted, "fixture consent granted") }
        let key = file.deletingPathExtension().path + "|trackedApplications"
        preferences.values[key] = initial
        preferences.cacheOnly = true
        func makeSession() -> NativeSession {
            NativeSession(journalURL: journal, read: access.read, replace: access.replace)
        }
        let staged: Data
        do {
            let session = makeSession()
            expect(.verificationFailed) { try session.apply([id], owners: [id: id]) }
            staged = try Data(contentsOf: journal)
            let syncs = preferences.syncCount
            var refused = false
            do { try session.restore() } catch NativeSwitchAccess.AccessError.conflict { refused = true }
            check(refused && session.recoveryPending && (try? Data(contentsOf: journal)) == staged,
                  "a disk-only original must not clear the journal while a hide is pending in cache")
            check(preferences.syncCount == syncs && preferences.writes.count == 1,
                  "checking a pending hide must not flush the cache or write again")
        }
        let restart = makeSession()
        expect(.conflict) { try restart.restore() }
        guard let delayed = preferences.values.removeValue(forKey: key), delayed != initial else {
            fatalError("expected a cached hide")
        }
        expect(.readFailed) { try restart.restore() }
        check(restart.recoveryPending && (try? Data(contentsOf: journal)) == staged,
              "a restart and a missing cache entry both retain the exact undo record")
        preferences.values[key] = delayed
        preferences.cacheOnly = false
        try saveFixture(delayed, at: file)
        try restart.restore()
        check(!restart.active && !FileManager.default.fileExists(atPath: journal.path) &&
              preferences.writes.count == 2, "restore once after a delayed hide reaches disk")
        let restored = try access.read()
        let rows = try PropertyListSerialization.propertyList(from: restored, format: nil) as? NSArray
        check(rows == [location, row] as NSArray, "restore the original row and its visibility")
        try verifyFixture(file, value: restored, marker: "original")
    }

    static func checkSystemBackend(in fixtureRoot: URL) throws {
        // Use an opaque, one-off domain for both checks, never the name of
        // a real system domain. Group Containers can be treated specially
        // by cfprefsd even when the path lives in a temporary directory.
        let name = "group.fixture." + UUID().uuidString
        let file = fixtureRoot.appendingPathComponent(name + ".plist", isDirectory: false)
        precondition(fixtureRoot.deletingLastPathComponent().path == "/private/tmp")
        precondition(file.path.hasPrefix(fixtureRoot.path + "/"))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data([10, 11]), changed = Data([12, 13]), external = Data([14, 15])
        try saveFixture(original, at: file)
        let store = FixtureStore(), panel = FixturePanel()
        let access = NativeSwitchAccess(store: store, expectedFile: file, panelPresenter: panel,
                                        bookmarks: NativeSwitchAccess.SystemBookmarkAccess(),
                                        preferences: NativeSwitchAccess.SystemPreferenceAccess())
        panel.response = file
        var granted = false
        access.request { granted = $0 }
        check(granted && access.hasBookmark, "security-scoped fixture bookmark created without UI")
        let initialGrant = store.saved
        check(try! access.read() == original, "real initial disk read")
        try access.replace(original, with: changed)
        check(try! access.read() == changed, "real save can be read with the same grant")
        if initialGrant != store.saved { print("Renewed a stale fixture bookmark after CFPreferences save") }
        try verifyFixture(file, value: changed, marker: "original")
        try access.replace(changed, with: original)
        try verifyFixture(file, value: original, marker: "original")
        try saveFixture(external, at: file, marker: "external")
        do {
            let current = try access.read()
            check(current == external, "a same-path replacement is readable after the cache catches up")
        } catch NativeSwitchAccess.AccessError.conflict {
            // The daemon need not have observed the external replacement yet.
            try verifyFixture(file, value: external, marker: "external")
        }
        expect(.conflict) { try access.replace(original, with: changed) }
        try verifyFixture(file, value: external, marker: "external")
        access.forget()
        expect(.noConsent) { _ = try access.read() }
        print("NativeSwitchAccess private CFPreferences and scoped bookmark fixture passed")

        let containerName = "group.fixture." + UUID().uuidString
        let container = fixtureRoot.appendingPathComponent("Library/Group Containers/" + containerName,
                                                            isDirectory: true)
        let nested = container.appendingPathComponent("Library/Preferences/" + containerName + ".plist",
                                                       isDirectory: false)
        precondition(nested.path.hasPrefix(fixtureRoot.path + "/"))
        try FileManager.default.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
        try saveFixture(original, at: nested)
        let nestedAccess = NativeSwitchAccess(store: store, expectedFile: nested, panelPresenter: panel,
                                              bookmarks: NativeSwitchAccess.SystemBookmarkAccess(),
                                              preferences: NativeSwitchAccess.SystemPreferenceAccess())
        panel.response = nested
        nestedAccess.request { granted = $0 }
        check(granted, "authorized synthetic container plist")
        do {
            let current = try nestedAccess.read()
            check(current == original, "read the synthetic container when its domain is available")
            try nestedAccess.replace(original, with: changed)
            try verifyFixture(nested, value: changed, marker: "original")
            try nestedAccess.replace(changed, with: original)
            print("Synthetic group container supports absolute-path CFPreferences writes")
        } catch NativeSwitchAccess.AccessError.readFailed {
            // A synthetic directory is not a registered application group.
            // On systems where this domain is unavailable, refuse to write.
            print("Synthetic group container unavailable to CFPreferences, refused the write")
        }
        try verifyFixture(nested, value: original, marker: "original")
        nestedAccess.forget()
    }

    static func verifyFixture(_ file: URL, value: Data, marker: String) throws {
        let bytes = try Data(contentsOf: file)
        let disk = try PropertyListSerialization.propertyList(from: bytes, format: nil) as! NSDictionary
        let expected: NSDictionary = ["trackedApplications": value, "untouched": marker,
                                       "nested": ["flags": [true, false], "bytes": Data([0x42])]]
        check(disk == expected, "fresh disk parse confirms the target value and every unrelated entry")
    }
}
