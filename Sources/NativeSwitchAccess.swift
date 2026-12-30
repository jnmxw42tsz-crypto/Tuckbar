import AppKit
import Foundation
import UniformTypeIdentifiers

/// Optional, user-consented access to the one Control Center preferences file
/// used by the native switch path. Construction performs no file access.
@MainActor
final class NativeSwitchAccess {
    enum AccessError: Error, Equatable {
        case noConsent
        case staleBookmark
        case invalidBookmark
        case wrongFile
        case unavailable
        case conflict
        case synchronizeFailed
        case readFailed
        case writeFailed
        case verificationFailed

        // Only errors raised before calling CFPreferencesSetValue may discard
        // the staged journal. A failed commit can still have reached disk.
        var guaranteesNoWrite: Bool {
            switch self {
            case .noConsent, .staleBookmark, .invalidBookmark, .wrongFile, .unavailable,
                 .conflict, .synchronizeFailed, .readFailed: return true
            case .writeFailed, .verificationFailed: return false
            }
        }
    }

    static let trackedApplicationsKey = "trackedApplications"
    nonisolated static let bookmarkDefaultsKey = "NativeSwitchAccess.ControlCenterPreferencesBookmark"

    // Kept internal so tests can construct private temporary fixtures without
    // touching the real domain. Production always uses the current user's home.
    static func expectedPreferencesFileURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Group Containers", isDirectory: true)
            .appendingPathComponent("group.com.apple.controlcenter", isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Preferences", isDirectory: true)
            .appendingPathComponent("group.com.apple.controlcenter.plist", isDirectory: false)
    }

    fileprivate protocol BookmarkStore {
        var saved: Data? { get set }
    }

    private final class AppBookmarkStore: BookmarkStore {
        let defaults: UserDefaults
        init(_ defaults: UserDefaults) { self.defaults = defaults }
        var saved: Data? {
            get { defaults.data(forKey: NativeSwitchAccess.bookmarkDefaultsKey) }
            set {
                if let newValue { defaults.set(newValue, forKey: NativeSwitchAccess.bookmarkDefaultsKey) }
                else { defaults.removeObject(forKey: NativeSwitchAccess.bookmarkDefaultsKey) }
            }
        }
    }

    private var store: any BookmarkStore
    private let expected: URL
    private let panelPresenter: any PanelPresenter
    private let bookmarks: any BookmarkAccess
    private let preferences: any PreferenceAccess
    private var requestID: UUID?

    var hasBookmark: Bool {
        guard let data = store.saved else { return false }
        return !data.isEmpty
    }

    init(defaults: UserDefaults) {
        self.store = AppBookmarkStore(defaults)
        self.expected = Self.expectedPreferencesFileURL()
        self.panelPresenter = SystemPanelPresenter()
        self.bookmarks = SystemBookmarkAccess()
        self.preferences = SystemPreferenceAccess()
    }

    // Dependency injection is internal and exists for offline tests only.
    fileprivate init(store: any BookmarkStore, expectedFile: URL,
         panelPresenter: any PanelPresenter,
         bookmarks: any BookmarkAccess,
         preferences: any PreferenceAccess) {
        self.store = store
        self.expected = expectedFile
        self.panelPresenter = panelPresenter
        self.bookmarks = bookmarks
        self.preferences = preferences
    }

    /// Present the file chooser after an explicit user gesture. Cancellation
    /// leaves both the bookmark and the preference domain untouched.
    func request(completion: @escaping (Bool) -> Void) {
        guard requestID == nil else { completion(false); return }
        let ticket = UUID()
        requestID = ticket
        panelPresenter.present(expectedURL: expected) { [weak self] selected in
            guard let self, self.requestID == ticket else { completion(false); return }
            self.requestID = nil
            guard let selected, Self.isAllowedSelection(selected, expected: self.expected) else {
                completion(false)
                return
            }
            do {
                let bookmark = try self.bookmarks.makeBookmark(for: selected)
                // The selected file may disappear or become a link while
                // macOS creates the grant. Keep the old recovery bookmark.
                guard !bookmark.isEmpty, Self.isAllowedSelection(selected, expected: self.expected) else {
                    completion(false)
                    return
                }
                self.store.saved = bookmark
                completion(true)
            } catch {
                completion(false)
            }
        }
    }

    /// A pending hide can exist only in the cache. Trusting the file alone
    /// could discard its undo journal. Never flush pending writes on a read.
    func read() throws -> Data {
        try withAuthorizedDomain { domain in try matchingValue(domain: domain) }
    }

    private func matchingValue(domain: String) throws -> Data {
        let cached = preferences.value(domain: domain, key: Self.trackedApplicationsKey)
        let current = try Self.diskValue(at: expected)
        guard let cached else { throw AccessError.readFailed }
        guard cached == current else { throw AccessError.conflict }
        return current
    }

    func replace(_ old: Data, with new: Data) throws {
        try withAuthorizedDomain { domain in
            // Synchronization can flush pending edits as well as read them.
            // Reject a stale cache before syncing, then check for changes
            // that arrived during the sync before setting the key.
            guard try matchingValue(domain: domain) == old else { throw AccessError.conflict }
            guard old != new else { return }
            guard preferences.synchronize(domain: domain) else { throw AccessError.synchronizeFailed }
            guard try matchingValue(domain: domain) == old else { throw AccessError.conflict }

            // From here on the outcome may be uncertain. Do not retry, and
            // never return a preflight error that would drop the undo journal.
            guard preferences.setValue(new, domain: domain, key: Self.trackedApplicationsKey),
                  preferences.synchronize(domain: domain) else { throw AccessError.writeFailed }
            guard (try? matchingValue(domain: domain)) == new else { throw AccessError.verificationFailed }
        }
    }

    private static func diskValue(at url: URL) throws -> Data {
        // Open the whole path without following links, including in a parent.
        // A descriptor pins the file while decoding. Reject an intervening
        // rename, link or in-place update before trusting the decoded bytes.
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw AccessError.wrongFile }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var before = stat()
        guard fstat(fd, &before) == 0, isOwnedFile(before) else { throw AccessError.wrongFile }
        guard let bytes = try? file.readToEnd(), bytes.count == before.st_size,
              let plist = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
              let value = plist[trackedApplicationsKey] as? Data else { throw AccessError.readFailed }
        var after = stat()
        guard isAllowedSelection(url, expected: url), lstat(url.path, &after) == 0,
              isOwnedFile(after) else { throw AccessError.wrongFile }
        guard before.st_dev == after.st_dev, before.st_ino == after.st_ino,
              before.st_size == after.st_size,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw AccessError.conflict }
        return value
    }

    private static func isOwnedFile(_ info: stat) -> Bool {
        (info.st_mode & S_IFMT) == S_IFREG && info.st_nlink == 1 && info.st_uid == geteuid()
    }

    /// Forgetting consent is local to this app. It does not alter the domain.
    func forget() {
        requestID = nil
        store.saved = nil
    }

    private func withAuthorizedDomain<T>(_ operation: (String) throws -> T) throws -> T {
        guard let bookmark = store.saved, !bookmark.isEmpty else {
            throw AccessError.noConsent
        }
        return try bookmarks.withAuthorizedURL(bookmark, expectedURL: expected) { url, stale in
            guard Self.isAllowedSelection(url, expected: expected) else { throw AccessError.wrongFile }
            if stale {
                // CFPreferences saves atomically. Renew only if macOS still
                // opens the selected scope at the exact, safe original path.
                guard let renewed = try? bookmarks.makeBookmark(for: url), !renewed.isEmpty,
                      Self.isAllowedSelection(url, expected: expected) else { throw AccessError.staleBookmark }
                store.saved = renewed
            }
            // CFPreferences uses the absolute path without the .plist suffix.
            return try operation(url.deletingPathExtension().path)
        }
    }

    private static func isAllowedSelection(_ selected: URL, expected: URL) -> Bool {
        guard selected.isFileURL, selected.path == expected.path, selected.host == expected.host,
              selected.query == nil, selected.fragment == nil, !selected.hasDirectoryPath else { return false }
        // Walk from the root so no parent symlink is followed. A fresh lstat
        // also avoids cached URL metadata after an atomic file replacement.
        var path = ""
        for component in expected.pathComponents.dropFirst() {
            path += "/" + component
            var info = stat()
            guard lstat(path, &info) == 0 else { return false }
            if path == expected.path {
                return isOwnedFile(info)
            }
            guard (info.st_mode & S_IFMT) == S_IFDIR else { return false }
        }
        return false
    }

    fileprivate protocol PanelPresenter {
        @MainActor
        func present(expectedURL: URL, completion: @escaping (URL?) -> Void)
    }

    fileprivate protocol BookmarkAccess {
        func makeBookmark(for url: URL) throws -> Data
        func withAuthorizedURL<T>(_ bookmark: Data, expectedURL: URL,
                                  operation: (URL, Bool) throws -> T) throws -> T
    }

    fileprivate protocol PreferenceAccess {
        func synchronize(domain: String) -> Bool
        func value(domain: String, key: String) -> Data?
        func setValue(_ value: Data, domain: String, key: String) -> Bool
    }

    private final class SystemPanelPresenter: NSObject, PanelPresenter, NSOpenSavePanelDelegate {
        private var expected: URL?

        func present(expectedURL: URL, completion: @escaping (URL?) -> Void) {
            let panel = NSOpenPanel()
            self.expected = expectedURL
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.resolvesAliases = false
            panel.showsHiddenFiles = true
            panel.directoryURL = expectedURL.deletingLastPathComponent()
            panel.allowedContentTypes = [UTType.propertyList]
            panel.canCreateDirectories = false
            panel.title = L("Choose Control Center preferences", "选择控制中心偏好设置")
            panel.message = L("Select group.com.apple.controlcenter.plist to let Tuckbar read and update menu bar app visibility.",
                              "请选择 group.com.apple.controlcenter.plist，允许 Tuckbar 读取和更新菜单栏应用的显示状态。")
            panel.prompt = L("Allow Access", "允许访问")
            panel.delegate = self
            panel.begin { [self, panel] response in
                panel.delegate = nil
                self.expected = nil
                completion(response == .OK && panel.urls.count == 1 ? panel.url : nil)
            }
        }

        func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
            guard let expected, url.isFileURL, url.host == expected.host else { return false }
            // Allow navigation to ancestors. No directory can be selected.
            return url.path == expected.path || expected.path.hasPrefix(url.path + "/")
        }

        func panel(_ sender: Any, validate url: URL) throws {
            guard let expected, NativeSwitchAccess.isAllowedSelection(url, expected: expected) else {
                throw NSError(domain: "Tuckbar.NativeSwitchAccess", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: L("Select the original group.com.apple.controlcenter.plist file.",
                                                 "请选择原始的 group.com.apple.controlcenter.plist 文件。")
                ])
            }
        }
    }

    fileprivate final class SystemBookmarkAccess: BookmarkAccess {
        func makeBookmark(for url: URL) throws -> Data {
            try url.bookmarkData(options: [.withSecurityScope],
                                 includingResourceValuesForKeys: nil, relativeTo: nil)
        }

        func withAuthorizedURL<T>(_ bookmark: Data, expectedURL: URL,
                                  operation: (URL, Bool) throws -> T) throws -> T {
            var stale = false
            let url: URL
            do {
                url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            } catch {
                throw AccessError.invalidBookmark
            }
            guard url.isFileURL, url.path == expectedURL.path, url.host == expectedURL.host else {
                throw AccessError.wrongFile
            }
            guard url.startAccessingSecurityScopedResource() else { throw AccessError.unavailable }
            defer { url.stopAccessingSecurityScopedResource() }
            return try operation(url, stale)
        }
    }

    fileprivate final class SystemPreferenceAccess: PreferenceAccess {
        func synchronize(domain: String) -> Bool {
            CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }

        func value(domain: String, key: String) -> Data? {
            let value = CFPreferencesCopyValue(key as CFString, domain as CFString,
                                               kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            return value as? Data
        }

        func setValue(_ value: Data, domain: String, key: String) -> Bool {
            CFPreferencesSetValue(key as CFString, value as CFData, domain as CFString,
                                  kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            return true
        }
    }
}
