
// This test runs synchronously with no application, event loop or live AX
// objects. Only AppController, NativeSelection and Visibility see these
// private substitutes for the workspace and system services.
import AppKit

fileprivate extension BarMode {
    struct ProcessInfo {
        static var processInfo = ProcessInfo()
        var operatingSystemVersion = OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
    }
}

private final class TestApplication {
    var trusted = true
    var modalWindow: AnyObject?
    let currentEvent: NSEvent? = nil
    private var expectingQuit = false
    func expectQuit(_ action: () -> Void) {
        expectingQuit = true
        action()
        precondition(!expectingQuit, "Expected a termination request")
    }
    func terminate(_ sender: Any?) {
        precondition(expectingQuit, "Unexpected termination request")
        expectingQuit = false
    }
}

private let NSApp = TestApplication()
private func AXIsProcessTrusted() -> Bool { NSApp.trusted }
private func AXIsProcessTrustedWithOptions(_ options: CFDictionary) -> Bool { fatalError() }

@MainActor
private final class TBMenuVisibility {
    static var available = true
    static var probes = 0
    static var supported: Bool {
        get { probes += 1; return available }
        set { available = newValue }
    }
    static var requests: [Set<String>]?
    static var beforeCompletion: (() -> Void)?
    func showOnlyBundles(_ ids: [String], completion: @escaping @MainActor (NSError?) -> Void) {
        precondition(Self.requests != nil, "Only hosted mode may install a filter")
        Self.requests?.append(Set(ids))
        let callback = Self.beforeCompletion
        Self.beforeCompletion = nil
        callback?()
        completion(nil)
    }
    func invalidate() { precondition(Self.requests != nil) }
}

// A failed explicit restore reports the error without opening a real window.
private final class NSAlert {
    static var warnings = 0
    init(error: Error? = nil) { precondition(error == nil) }
    var messageText = ""
    var informativeText = ""
    func addButton(withTitle title: String) {}
    func runModal() {
        precondition(messageText == "Couldn’t restore macOS native hiding")
        Self.warnings += 1
    }
}

private final class NativeSwitchAccess {
    struct AccessError: Error { let guaranteesNoWrite: Bool }
    init(defaults: UserDefaults) { fatalError("Expected an injected session") }
    let hasBookmark: Bool
    init(granted: Bool) { hasBookmark = granted }
    func read() throws -> Data { fatalError() }
    func replace(_ old: Data, with new: Data) throws { fatalError() }
    func request(completion: @escaping (Bool) -> Void) { completion(hasBookmark) }
}

private struct NSRunningApplication {
    static var running: [Self] = []
    // A replacement may reuse the PID, bundle ID and URL of an exited app.
    private let launchID: UUID
    private static var terminated: Set<UUID> = []
    let processIdentifier: pid_t
    let bundleIdentifier: String?
    let bundleURL: URL?
    var isTerminated: Bool { Self.terminated.contains(launchID) }
    func markTerminated() { Self.terminated.insert(launchID) }
    var activationPolicy: NSApplication.ActivationPolicy { .accessory }

    init(_ id: String, _ pid: pid_t, _ url: URL? = nil) {
        launchID = UUID()
        bundleIdentifier = id
        processIdentifier = pid
        bundleURL = url
    }

    func isEqual(_ other: NSRunningApplication) -> Bool {
        launchID == other.launchID
    }

    static var unavailablePID: pid_t?
    init?(processIdentifier: pid_t) {
        guard Self.unavailablePID != processIdentifier,
              let owner = Self.running.first(where: { $0.processIdentifier == processIdentifier }) else { return nil }
        self = owner
    }

    static func runningApplications(withBundleIdentifier id: String) -> [Self] {
        running.filter { $0.bundleIdentifier == id }
    }
}

private final class NSWorkspace {
    static let shared = NSWorkspace()
    var omittedPID: pid_t?
    var runningApplications: [NSRunningApplication] {
        NSRunningApplication.running.filter { $0.processIdentifier != omittedPID }
    }
    let notificationCenter = NotificationCenter()
    static let didActivateApplicationNotification = AppKit.NSWorkspace.didActivateApplicationNotification
    static let didWakeNotification = AppKit.NSWorkspace.didWakeNotification
    static let activeSpaceDidChangeNotification = AppKit.NSWorkspace.activeSpaceDidChangeNotification
    static let sessionDidBecomeActiveNotification = AppKit.NSWorkspace.sessionDidBecomeActiveNotification
    func observe(_ key: KeyPath<NSWorkspace, [NSRunningApplication]>,
                 changeHandler: @escaping (NSWorkspace, [NSRunningApplication]) -> Void) -> NSKeyValueObservation {
        fatalError()
    }
    func open(_ url: URL) { fatalError() }
    func urlForApplication(withBundleIdentifier id: String) -> URL? { fatalError() }
}

// Exercise start, pause and termination without creating an AppKit control.
private final class NSStatusItem {
    static let squareLength: CGFloat = 20
    var autosaveName = ""
    var isVisible = false
    var button: Button? = Button()
    final class Button {
        var image: NSImage?
        var isEnabled = true
        var toolTip: String?
        weak var target: AnyObject?
        var action: Selector?
        func setAccessibilityLabel(_ value: String) {}
        func setAccessibilityIdentifier(_ value: String) {}
        func sendAction(on events: NSEvent.EventTypeMask) { precondition(events.contains(.leftMouseUp)) }
        func highlight(_ value: Bool) { fatalError() }
    }
}

private struct NSStatusBar {
    static let system = NSStatusBar()
    func statusItem(withLength length: CGFloat) -> NSStatusItem { NSStatusItem() }
}

private extension BarAnchor {
    static func current(button: NSStatusItem.Button?, hostFrames: [CGRect]) -> BarAnchor? { fatalError() }
}

private final class ClassicBar {
    enum Placement {
        case checking, empty, overflow, incomplete, unavailable, blocked, misplaced, unverified, verified, mirror
    }
    let isAdjusting = false, isDrawerSafe = false, foldedCount = 0, parkedCount = 0
    let diagnostic = "", placement = Placement.empty
    init(mode: BarMode, tray: NSStatusItem, defaults: UserDefaults, canUpdate: @escaping () -> Bool,
         publish: @escaping ([MenuItemRef], [MenuItemRef]) -> Void, lostAccess: @escaping () -> Void) { fatalError() }
    static func monitors(_ app: NSRunningApplication) -> Bool {
        !app.isTerminated && app.bundleIdentifier?.hasPrefix("com.apple.") == false
    }
    private(set) var starts = 0
    func start(pins: MenuBarPins) { starts += 1 }
    func stop(keepDivider: Bool = false) {}
    init() {}
    func refresh(protectNewOwner: Bool = false) { precondition(!protectNewOwner) }
    func adjustDivider() { fatalError() }
    func resetDivider() { fatalError() }
    func drawerClosed() { fatalError() }
}

private final class BarChanges {
    static var starts = 0
    let onPoll: () -> Void
    init(onChange: @escaping () -> Void, onPoll: @escaping () -> Void) { self.onPoll = onPoll }
    private(set) var sampling = false
    func start() { Self.starts += 1; sampling = true }
    func stop() { sampling = false }
}

private final class Drawer {
    var didClose: (() -> Void)?
    var isVisible = false
    var usesInteractiveEvents = false
    func close() { isVisible = false }
    func updateBadges(_ values: [String: String]) { fatalError() }
    func show(_ entries: [ItemPresentation.Row], below anchor: BarAnchor, open: @escaping (MenuItemRef, Bool) -> Void,
              options: @escaping (NSButton) -> Void, reveal: ((MenuItemRef) -> Void)?) { fatalError() }
}

private final class BadgeCenter {
    // A badge owns the tooltip, so we don't need a live status button.
    var values = ["test.synthetic": "1"]
    private(set) var watched = [String]()
    private weak var status: NSStatusItem?
    init(status: NSStatusItem?, drawer: Drawer) { self.status = status }
    func restoreButton() {
        status?.button?.image = NSImage(size: NSSize(width: 18, height: 18))
        status?.button?.toolTip = "Tuckbar · Click for hidden items"
    }
    func watch(_ items: [MenuItemRef]) { watched = items.map(\.bundleID) }
    func stop() { watched.removeAll() }
}

private final class LiveArtworkCenter {
    var enabled = false
    init(drawer: Drawer, defaults: UserDefaults) {}
    func watch(_ items: [MenuItemRef]) {}
    func open(_ items: [MenuItemRef]) { fatalError() }
    func close() {}
    func stop() {}
}

// Only the window is replaced. The test uses the real organizer callbacks
// and checks the entries the controller sends back after each move.
@MainActor
final class IconOrganizer {
    struct Entry {
        let id: String
        let name: String
        let icon: NSImage
        let inDrawer: Bool
        let note: String?
        let movable: Bool
        var appName: String? = nil
    }
    let move: (String, Bool) -> Void
    let refresh: () -> Void
    private(set) var isVisible = false
    private(set) var entries = [Entry]()
    init(move: @escaping (String, Bool) -> Void, refresh: @escaping () -> Void) {
        self.move = move
        self.refresh = refresh
    }
    func present(_ entries: [Entry]) { isVisible = true; update(entries) }
    func update(_ entries: [Entry]) { self.entries = entries }
    func close() { isVisible = false }
}

func L(_ english: String, _ simplified: String) -> String { english }

struct MenuItemRef {
    struct Origin {
        func isCurrent(pid: pid_t, id: String) -> Bool {
            NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == id
        }
    }
    let bundleID: String
    let pid: pid_t
    let identifier: String
    let detail = ""
    var isSupplementary = false
    let isSystem = false
    var classic: Origin? = nil
    fileprivate let originalOwner: NSRunningApplication?
    func sameElement(as other: Self) -> Bool { pid == other.pid && identifier == other.identifier }
    // In this fixture identifiers are handles. There is no distinct
    // replacement with the same identifier.
    func replacement(in candidates: [Self]) -> Self? { nil }
    func matches(_ other: Self) -> Bool { sameElement(as: other) }
}

@MainActor
enum ItemPresentation {
    struct Row {
        let item: MenuItemRef
        let title: String
        let icon = NSImage(size: NSSize(width: 16, height: 16))
    }
    static func prime(_ items: [MenuItemRef]) {}
    static func row(_ items: [MenuItemRef]) -> [Row] { items.map { Row(item: $0, title: $0.bundleID) } }
    static func displayName(for item: MenuItemRef) -> String { item.bundleID }
    static func isCustomGroup(_ item: MenuItemRef) -> Bool {
        item.bundleID == "com.apple.menuextra.controlcenter-BentoBox-1" && item.identifier == item.bundleID
    }
}

private struct BarSnapshot {
    var inventory: BarInventory<MenuItemRef>
    var system: [MenuItemRef] = []
    var clocks: [CGRect] = []
    var buttons: [CGRect] = []
}

private enum DirectPressResult { case handled, stale, refused, unsupported }
private enum OriginalOpenResult { case sent, manual, unavailable, notReady }
private enum OriginalIsolation { case eligible, notReady, unavailable }

private enum MenuAccess {
    static let pressTimeout: TimeInterval = 2
    static var visible = [MenuItemRef]()
    static var scans = 0
    static var slotOverride: [pid_t: Int]?
    static var live = true
    @MainActor static var beforeReply: (() -> Void)?
    @MainActor static func read<T>(_ operation: @escaping () -> T, then completion: @escaping @MainActor (T) -> Void) {
        let result = operation()
        let pending = beforeReply
        beforeReply = nil
        pending?()
        completion(result)
    }
    static func attemptDirectPress(_ item: MenuItemRef, secondary: Bool, ticket: Progress, uniqueID: Bool,
                                   completion: @escaping @MainActor (DirectPressResult) -> Void) {
        fatalError("Native activation must reveal a single verified original first")
    }
    static func inventory() -> BarInventory<MenuItemRef> {
        scans += 1
        let slots = slotOverride ?? Dictionary(grouping: visible, by: \.pid).mapValues(\.count)
        return BarInventory(items: visible, slots: slots, live: live)
    }
    static func snapshot() -> BarSnapshot { BarSnapshot(inventory: inventory()) }
}

private enum MenuItems {
    struct PassiveScan {
        let items: [MenuItemRef]
        var interrupted = false
        var unanswered = Set<pid_t>()
        var unresolved = Set<pid_t>()
    }
    static var incomplete = Set<pid_t>()
    static var sampleLimit: Int?
    static var passes = 0
    static func classicSnapshot(applications: [NSRunningApplication]) -> PassiveScan {
        passes += 1
        let scanned = Set(applications.prefix(sampleLimit ?? applications.count).map(\.processIdentifier))
        return PassiveScan(items: MenuAccess.visible.filter { scanned.contains($0.pid) && $0.classic != nil },
                           interrupted: scanned.count < applications.count,
                           unanswered: incomplete)
    }
    static var meterReads = 0
    static var meters = [MenuItemRef]()
    static var missingMeter: MeterReading<MenuItemRef> = .absent
    static func organizerMeters(for owners: [pid_t: String]) -> [pid_t: MeterReading<MenuItemRef>] {
        meterReads += 1
        var readings = owners.mapValues { _ in missingMeter }
        for item in meters where owners[item.pid] == item.bundleID { readings[item.pid] = .found(item) }
        return readings
    }
    static func withSnapshot<T>(_ body: () -> T) -> T { body() }
    static func placeholderOnlyOwners() -> [pid_t: String] { [:] }
    static var extrasReply: [MenuItemRef]? = []
    static var lastExtraBudget: TimeInterval?
    static var noExtrasBar = false
    static func supplementaryReading(for owners: [pid_t: String], skipping known: Set<pid_t>,
                                     budget: TimeInterval, requireComplete: Bool = false,
                                     hostOnly: Bool = false) -> [MenuItemRef]? {
        lastExtraBudget = budget
        if noExtrasBar { return hostOnly ? [] : nil }
        return extrasReply
    }
    static func supplementaryItems(for owners: [pid_t: String], skipping known: Set<pid_t>,
                                   budget: TimeInterval, requireComplete: Bool = false) -> [MenuItemRef] {
        lastExtraBudget = budget
        return extrasReply ?? []
    }
    static func hasLiveBar() -> Bool { fatalError() }
    static func slotCounts() -> [pid_t: Int] { fatalError() }
    static func ownButtonFrames() -> [CGRect] { [] }
    static func clockFrames() -> [CGRect] { [] }
    static var systemVisible = Set<String>()
    static func hitTestableSystemIDs(_ items: [MenuItemRef]) -> Set<String> {
        systemVisible.intersection(items.map(\.bundleID))
    }
    static var clockTarget: CGPoint?
    static func clockHit(at point: CGPoint) -> Bool {
        precondition(clockTarget != nil, "Unexpected clock lookup")
        return clockTarget == point
    }
    static var conflict = false
    static func temporaryConflict(for item: MenuItemRef, keepingHidden hidden: Set<String>) -> Bool { conflict }

    static let frame = CGRect(x: 520, y: 0, width: 22, height: 22)
    static var isolated: MenuItemRef?
    static var actions: [(String, Bool, Set<String>)] = []
    static var replies = [OriginalOpenResult]()
    static var lostFinalSlot = false
    static var resolutions = 0
    static var preflight = [OriginalIsolation]()
    static var inspections = 0
    static func isolation(_ item: MenuItemRef, allowMissingOwner: Bool) -> OriginalIsolation {
        inspections += 1
        guard allowMissingOwner || BarPolicy.needsVisibleAnchor(item.bundleID),
              isolated?.sameElement(as: item) == true else { return .unavailable }
        return preflight.isEmpty ? .eligible : preflight.removeFirst()
    }
    static func temporaryFrames(for item: MenuItemRef, keepingHidden hidden: Set<String>,
                                requireFrontmost: Bool = false) -> [CGRect] {
        precondition(isolated?.sameElement(as: item) == true && !hidden.contains(item.bundleID))
        return lostFinalSlot && requireFrontmost && replies.isEmpty ? [] : [frame]
    }
    static func openOriginal(_ item: MenuItemRef, secondary: Bool, keepingHidden hidden: Set<String>,
                             usableFrames: [CGRect], shouldProceed: () -> Bool) -> OriginalOpenResult {
        precondition(shouldProceed() && usableFrames == [frame])
        resolutions += 1
        let reply = replies.isEmpty ? OriginalOpenResult.sent : replies.removeFirst()
        if reply == .sent { actions.append((item.bundleID, secondary, hidden)) }
        return reply
    }
}

private extension AppController {
    final class SetupWindow {
        let onCancel: () -> Void
        let onQuit: () -> Void
        let onOverview: (OverviewAction) -> Void
        var allowPresentation = false
        private(set) var page: SetupPage?
        var isVisible: Bool { page != nil }
        var isOverview: Bool {
            if case .overview? = page { return true }
            return false
        }
        init(onCancel: @escaping () -> Void, onAuthorize: @escaping () -> Void,
             onRetry: @escaping () -> Void, onQuit: @escaping () -> Void,
             onOverview: @escaping (OverviewAction) -> Void) {
            self.onCancel = onCancel
            self.onQuit = onQuit
            self.onOverview = onOverview
        }
        func present(_ page: SetupPage) {
            precondition(allowPresentation, "Unexpected setup prompt")
            self.page = page
        }
        func updateOverview(_ state: OverviewState) {
            precondition(isOverview)
            page = .overview(state)
        }
        private(set) var broughtForward = 0
        func bringForward() {
            precondition(isVisible, "Cannot bring back a dismissed prompt")
            broughtForward += 1
        }
        func dismiss() { page = nil }
    }

    struct NSScreen {
        static let screens = [NSScreen()]
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let safeAreaInsets = NSEdgeInsets()
    }

    // Run delayed discovery explicitly and perform the controller's stored
    // rescan/return work items by hand. Never sleep or start the main loop.
    @MainActor final class DispatchQueue {
        static let main = DispatchQueue()
        private var reads = [() -> Void]()
        var pending: Int { reads.count }
        func async(_ work: @escaping () -> Void) { fatalError() }
        func asyncAfter(deadline: DispatchTime, execute work: DispatchWorkItem) {}
        func asyncAfter(deadline: DispatchTime, execute work: @escaping () -> Void) { reads.append(work) }
        func nextRead() {
            precondition(reads.count == 1)
            reads.removeFirst()()
        }
        func clockRead(confirming: Bool) {
            // Skip the independent cursor timer between the two reads.
            precondition(reads.count == 2)
            reads.remove(at: confirming ? 1 : 0)()
        }
        func runPendingReads() {
            let batch = reads
            reads.removeAll()
            for read in batch { read() }
        }
    }
}

// Model the same binary key/value pairs as the native switch store, with
// one unrelated switch the user disabled before Tuckbar was launched.
private final class SwitchStore {
    private let ids: [String]
    private(set) var data: Data
    private(set) var writes = 0

    init(_ owners: [String]) {
        ids = owners + ["test.untouched"]
        data = Self.encode(ids, hidden: [])
    }

    private static func encode(_ ids: [String], hidden: Set<String>) -> Data {
        var rows = [[String: Any]]()
        for id in ids {
            let location = ["bundle": ["_0": id]]
            rows.append(location)
            rows.append(["location": location, "menuItemLocations": [location],
                         "isAllowed": id != "test.untouched" && !hidden.contains(id)])
        }
        return try! PropertyListSerialization.data(fromPropertyList: rows, format: .binary, options: 0)
    }

    func replace(_ expected: Data, _ next: Data) {
        precondition(expected == data && next != data)
        data = next
        writes += 1
    }

    func externalChange(hidden: Set<String>) {
        data = Self.encode(ids, hidden: hidden)
    }

    func verify(hidden: Set<String>, writes count: Int) {
        let actual = try! PropertyListSerialization.propertyList(from: data, format: nil) as! NSArray
        let expected = try! PropertyListSerialization.propertyList(from: Self.encode(ids, hidden: hidden),
                                                                    format: nil) as! NSArray
        precondition(actual == expected, "Unexpected native switch change for \(hidden)")
        precondition(writes == count, "Expected \(count) replacements, saw \(writes)")
    }
}

@main
@MainActor
private enum OrganizerControllerTests {
    static func main() throws {
        let suite = "test.OrganizerController.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // NativeSwitches deliberately rejects symlinks anywhere in an app
        // path. Resolve the test workspace through realpath, since macOS's
        // /var path is itself a symlink on this host.
        let rawRoot = CommandLine.arguments[1]
        guard let physical = realpath(rawRoot, nil) else { throw CocoaError(.fileNoSuchFile) }
        defer { free(physical) }
        let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
        AppController.testOverview(defaults: defaults, root: root)
        AppController.testVoluntaryPause(defaults: defaults, root: root)
        try AppController.testOrganizer(defaults: defaults, root: root)
        try AppController.testSharedSwitch(defaults: defaults, root: root)
        AppController.testHostedAndMirror(defaults: defaults)
        for id in ["com.bjango.istatmenus.status", "com.bjango.istatmenus.helper"] {
            AppController.testMeterRefresh(defaults: defaults, meterID: id)
        }
        AppController.testLateMeterAllowlist(defaults: defaults)
        AppController.testQuietMeterChanges(defaults: defaults)
        AppController.testLiveOrganizer(defaults: defaults)
        AppController.testOwnerChanges(defaults: defaults)
        AppController.testHostedAnchors(defaults: defaults)
        try AppController.testNativeRecovery(defaults: defaults, root: root)
        print("Organizer controller passed with synthetic hosted, mirror and native selections.")
    }
}

private extension AppController {
    static func testOverview(defaults: UserDefaults, root: URL) {
        let quit = Notification(name: NSApplication.willTerminateNotification)
        func makeController() -> AppController {
            let controller = AppController(defaults: defaults)
            controller.nativeSession = NativeSession(journalURL: root.appendingPathComponent("overview/undo.json"),
                                                     read: { fatalError() }, replace: { _, _ in fatalError() })
            controller.installButton()
            controller.setup.allowPresentation = true
            return controller
        }
        func clickStatus(_ controller: AppController) {
            guard controller.status.isVisible, let button = controller.status.button,
                  button.target === controller, let action = button.action else {
                fatalError("Missing menu bar entry or action")
            }
            controller.drawer.usesInteractiveEvents = true
            defer { controller.drawer.usesInteractiveEvents = false }
            controller.perform(action)
        }
        func closePrompt(_ controller: AppController, _ phase: Phase) {
            precondition(controller.phase == phase && controller.setup.isVisible && !controller.setup.isOverview)
            controller.setup.onCancel()
            precondition(!controller.setup.isVisible && controller.phase == phase && controller.status.isVisible)
        }
        func cancelScan(_ controller: AppController) {
            precondition((controller.phase == .starting || controller.phase == .filtering) &&
                         DispatchQueue.main.pending == 1)
            controller.applicationWillTerminate(quit)
            DispatchQueue.main.nextRead()
            precondition(DispatchQueue.main.pending == 0)
        }

        let app = makeController()
        let entry = app.status!
        let alternate = makeController()
        alternate.invokeTray(options: false)
        precondition(!alternate.openAfterDiscovery, "A passive row must ignore the tray action")
        alternate.drawer.usesInteractiveEvents = true
        alternate.showingOptions = true
        alternate.invokeTray(options: false)
        precondition(!alternate.openAfterDiscovery, "An active menu must keep keyboard focus")
        alternate.showingOptions = false
        alternate.requestingNativeAccess = true
        alternate.invokeTray(options: false)
        precondition(!alternate.openAfterDiscovery, "A file chooser must keep keyboard focus")
        alternate.requestingNativeAccess = false
        NSApp.modalWindow = NSObject()
        alternate.invokeTray(options: false)
        precondition(!alternate.openAfterDiscovery, "A modal window must keep keyboard focus")
        NSApp.modalWindow = nil
        for choosingFile in [true, false] {
            alternate.requestingNativeAccess = choosingFile
            NSApp.modalWindow = choosingFile ? nil : NSObject()
            alternate.openAfterDiscovery = true
            alternate.showOverview()
            if alternate.setup.isVisible || !alternate.openAfterDiscovery {
                print("FAIL: reopening Tuckbar interrupted a file picker or modal alert", choosingFile)
                alternate.setup.dismiss()
                exit(1)
            }
            alternate.openAfterDiscovery = false
        }
        alternate.requestingNativeAccess = false
        NSApp.modalWindow = nil
        precondition(!alternate.openAfterDiscovery && !alternate.rowShortcut.requested)
        alternate.invokeTray(options: false)
        precondition(alternate.openAfterDiscovery)
        alternate.invokeTray(options: false)
        precondition(!alternate.openAfterDiscovery && !alternate.setup.isVisible)
        // Drive the shared row request directly without showing a hint.
        // A second toggle cancels while returning a temporary original.
        alternate.drawer.usesInteractiveEvents = false
        alternate.phase = .returning
        alternate.requestRow(toggle: true)
        precondition(alternate.openAfterDiscovery)
        alternate.requestRow(toggle: true)
        guard !alternate.openAfterDiscovery else {
            print("FAIL: cancelling a pending row while an original icon returns had no effect")
            exit(1)
        }
        for _ in 0..<2 { alternate.requestRow(toggle: false) }
        precondition(alternate.openAfterDiscovery && alternate.phase == .returning)
        alternate.requestRow(toggle: true)
        alternate.drawer.usesInteractiveEvents = true
        alternate.applicationWillTerminate(quit)
        alternate.invokeTray(options: false)
        precondition(alternate.phase == .exiting && !alternate.openAfterDiscovery)
        func done(_ phase: Phase) {
            precondition(app.phase == phase && app.setup.isVisible && app.setup.isOverview)
            let revision = app.revision
            // Deliver the callback while visible to verify the controller's
            // dismissal independently of any window-level close.
            app.setup.onCancel()
            precondition(!app.setup.isVisible && !app.setup.isOverview, "Done left the overview open")
            precondition(app.phase == phase && app.revision == revision)
            precondition(app.status === entry && entry.isVisible && entry.button?.target === app)
        }
        entry.isVisible = false
        app.showOverview()
        precondition(entry.isVisible, "Opening the overview must restore the menu bar entry")
        done(.starting)
        // A stale view callback after Done must be inert.
        app.setup.onOverview(.openRow)
        precondition(app.phase == .starting && !app.openAfterDiscovery && !app.setup.isVisible)
        app.showOverview()
        app.applySelection()
        guard case .overview(let state)? = app.setup.page, state.phase == .ready,
              state.icons.isEmpty, !state.canOpen else {
            print("FAIL: the overview still says Finding menu bar icons after discovery finishes")
            exit(1)
        }
        done(.ready)
        entry.isVisible = false
        app.checkPermission()
        precondition(entry.isVisible && app.phase == .ready && !app.setup.isVisible)
        // A status item can remain installed while the underlying AppKit
        // button is recreated or loses its action. Reuse the existing item.
        let replacement = NSStatusItem.Button()
        entry.button = replacement
        app.checkPermission()
        guard replacement.target === app, replacement.action != nil, replacement.image != nil else {
            print("FAIL: visible status item has a blank or disconnected button")
            exit(1)
        }
        let stableImage = replacement.image
        app.checkPermission()
        precondition(replacement.image === stableImage && app.status === entry)
        replacement.target = nil
        replacement.action = nil
        replacement.isEnabled = false
        app.checkPermission()
        precondition(replacement.isEnabled && replacement.target === app && replacement.action != nil)
        replacement.image = nil
        app.checkPermission()
        precondition(replacement.image != nil)
        // With an empty row the installed status action reopens the overview.
        for _ in 0..<2 {
            clickStatus(app)
            done(.ready)
        }
        app.pause()
        app.badges.values = [:]
        entry.button = NSStatusItem.Button()
        app.checkPermission()
        precondition(entry.button?.toolTip == "Tuckbar · All items visible")
        app.showOverview()
        app.setup.onOverview(.openRow)
        precondition(app.setup.isOverview && app.phase == .paused)
        done(.paused)
        app.enterRecovery()
        entry.button?.image = nil
        app.checkPermission()
        precondition(entry.button?.toolTip == app.nativeHintText && app.nativeRecoveryBlocked)

        let empty = makeController()
        empty.applySelection()
        empty.showOverview()
        empty.setup.onOverview(.openRow)
        precondition(empty.setup.isOverview && !empty.openAfterDiscovery)
        empty.setup.onOverview(.resume)
        precondition(empty.setup.isOverview && empty.phase == .ready, "A stale resume must not pause hiding")
        empty.setup.onOverview(.organize)
        precondition(empty.organizer?.isVisible == true && !empty.setup.isVisible && empty.phase == .ready)
        empty.organizer?.close()
        empty.pause()
        empty.showOverview()
        empty.setup.onOverview(.resume)
        precondition(empty.phase == .starting && !empty.setup.isVisible && empty.openAfterDiscovery)
        cancelScan(empty)

        NSApp.trusted = false
        app.start()
        precondition(app.phase == .permission && app.setup.isVisible && !app.setup.isOverview)
        NSApp.trusted = true
        app.setup.onCancel()
        precondition(app.phase == .paused && !app.setup.isVisible && !app.nativeRecoveryBlocked)
        app.togglePause()
        precondition(app.phase == .starting && !app.setup.isVisible)
        app.showOverview()
        cancelScan(app)
        let wasVisible = app.setup.isVisible
        app.setup.onCancel()
        precondition(app.phase == .exiting && app.setup.isVisible == wasVisible)

        // Requesting the row during discovery must preserve the in-flight scan.
        for filtering in [false, true] {
            let scanning = makeController()
            scanning.start()
            scanning.showOverview()
            if filtering { scanning.phase = .filtering }
            guard case .overview(let state)? = scanning.setup.page, state.phase == .discovering, state.canOpen else {
                fatalError("The overview must offer access while discovering icons")
            }
            precondition(!scanning.openAfterDiscovery)
            let revision = scanning.revision
            scanning.setup.onOverview(.organize)
            precondition(scanning.setup.isOverview && scanning.organizer == nil)
            scanning.setup.onOverview(.openRow)
            precondition(!scanning.setup.isVisible && scanning.status.isVisible && scanning.openAfterDiscovery)
            precondition(scanning.revision == revision && !scanning.drawer.isVisible)
            cancelScan(scanning)
        }

        let denied = makeController()
        NSApp.trusted = false
        denied.start()
        closePrompt(denied, .permission)
        denied.checkPermission()
        precondition(!denied.setup.isVisible, "Polling must not reopen a dismissed permission prompt")
        clickStatus(denied)
        guard case .permission? = denied.setup.page else { fatalError("Missing permission page") }
        // The window delegate can close the panel before forwarding cancel.
        denied.setup.dismiss()
        denied.status.isVisible = false
        denied.setup.onCancel()
        precondition(denied.phase == .permission && denied.status.isVisible && !denied.setup.isVisible)
        NSApp.trusted = true
        denied.checkPermission()
        precondition(!denied.setup.isVisible && denied.status.isVisible)
        cancelScan(denied)

        let failed = makeController()
        failed.showFailure()
        closePrompt(failed, .failed)
        clickStatus(failed)
        let retainedFailureClick = failed.openAfterDiscovery
        cancelScan(failed)

        // A tray button may recover before the next 1.5 s permission
        // check. The first click should open the row after discovery.
        let reattached = makeController()
        reattached.status.button = nil
        reattached.start()
        reattached.status.button = NSStatusItem.Button()
        reattached.ensureButtonVisible()
        clickStatus(reattached)
        let retainedTrayClick = reattached.openAfterDiscovery
        cancelScan(reattached)

        // Reopening Applications is an independent recovery route. It
        // should show the overview even if the button has just returned.
        let reopened = makeController()
        reopened.status.button = nil
        reopened.start()
        reopened.status.button = NSStatusItem.Button()
        reopened.showOverview()
        let presented = reopened.setup.isVisible && reopened.setup.isOverview && !reopened.openAfterDiscovery
        cancelScan(reopened)
        guard retainedFailureClick && retainedTrayClick && presented else {
            print("FAIL: lost retry click, restored tray click or explicit reopen",
                  retainedFailureClick, retainedTrayClick, presented)
            exit(1)
        }
        let authorized = makeController()
        NSApp.trusted = false
        authorized.start()
        clickStatus(authorized)
        precondition(authorized.phase == .permission && !authorized.openAfterDiscovery &&
                     authorized.setup.broughtForward == 1)
        NSApp.trusted = true
        clickStatus(authorized)
        precondition(authorized.openAfterDiscovery && !authorized.setup.isVisible &&
                     authorized.setup.broughtForward == 1)
        clickStatus(authorized)
        precondition(!authorized.openAfterDiscovery, "A second click should still cancel the queued open")
        cancelScan(authorized)
        let prompt = makeController()
        prompt.status.button = nil
        prompt.start()
        prompt.openAfterDiscovery = true
        prompt.showOverview()
        precondition(prompt.setup.isVisible && !prompt.setup.isOverview && !prompt.openAfterDiscovery)
        prompt.status.button = NSStatusItem.Button()
        prompt.showOverview()
        precondition(prompt.setup.isOverview && prompt.setup.isVisible)
        cancelScan(prompt)
        let cancelled = makeController()
        cancelled.status.button = nil
        cancelled.start()
        cancelled.openAfterDiscovery = true
        cancelled.status.button = NSStatusItem.Button()
        cancelled.ensureButtonVisible()
        clickStatus(cancelled)
        precondition(!cancelled.openAfterDiscovery, "A restored tray must not replay a cancelled request")
        cancelScan(cancelled)

        // A global shortcut is available even when AppKit has no button.
        // Preserve the parity of toggles throughout the gap, including
        // a request already queued before the button disappeared.
        for presses in 1...3 {
            let gap = makeController()
            let owner = NSRunningApplication("test.tray.gap", 716002)
            let priorOwners = NSRunningApplication.running, priorItems = MenuAccess.visible
            NSRunningApplication.running = [owner]
            MenuAccess.visible = [MenuItemRef(bundleID: owner.bundleIdentifier!, pid: owner.processIdentifier,
                                              identifier: "test", originalOwner: owner)]
            defer {
                NSRunningApplication.running = priorOwners
                MenuAccess.visible = priorItems
            }
            gap.start()
            clickStatus(gap)
            gap.status.button = nil
            DispatchQueue.main.nextRead()
            precondition(gap.phase == .waitingForTray && gap.openAfterDiscovery)
            gap.drawer.usesInteractiveEvents = true
            gap.checkPermission()
            for _ in 1..<presses { gap.invokeTray(options: false) }
            precondition(gap.trayChecksRemaining == 1, "Shortcuts must not reset the recovery countdown")
            gap.drawer.usesInteractiveEvents = false
            gap.status.button = NSStatusItem.Button()
            gap.checkPermission()
            guard gap.openAfterDiscovery == (presses % 2 != 0) else {
                print("FAIL: shortcut parity lost during tray recovery after", presses, "presses")
                exit(1)
            }
            cancelScan(gap)
        }

        // AppKit may allocate a status item before there is a real button.
        // No app may be hidden until there is a way back to the row.
        let delayed = makeController()
        delayed.status.button = nil
        delayed.start()
        guard delayed.phase != .unsupported && !delayed.setup.isVisible else {
            print("FAIL: a missing tray button was mistaken for an unsupported macOS")
            exit(1)
        }
        delayed.drawer.usesInteractiveEvents = true
        delayed.invokeTray(options: false)
        precondition(delayed.openAfterDiscovery && delayed.phase == .waitingForTray)
        delayed.checkPermission()
        precondition(DispatchQueue.main.pending == 0 && !delayed.setup.isVisible)
        delayed.checkPermission()
        guard case .failure? = delayed.setup.page else { fatalError("No fallback after delayed tray installation") }
        delayed.invokeTray(options: false)
        precondition(!delayed.openAfterDiscovery && delayed.setup.isVisible)
        delayed.invokeTray(options: false)
        delayed.drawer.usesInteractiveEvents = false
        precondition(delayed.openAfterDiscovery)
        delayed.setup.onCancel()
        precondition(!delayed.openAfterDiscovery, "A dismissed retry must not open a row much later")
        delayed.checkPermission()
        precondition(!delayed.setup.isVisible && !delayed.visibility.isFiltering)
        delayed.status.button = NSStatusItem.Button()
        delayed.checkPermission()
        precondition(delayed.status.button?.target === delayed && delayed.status.button?.image != nil)
        cancelScan(delayed)

        let lost = makeController()
        TBMenuVisibility.requests = []
        let owner = NSRunningApplication("test.tray.owner", 716001)
        NSRunningApplication.running = [owner]
        let item = MenuItemRef(bundleID: owner.bundleIdentifier!, pid: owner.processIdentifier,
                               identifier: "tray", originalOwner: owner)
        lost.catalog = [item]
        lost.applySelection()
        DispatchQueue.main.nextRead()
        precondition(lost.visibility.isFiltering)
        lost.status.button = nil
        lost.checkPermission()
        precondition(lost.visibility.isFiltering, "A transient gap should be tolerated")
        lost.status.button = NSStatusItem.Button()
        lost.checkPermission()
        precondition(lost.visibility.isFiltering && lost.status.button?.action != nil)
        lost.status.button = nil
        lost.checkPermission()
        precondition(lost.visibility.isFiltering)
        lost.checkPermission()
        guard !lost.visibility.isFiltering && lost.phase != .ready else {
            print("FAIL: hiding continues when the tray button doesn't return")
            exit(1)
        }
        lost.status.button = NSStatusItem.Button()
        lost.checkPermission()
        cancelScan(lost)
        // The host can report a missing tray for one poll while a
        // selection commits, or replace a display during an action.
        let host = NSRunningApplication("com.apple.MenuBarAgent", 716002)
        NSRunningApplication.running = [owner, host]
        for incremental in [false, true] {
            let revoked = makeController()
            revoked.lastHost = host.processIdentifier
            revoked.catalog = [item]
            if incremental {
                revoked.applySelection()
                DispatchQueue.main.nextRead()
                revoked.refreshNeeded = true
                NSRunningApplication.running.append(NSRunningApplication("test.late", 716003))
            }
            revoked.openAfterDiscovery = true
            TBMenuVisibility.beforeCompletion = { NSApp.trusted = false }
            if incremental { revoked.rescanRunningApps() } else { revoked.applySelection() }
            guard revoked.phase == .permission, !revoked.visibility.isFiltering,
                  !revoked.openAfterDiscovery, !revoked.drawer.isVisible, revoked.badges.watched.isEmpty,
                  TBMenuVisibility.beforeCompletion == nil else {
                print("FAIL: losing permission during a hosted update did not return to setup", incremental)
                exit(1)
            }
            revoked.applicationWillTerminate(quit)
            NSApp.trusted = true
            NSRunningApplication.running = [owner, host]
        }
        func filtered() -> AppController {
            let controller = makeController()
            controller.lastHost = host.processIdentifier
            controller.catalog = [item]
            controller.applySelection()
            DispatchQueue.main.nextRead()
            precondition(controller.visibility.isFiltering && controller.phase == .ready)
            return controller
        }
        var failures = 0
        // An unrelated workspace event can overlap a missing PID lookup.
        // The untouched host still hides this exact launch and cannot
        // rediscover it by scanning visible slots.
        let transient = filtered()
        transient.recentOwners = transient.currentOwners()
        transient.drawer.isVisible = true
        NSRunningApplication.unavailablePID = item.pid
        transient.appsChanged()
        precondition(transient.chosenItems.isEmpty && !transient.drawer.isVisible,
                     "Never offer an actionable row without a fresh process lookup")
        NSRunningApplication.unavailablePID = nil
        if transient.chosenItems.map(\.bundleID) != [item.bundleID] {
            print("FAIL: a transient PID lookup discarded a still-hidden, independently verified launch")
            failures += 1
        }
        let writes = TBMenuVisibility.requests!.count
        transient.rescan?.perform()
        DispatchQueue.main.nextRead()
        DispatchQueue.main.runPendingReads()
        precondition(transient.managedHidden == [item.bundleID] && transient.badges.watched == [item.bundleID])
        precondition(TBMenuVisibility.requests!.count == writes, "A brief gap must not toggle the filter")
        NSRunningApplication.unavailablePID = item.pid
        NSRunningApplication.running = [NSRunningApplication(item.bundleID, item.pid), host]
        transient.appsChanged()
        precondition(transient.catalog.isEmpty && transient.badges.watched.isEmpty)
        NSRunningApplication.unavailablePID = nil
        NSRunningApplication.running = [owner, host]
        transient.applicationWillTerminate(quit)

        // A slow unrelated owner holds the batch open. An already readable
        // newcomer stays in the top bar until a filter actually hides it.
        let staged = filtered()
        let newcomer = NSRunningApplication("test.readable", 716004)
        let pending = NSRunningApplication("test.pending", 716005)
        NSRunningApplication.running += [newcomer, pending]
        let fresh = MenuItemRef(bundleID: newcomer.bundleIdentifier!, pid: newcomer.processIdentifier,
                                identifier: "fresh", originalOwner: newcomer)
        MenuAccess.visible = [fresh]
        MenuAccess.slotOverride = [fresh.pid: 1, pending.processIdentifier: 1]
        staged.refreshNeeded = true
        staged.rescanRunningApps()
        DispatchQueue.main.nextRead()
        precondition(staged.phase == .ready && staged.rescan != nil && staged.managedHidden == [item.bundleID])
        if staged.chosenItems.map(\.bundleID) != [item.bundleID] || staged.overviewState().icons.count != 1 {
            print("FAIL: a visible app appeared in the second row before the pending scan committed")
            failures += 1
        }
        MenuAccess.slotOverride = nil
        staged.rescan?.perform()
        DispatchQueue.main.nextRead()
        precondition(staged.managedHidden == [item.bundleID, fresh.bundleID])
        precondition(staged.chosenItems.map(\.bundleID) == staged.badges.watched && staged.badges.watched.count == 2)
        staged.applicationWillTerminate(quit)
        DispatchQueue.main.runPendingReads()
        NSRunningApplication.running = [owner, host]
        MenuAccess.visible = []

        // Access can be revoked during the settling delay or after AX
        // snapshots a previously hidden group, with no change to its filter.
        for duringRead in [false, true] {
            let scanning = filtered()
            scanning.refreshNeeded = true
            scanning.rescanRunningApps()
            let before = MenuAccess.scans
            if duringRead { MenuAccess.beforeReply = { NSApp.trusted = false } }
            else { NSApp.trusted = false }
            DispatchQueue.main.nextRead()
            if scanning.phase != .permission || scanning.visibility.isFiltering || scanning.refreshInFlight ||
                !scanning.badges.watched.isEmpty || (!duringRead && MenuAccess.scans != before) {
                print("FAIL: access loss during a rescan left old targets active", duringRead)
                failures += 1
            }
            scanning.applicationWillTerminate(quit)
            NSApp.trusted = true
            DispatchQueue.main.runPendingReads()
        }
        let duringAction = filtered()
        duringAction.transition(to: .opening)
        duringAction.layoutChanged()
        duringAction.finishDirectPress()
        if !duringAction.refreshNeeded || duringAction.rescan == nil {
            print("FAIL: a display change during a direct press was forgotten")
            failures += 1
        }
        duringAction.applicationWillTerminate(quit)

        let reload = filtered()
        reload.status.button = nil
        reload.checkPermission()
        reload.applySelection()
        if !reload.visibility.isFiltering || reload.phase != .ready {
            print("FAIL: an in-flight refresh exposed the bar after one missed tray poll")
            failures += 1
        } else {
            reload.status.button = NSStatusItem.Button()
            reload.checkPermission()
            precondition(reload.status.button?.target === reload && reload.visibility.isFiltering)
            precondition(reload.rescan != nil, "A recovered tray must finish the deferred refresh")
        }
        reload.applicationWillTerminate(quit)

        let clock = filtered()
        let clockPoint = CGPoint(x: 985, y: 12)
        clock.clocks = [CGRect(x: 950, y: 0, width: 70, height: 24)]
        MenuItems.clockTarget = clockPoint
        MenuAccess.beforeReply = {
            clock.showOverview()
            clock.setup.onCancel()
        }
        clock.handleClockClick(at: clockPoint, time: ProcessInfo.processInfo.systemUptime)
        precondition(clock.visibility.isFiltering && clock.phase == .ready, "Overview supersedes an earlier clock click")
        MenuAccess.beforeReply = {
            clock.drawer.isVisible = true
            clickStatus(clock)
        }
        clock.handleClockClick(at: clockPoint, time: ProcessInfo.processInfo.systemUptime)
        precondition(clock.visibility.isFiltering && !clock.drawer.isVisible && clock.phase == .ready,
                     "A local tray toggle must cancel an in-flight global clock hit")
        MenuAccess.beforeReply = { clock.queueRefresh() }
        clock.handleClockClick(at: clockPoint, time: ProcessInfo.processInfo.systemUptime)
        if !clock.visibility.isFiltering || clock.phase != .ready {
            print("FAIL: a delayed clock reply released the filter after a layout invalidation")
            failures += 1
        }
        if failures != 0 { exit(1) }
        // Both an abandoned click and a later unrelated click can leave
        // the first AX hit valid but obsolete. A fresh clock hit must work.
        MenuAccess.beforeReply = {
            clock.handleClockClick(at: .zero, time: ProcessInfo.processInfo.systemUptime)
        }
        clock.handleClockClick(at: clockPoint, time: ProcessInfo.processInfo.systemUptime)
        precondition(clock.visibility.isFiltering && clock.phase == .ready)
        clock.handleClockClick(at: clockPoint, time: ProcessInfo.processInfo.systemUptime)
        precondition(!clock.visibility.isFiltering && clock.phase == .clock)
        precondition(DispatchQueue.main.pending == 2)
        clock.applicationWillTerminate(quit)
        DispatchQueue.main.runPendingReads()
        precondition(clock.phase == .exiting && DispatchQueue.main.pending == 0)
        // Tuckbar can be the sole remaining live button. Only two complete
        // host and owner reads may retire the last item of a running app.
        enum ClockResult: CaseIterable {
            case removed, firstUnanswered, unanswered, stillPresent, placeholder, replacedHost, returned, wake
            case interrupted, inactive, secondSlot, relaunch, peer
        }
        for result in ClockResult.allCases {
            let probe = filtered()
            probe.clocks = clock.clocks
            probe.handleClockClick(at: clockPoint, time: ProcessInfo.processInfo.systemUptime)
            precondition(probe.phase == .clock)
            MenuAccess.visible = []
            MenuItems.extrasReply = result == .firstUnanswered ? nil : []
            DispatchQueue.main.clockRead(confirming: false)
            precondition(probe.catalog.count == 1)
            switch result {
            case .removed, .interrupted: break
            case .inactive: MenuAccess.live = false
            case .secondSlot:
                MenuAccess.visible = [item]
                MenuAccess.slotOverride = [item.pid: 2]
            case .relaunch:
                NSRunningApplication.running = [host, NSRunningApplication(item.bundleID, item.pid)]
                MenuAccess.slotOverride = [item.pid: 1]
            case .peer:
                let peer = NSRunningApplication(item.bundleID, 716003)
                NSRunningApplication.running.append(peer)
                MenuAccess.visible = [item]
                MenuAccess.slotOverride = [item.pid: 1, peer.processIdentifier: 1]
            case .firstUnanswered: precondition(DispatchQueue.main.pending == 1)
            case .unanswered: MenuItems.extrasReply = nil
            case .stillPresent: MenuItems.extrasReply = [item]
            case .placeholder: MenuAccess.slotOverride = [item.pid: 1]
            case .replacedHost: NSRunningApplication.running = [owner]
            case .returned: MenuAccess.visible = [item]
            case .wake: MenuAccess.beforeReply = { probe.layoutChanged() }
            }
            if result != .firstUnanswered && result != .interrupted {
                DispatchQueue.main.clockRead(confirming: true)
            }
            probe.handleClockClick(at: .zero, time: ProcessInfo.processInfo.systemUptime)
            let incomplete = [.secondSlot, .relaunch, .peer].contains(result)
            let visible = result == .removed || incomplete
            precondition(probe.awaitingButtons.contains(item.bundleID) == incomplete)
            precondition(probe.catalog.isEmpty == (result == .removed || result == .relaunch))
            precondition(probe.visibility.isFiltering != visible && probe.badges.watched.isEmpty == visible)
            precondition(probe.visibility.hidden.isEmpty == visible)
            probe.applicationWillTerminate(quit)
            DispatchQueue.main.runPendingReads()
            NSRunningApplication.running = [owner, host]
            MenuAccess.slotOverride = nil
            MenuAccess.live = true
            MenuAccess.visible = []
            MenuItems.extrasReply = []
        }
        MenuItems.clockTarget = nil
        NSRunningApplication.running = [owner]
        let paused = makeController()
        paused.pause()
        let unpinned = "test.tray.unpinned"
        paused.pins.toggle(unpinned)
        paused.savePins()
        paused.pins.toggle(unpinned)
        paused.savePins()
        precondition(paused.probes.pendingPins.contains(unpinned) && paused.pins.identifiers.isEmpty)
        paused.status.button = nil
        for _ in 0..<3 { paused.checkPermission() }
        precondition(paused.phase == .paused && !paused.setup.isVisible && DispatchQueue.main.pending == 0)
        paused.togglePause()
        precondition(paused.phase != .paused && DispatchQueue.main.pending == 0)
        paused.status.button = NSStatusItem.Button()
        paused.checkPermission()
        guard paused.probes.pendingPins.contains(unpinned) else {
            print("FAIL: resuming after a delayed tray lost the app moved back into the row")
            exit(1)
        }
        cancelScan(paused)
        let duringScan = makeController()
        MenuAccess.visible = [item]
        duringScan.start()
        duringScan.status.button = nil
        let before = TBMenuVisibility.requests?.count
        DispatchQueue.main.nextRead()
        precondition(!duringScan.visibility.isFiltering && TBMenuVisibility.requests?.count == before)
        precondition(DispatchQueue.main.pending == 0)
        duringScan.applicationWillTerminate(quit)
        NSRunningApplication.running = []
        TBMenuVisibility.requests = nil
        MenuAccess.visible = []

        // An unavailable OS still has an installed button for reopening setup.
        BarMode.ProcessInfo.processInfo.operatingSystemVersion.majorVersion = 11
        let unsupported = makeController()
        unsupported.start()
        closePrompt(unsupported, .unsupported)
        clickStatus(unsupported)
        guard case .unsupported? = unsupported.setup.page else { fatalError("Missing unsupported page") }
        BarMode.ProcessInfo.processInfo.operatingSystemVersion.majorVersion = 27

        let quitting = makeController()
        quitting.showOverview()
        NSApp.expectQuit(quitting.setup.onQuit)
        print("Overview, pending row, menu bar recovery, setup dismissal and explicit quit passed offscreen.")
    }

    static func testIncompleteGroups(defaults: UserDefaults, root: URL,
                                     owner: (String, pid_t) throws -> MenuItemRef) throws {
        defer {
            defaults.removeObject(forKey: nativeModeKey)
            NSRunningApplication.running = []
            MenuAccess.slotOverride = nil
            MenuAccess.visible = []
            MenuAccess.live = true
            TBMenuVisibility.requests = nil
        }
        // A pre-existing app has no launch probe. Its second button
        // can become usable without changing the outer host group.
        for resolves in [true, false] {
            defaults.set(false, forKey: nativeModeKey)
            TBMenuVisibility.requests = []
            NSRunningApplication.running = [NSRunningApplication("com.apple.MenuBarAgent", 705000)]
            let a = try owner("test.staged", 705001)
            MenuAccess.visible = [a]
            MenuAccess.slotOverride = [a.pid: 2]
            let app = AppController(defaults: defaults)
            app.status = NSStatusItem()
            app.nativeSession = NativeSession(journalURL: root.appendingPathComponent("staged/undo.json"),
                                              read: { fatalError() }, replace: { _, _ in fatalError() })
            app.start()
            for _ in 0..<3 { DispatchQueue.main.nextRead() }
            func runFollowUp() {
                app.followUp!.perform()
                for _ in 0..<3 {
                    guard let work = app.rescan else { break }
                    work.perform()
                    DispatchQueue.main.nextRead()
                }
                DispatchQueue.main.runPendingReads()
            }
            let firstDeadline = app.followUpDeadline
            runFollowUp()
            guard app.managedHidden.isEmpty, app.followUp != nil, app.followUpDeadline > firstDeadline + 4 else {
                print("FAIL: no later check for a partially readable app already running at startup")
                exit(1)
            }
            if resolves {
                MenuAccess.visible.append(MenuItemRef(bundleID: a.bundleID, pid: a.pid, identifier: "late",
                                                      originalOwner: a.originalOwner))
            }
            runFollowUp()
            precondition(app.managedHidden == (resolves ? [a.bundleID] : []))
            precondition(app.followUp == nil && app.rescan == nil && !app.refreshNeeded, "No endless startup retries")
            app.togglePause()
        }
        for native in [false, true] {
            defaults.set(native, forKey: nativeModeKey)
            TBMenuVisibility.requests = native ? nil : []
            NSRunningApplication.running = [NSRunningApplication("com.apple.MenuBarAgent", 705000)]
            let a = try owner("test.staged", 705001)
            let b = MenuItemRef(bundleID: a.bundleID, pid: a.pid, identifier: "second", originalOwner: a.originalOwner)
            let c = try owner("test.ready", 705002)
            let store = SwitchStore([a.bundleID, c.bundleID])
            let app = AppController(defaults: defaults)
            app.status = NSStatusItem()
            app.nativeSession = NativeSession(journalURL: root.appendingPathComponent("staged/undo.json"),
                                              read: { store.data }, replace: store.replace)
            func verify(_ hidden: Set<String>, writes: Int) {
                precondition(app.phase == .ready && app.managedHidden == hidden && app.pins.saved.isEmpty)
                precondition(Set(app.chosenItems.map(\.bundleID)) == hidden && Set(app.badges.watched) == hidden)
                if native { store.verify(hidden: hidden, writes: writes) }
                else { DispatchQueue.main.runPendingReads() }
            }
            func scan() { app.scanNewButtons(token: app.revision, generation: app.appListGeneration) }

            // A has one button when C starts. A second slot then appears
            // and is still unreadable when the retry budget runs out.
            MenuAccess.visible = [a]
            MenuAccess.slotOverride = [a.pid: 1, c.pid: 1]
            app.start()
            DispatchQueue.main.nextRead()
            precondition(app.catalog.count == 1 && app.managedHidden.isEmpty)
            MenuAccess.visible = [a, c]
            MenuAccess.slotOverride = [a.pid: 2, c.pid: 1]
            for _ in 0..<2 { DispatchQueue.main.nextRead() }
            verify([c.bundleID], writes: 1)
            if !native { precondition(TBMenuVisibility.requests?.last?.contains(a.bundleID) == true) }
            guard let waiting = app.organizerEntries().first(where: { $0.id == a.bundleID }),
                  !waiting.inDrawer, !waiting.movable, waiting.note == "Waiting for icons · ⌘R to retry" else {
                print("FAIL The organizer offered an ineffective move or hid why the button was still visible")
                exit(1)
            }

            // A timed-out read must not release C or hide A.
            MenuAccess.visible = [a, b]
            MenuAccess.slotOverride = [a.pid: 2]
            MenuAccess.live = false
            for _ in 0..<3 { scan() }
            verify([c.bundleID], writes: 1)
            MenuAccess.live = true
            scan()
            let both: Set<String> = [a.bundleID, c.bundleID]
            verify(both, writes: 2)
            let ready = app.organizerEntries().first { $0.id == a.bundleID }
            precondition(ready?.inDrawer == true && ready?.movable == true && ready?.note == nil)
            MenuAccess.visible = [a]
            scan()
            verify(both, writes: 2)
            precondition(app.chosenItems.count == 3)

            // Resume starts with the same handles, but no committed filter.
            app.togglePause()
            MenuAccess.visible = [a, c]
            MenuAccess.slotOverride = [a.pid: 3, c.pid: 1]
            app.togglePause()
            for _ in 0..<3 { DispatchQueue.main.nextRead() }
            verify([c.bundleID], writes: 4)
            if !native {
                let peer = try owner(a.bundleID, 705003)
                MenuAccess.visible = [a, b]
                MenuAccess.slotOverride = [a.pid: 2, peer.pid: 1]
                for _ in 0..<3 { scan() }
                verify([c.bundleID], writes: 4)
                MenuAccess.visible.append(peer)
                scan()
                verify(both, writes: 5)
                precondition(app.chosenItems.count == 4)
            }
            app.togglePause()
            app.rescan?.cancel()
        }
    }

    static func testVoluntaryPause(defaults: UserDefaults, root: URL) {
        let quit = Notification(name: NSApplication.willTerminateNotification)
        defer {
            BarMode.ProcessInfo.processInfo.operatingSystemVersion.majorVersion = 27
            defaults.removeObject(forKey: nativeModeKey)
            NSApp.trusted = true
        }
        enum Change { case permission, mode, reauthorize, resume, overviewResume }
        let cases: [(Int, Bool, Change)] = [(26, false, .permission), (28, false, .permission),
            (27, false, .permission), (27, true, .permission), (27, false, .mode),
            (27, true, .mode), (27, true, .reauthorize), (27, false, .resume), (27, true, .overviewResume)]
        for (major, native, change) in cases {
            BarMode.ProcessInfo.processInfo.operatingSystemVersion.majorVersion = major
            defaults.set(native, forKey: nativeModeKey)
            let app = AppController(defaults: defaults)
            app.status = NSStatusItem()
            if app.mode != .hosted { app.classic = ClassicBar() }
            app.setup.allowPresentation = true
            app.nativeAccess = NativeSwitchAccess(granted: true)
            app.nativeSession = NativeSession(journalURL: root.appendingPathComponent("paused/undo.json"),
                                              read: { fatalError("Read during pause") },
                                              replace: { _, _ in fatalError("Write during pause") })
            if app.mode == .hosted { app.barChanges.start() }
            app.pause()
            guard !app.barChanges.sampling else {
                print("FAIL: Show All Items left the background host scanner running")
                exit(1)
            }
            switch change {
            case .mode:
                app.toggleNativeMode(NSMenuItem())
                precondition(app.nativeModeEnabled != native)
            case .reauthorize:
                app.reauthorizeNativeAccess()
            case .permission, .resume, .overviewResume:
                if change == .overviewResume { app.showOverview() }
                NSApp.trusted = false
                if change == .resume { app.togglePause() }
                else if change == .overviewResume { app.setup.onOverview(.resume) }
                else { app.checkPermission() }
                precondition(app.phase == .permission && DispatchQueue.main.pending == 0)
                NSApp.trusted = true
                app.checkPermission()
            }
            if change == .resume || change == .overviewResume {
                precondition(app.phase == .starting && DispatchQueue.main.pending == 1 && app.barChanges.sampling)
            } else {
                precondition(!app.barChanges.sampling)
                precondition(app.phase == .paused && DispatchQueue.main.pending == 0 && !app.setup.isVisible)
                precondition((app.classic?.starts ?? 0) == 0 && !app.visibility.isFiltering && !app.nativeSession.active)
            }
            app.applicationWillTerminate(quit)
            DispatchQueue.main.runPendingReads()
            precondition(app.phase == .exiting && DispatchQueue.main.pending == 0)
        }
    }

    static func testNativeRecovery(defaults: UserDefaults, root: URL) throws {
        NSRunningApplication.running = []
        defer {
            BarMode.ProcessInfo.processInfo.operatingSystemVersion.majorVersion = 27
            TBMenuVisibility.supported = true
            defaults.removeObject(forKey: nativeModeKey)
        }

        func launch(_ major: Int, host: Bool) -> AppController {
            BarMode.ProcessInfo.processInfo.operatingSystemVersion.majorVersion = major
            TBMenuVisibility.supported = host
            TBMenuVisibility.probes = 0
            BarChanges.starts = 0
            let controller = AppController(defaults: defaults)
            controller.status = NSStatusItem()
            if controller.mode != .hosted { controller.classic = ClassicBar() }
            return controller
        }
        let quit = Notification(name: NSApplication.willTerminateNotification)
        let id = "test.recovery"
        func leaveJournal(_ url: URL, store: SwitchStore) throws {
            let previous = NativeSession(journalURL: url, read: { store.data }, replace: store.replace)
            try previous.apply([id], owners: [id: id])
            store.verify(hidden: [id], writes: 1)
            // Dropping the session releases its lock without restoring it.
        }
        defaults.set(true, forKey: nativeModeKey)
        for major in [26, 28, 29] {
            // The stub NativeSwitchAccess initializer traps if *any* recovery
            // path attempts to initialize the real lazy session.
            let fresh = launch(major, host: true)
            fresh.start()
            fresh.pause()
            fresh.applicationWillTerminate(quit)
            precondition(TBMenuVisibility.probes == 0 && BarChanges.starts == 0)

            let journal = root.appendingPathComponent("saved-\(major)/undo.json")
            let store = SwitchStore([id])
            try leaveJournal(journal, store: store)
            let before = try Data(contentsOf: journal)
            let controller = launch(major, host: true)
            precondition(controller.mode == (major == 26 ? .classic : .mirror) && !controller.nativeModeEnabled)
            controller.nativeSession = NativeSession(journalURL: journal, read: {
                fatalError("Unsupported OS read the switch store")
            }, replace: { _, _ in fatalError("Unsupported OS wrote the switch store") })
            controller.start()
            precondition(controller.classic?.starts == 1 && !controller.nativeRecoveryBlocked)
            controller.pause()
            controller.togglePause()
            precondition(controller.classic?.starts == 2 && !controller.nativeRecoveryBlocked)
            controller.applicationWillTerminate(quit)
            let after = try Data(contentsOf: journal)
            precondition(after == before && controller.nativeSession.recoveryPending)
            precondition(controller.phase == .exiting && !controller.visibility.isFiltering)
            precondition(TBMenuVisibility.probes == 0 && BarChanges.starts == 0)
            store.verify(hidden: [id], writes: 1)
        }

        // macOS 27 can still undo existing claims when native mode was turned
        // off, including if its private hosting interface is unavailable.
        defaults.set(false, forKey: nativeModeKey)
        for host in [true, false] {
            let journal = root.appendingPathComponent("mac27-\(host)/undo.json")
            let store = SwitchStore([id])
            try leaveJournal(journal, store: store)
            let controller = launch(27, host: host)
            controller.nativeSession = NativeSession(journalURL: journal, read: { store.data }, replace: store.replace)
            controller.start()
            precondition(controller.mode == (host ? .hosted : .mirror) && !controller.nativeRecoveryBlocked)
            precondition(TBMenuVisibility.probes == 1 && BarChanges.starts == (host ? 1 : 0))
            precondition(!FileManager.default.fileExists(atPath: journal.path))
            store.verify(hidden: [], writes: 2)
            controller.applicationWillTerminate(quit)
            if host { DispatchQueue.main.nextRead() } // cancelled by termination
            store.verify(hidden: [], writes: 2)
        }

        let journal = root.appendingPathComponent("mac27-no-access/undo.json")
        let store = SwitchStore([id])
        try leaveJournal(journal, store: store)
        let before = try Data(contentsOf: journal)
        let mirror = launch(27, host: false)
        mirror.nativeSession = NativeSession(journalURL: journal, read: { throw CocoaError(.fileReadNoPermission) },
                                             replace: { _, _ in fatalError("Failed recovery must not write") })
        mirror.start()
        precondition(mirror.classic?.starts == 1 && !mirror.nativeRecoveryBlocked && mirror.nativeHintText != nil)
        mirror.applicationWillTerminate(quit)
        let after = try Data(contentsOf: journal)
        precondition(before == after && mirror.nativeSession.recoveryPending)
        store.verify(hidden: [id], writes: 1)
        print("Recovery passed on simulated macOS 27. No host probes or switch access on 26, 28 or 29.")
    }

    static func testPauseRecovery(defaults: UserDefaults, root: URL, id: String) {
        enum Recovery { case retry, reauthorize, permission, running }
        let quit = Notification(name: NSApplication.willTerminateNotification)
        for action in [Recovery.retry, .reauthorize, .permission, .running] {
            let app = AppController(defaults: defaults)
            app.status = NSStatusItem()
            app.setup.allowPresentation = true
            app.nativeAccess = NativeSwitchAccess(granted: true)
            let store = SwitchStore([id])
            let journal = root.appendingPathComponent("pause-recovery/undo.json")
            var readable = true
            app.nativeSession = NativeSession(journalURL: journal, read: {
                guard readable else { throw CocoaError(.fileReadNoPermission) }
                return store.data
            }, replace: store.replace)
            app.start()
            DispatchQueue.main.nextRead()
            store.verify(hidden: [id], writes: 1)
            readable = false
            let warnings = NSAlert.warnings
            if action == .running { app.start() } else { app.togglePause() }
            precondition(NSAlert.warnings == warnings + (action == .running ? 0 : 1))
            precondition(app.nativeRecoveryBlocked && app.phase == .paused && !app.barChanges.sampling)
            // An unsuccessful retry must not lose the original intent either.
            app.togglePause()
            precondition(app.nativeRecoveryBlocked && app.phase == .paused)
            store.verify(hidden: [id], writes: 1)
            readable = true
            switch action {
            case .retry, .running: app.togglePause()
            case .reauthorize: app.reauthorizeNativeAccess()
            case .permission:
                NSApp.trusted = false
                app.checkPermission()
                NSApp.trusted = true
                app.checkPermission()
            }
            precondition(!app.nativeRecoveryBlocked && !app.nativeSession.active)
            store.verify(hidden: [], writes: 2)
            if action != .running {
                precondition(app.phase == .paused && app.pausedByUser && !app.barChanges.sampling)
                precondition(DispatchQueue.main.pending == 0 && app.overviewState().phase == .paused)
                app.togglePause() // only Resume Hiding can reacquire this switch
            }
            precondition(app.phase == .starting && app.barChanges.sampling)
            DispatchQueue.main.nextRead()
            store.verify(hidden: [id], writes: 3)
            app.applicationWillTerminate(quit)
            store.verify(hidden: [], writes: 4)
        }
    }

    static func testOrganizer(defaults: UserDefaults, root: URL) throws {
        func owner(_ id: String, _ pid: pid_t) throws -> MenuItemRef {
            let url = root.appendingPathComponent(id + ".app", isDirectory: true)
            let contents = url.appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let info = ["CFBundlePackageType": "APPL", "CFBundleIdentifier": id]
            try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
            let app = NSRunningApplication(id, pid, url)
            NSRunningApplication.running.append(app)
            return MenuItemRef(bundleID: id, pid: pid, identifier: id + ".button", originalOwner: app)
        }

        try testIncompleteGroups(defaults: defaults, root: root, owner: owner)
        let a = "test.organizer.alpha", b = "test.organizer.beta"
        let both: Set<String> = [a, b]
        let store = SwitchStore([a, b])
        let journal = root.appendingPathComponent("session/undo.json")
        defaults.set(true, forKey: nativeModeKey)
        let controller = AppController(defaults: defaults)
        var failAfterWrite = false
        controller.nativeSession = NativeSession(journalURL: journal, read: { store.data }, replace: { old, next in
            store.replace(old, next)
            if failAfterWrite { throw CocoaError(.fileWriteUnknown) }
        })
        precondition(controller.mode == .hosted && controller.nativeModeEnabled)
        NSRunningApplication.running = [NSRunningApplication("com.apple.MenuBarAgent", 700001)]
        let first = try owner(a, 700002)
        MenuAccess.visible = [first]
        testPauseRecovery(defaults: defaults, root: root, id: a)
        controller.readBar()
        DispatchQueue.main.nextRead()
        store.verify(hidden: [a], writes: 1)
        controller.showOrganizer()
        let window = controller.organizer!
        precondition(window.isVisible && window.entries.map(\.id) == [a])

        func refresh(_ visible: [MenuItemRef]) {
            MenuAccess.visible = visible
            let scans = MenuAccess.scans
            window.refresh()
            guard let work = controller.rescan else { fatalError("Refresh was not scheduled") }
            work.perform()
            precondition(MenuAccess.scans == scans + 1 && !controller.refreshInFlight && !controller.refreshNeeded)
        }

        func check(_ hidden: Set<String>, pinned: Set<String> = [], writes: Int, order: [String]? = nil) {
            precondition(controller.phase == .ready && !controller.nativeRecoveryBlocked)
            precondition(controller.nativeHintText == nil && controller.temporaryBundle == nil)
            precondition(!controller.visibility.isFiltering && controller.managedHidden == hidden)
            let expected = order ?? hidden.sorted()
            precondition(Set(expected) == hidden && controller.chosenItems.map(\.bundleID) == expected)
            precondition(controller.badges.watched == expected)
            precondition(controller.pins.identifiers == pinned)
            precondition((defaults.stringArray(forKey: MenuBarPins.key) ?? []) == pinned.sorted())
            precondition(window.entries.map(\.id) == [a, b] && window.entries.allSatisfy(\.movable))
            precondition(window.entries.filter(\.inDrawer).map(\.id) == hidden.sorted())
            precondition(FileManager.default.fileExists(atPath: journal.path) == !hidden.isEmpty)
            store.verify(hidden: hidden, writes: writes)
        }

        // Only the newcomer is visible to discovery. Each refresh must keep
        // all earlier claims intact, even when no original buttons remain.
        let second = try owner(b, 700003)
        refresh([second])
        check(both, writes: 2)
        refresh([])
        check(both, writes: 2)

        // Drive both directions through the actual callbacks. A second drop
        // on the same column and an arbitrary bundle ID must be inert.
        window.move("test.nonexistent", false)
        window.move(a, false)
        check([b], pinned: [a], writes: 3)
        window.move(a, false)
        refresh([first])
        check([b], pinned: [a], writes: 3)
        window.move(b, false)
        check([], pinned: both, writes: 4)
        precondition(AppController(defaults: defaults).pins.identifiers == both)
        window.move(a, true)
        check([a], pinned: [b], writes: 5)
        window.move(a, true)
        check([a], pinned: [b], writes: 5)
        window.move(b, true)
        check(both, writes: 6)
        precondition(AppController(defaults: defaults).pins.identifiers.isEmpty)

        // A user re-enables the apps outside Tuckbar. Ordinary refreshes
        // respect both choices. An explicit retry releases exactly one hold
        // even though neither app was ever pinned by these external changes.
        store.externalChange(hidden: [b])
        // The organizer can observe a manual switch change first. Retire
        // the old open row and its badge immediately, without writing a
        // switch or waiting for the next discovery cycle.
        controller.drawer.isVisible = true
        controller.updateOrganizer()
        guard !controller.drawer.isVisible, controller.badges.watched == [b],
              controller.chosenItems.map(\.bundleID) == [b],
              window.entries.filter(\.inDrawer).map(\.id) == [b] else {
            print("FAIL: manual re-enable left the old drawer or its unread count active")
            exit(1)
        }
        store.verify(hidden: [b], writes: 6)
        refresh([first])
        check([b], writes: 6)
        refresh([first])
        check([b], writes: 6)
        store.externalChange(hidden: [])
        refresh([first, second])
        check([], writes: 6)
        window.move(a, true)
        refresh([second])
        check([a], writes: 7)
        window.move(b, true)
        check(both, writes: 8)

        // The same controller opens the selected original only after its
        // frame is confirmed. Option-click is display-only. The second app
        // stays hidden through every action and each timed return.
        MenuItems.isolated = first
        var writes = store.writes
        // Short gaps in the app's menu bar are sometimes transient. Only
        // preflight can retry here. Never expose an unconfirmed owner.
        for sequence: [OriginalIsolation] in [[.notReady, .eligible], [.notReady, .unavailable],
                                              [.unavailable], [.notReady, .notReady, .notReady]] {
            let reads = MenuItems.inspections, clicks = MenuItems.actions.count
            MenuItems.preflight = sequence
            controller.activate(first, secondary: false)
            guard MenuItems.inspections == reads + 1 else {
                print("FAIL: reveal skipped the retryable isolation check")
                exit(1)
            }
            for _ in sequence.dropFirst() {
                store.verify(hidden: both, writes: writes)
                precondition(controller.temporaryBundle == nil && MenuItems.actions.count == clicks)
                DispatchQueue.main.nextRead()
            }
            precondition(MenuItems.preflight.isEmpty && MenuItems.inspections == reads + sequence.count)
            if sequence.last == .eligible {
                store.verify(hidden: [b], writes: writes + 1)
                DispatchQueue.main.nextRead()
                precondition(MenuItems.actions.count == clicks + 1 && MenuItems.actions.last?.0 == a)
                controller.endTemporaryIcon()
                writes += 2
            } else {
                precondition(MenuItems.actions.count == clicks)
            }
            precondition(DispatchQueue.main.pending == 0)
            check(both, writes: writes)
        }
        for displayOnly in [false, true] {
            let reads = MenuItems.inspections, clicks = MenuItems.actions.count
            MenuItems.preflight = [.notReady, .eligible]
            if displayOnly { controller.revealOriginal(first) }
            else { controller.activate(first, secondary: false) }
            precondition(DispatchQueue.main.pending == 1)
            controller.endTemporaryIcon()
            DispatchQueue.main.nextRead()
            precondition(MenuItems.inspections == reads + 1 && MenuItems.actions.count == clicks)
            MenuItems.preflight = []
            check(both, writes: writes)
        }
        for gesture: Bool? in [nil, false, true] {
            let actions = MenuItems.actions.count
            if let gesture { controller.activate(first, secondary: gesture) }
            else { controller.revealOriginal(first) }
            precondition(controller.phase == .temporary && controller.temporaryBundle == a)
            precondition(!controller.canReveal(second) && controller.managedHidden == [b])
            precondition(MenuItems.actions.count == actions)
            store.verify(hidden: [b], writes: writes + 1)
            controller.activate(second, secondary: false)
            window.move(b, false)
            DispatchQueue.main.nextRead()
            precondition(controller.temporaryFrames == [MenuItems.frame])
            if let gesture {
                precondition(MenuItems.actions.count == actions + 1)
                let (id, secondary, hidden) = MenuItems.actions.last!
                precondition(id == a && secondary == gesture && hidden == [b])
            } else {
                precondition(MenuItems.actions.count == actions)
            }
            store.verify(hidden: [b], writes: writes + 1)
            guard let timer = controller.activationWatchdog else { fatalError("Missing timed return") }
            timer.perform()
            writes += 2
            check(both, writes: writes)
        }
        // A temporary placeholder can settle after the first read. Retry
        // only pre-action observations, once per revalidated visible frame.
        // Terminal or cancelled attempts must never turn into a delayed click.
        let scenarios: [([OriginalOpenResult], Int, Bool)] = [
            ([.notReady, .sent], 1, false),
            (Array(repeating: .notReady, count: temporaryDelays.count), 0, false),
            ([.unavailable], 0, false),
            ([.manual], 0, false),
            ([.notReady], 0, true)
        ]
        for (replies, expectedClicks, cancel) in scenarios {
            let before = MenuItems.actions.count
            let resolutions = MenuItems.resolutions
            MenuItems.replies = replies
            controller.activate(first, secondary: false)
            guard let ticket = controller.activationTicket else { fatalError("Missing action ticket") }
            let preparationTimer = controller.activationWatchdog
            for reply in replies {
                precondition(controller.activationTicket === ticket && !ticket.isCancelled)
                DispatchQueue.main.nextRead()
                if reply == .unavailable {
                    precondition(controller.phase == .ready && controller.temporaryBundle == nil)
                    store.verify(hidden: both, writes: writes + 2)
                } else {
                    if reply == .notReady && DispatchQueue.main.pending > 0 {
                        precondition(controller.activationWatchdog === preparationTimer,
                                     "A settling slot must not reset the hard preparation deadline")
                    }
                    store.verify(hidden: [b], writes: writes + 1)
                }
            }
            if cancel {
                ticket.cancel()
                DispatchQueue.main.nextRead()
            }
            precondition(MenuItems.replies.isEmpty && MenuItems.resolutions == resolutions + replies.count)
            precondition(MenuItems.actions.count == before + expectedClicks && DispatchQueue.main.pending == 0)
            if replies.last != .unavailable {
                precondition(controller.temporaryFrames == [MenuItems.frame] && controller.temporaryBundle == a)
                guard let close = controller.activationWatchdog else { fatalError("No return after resolution") }
                close.perform()
            }
            writes += 2
            check(both, writes: writes)
        }
        // A final incomplete resolution needs a fresh display-only check.
        // Its last known frame may have disappeared behind another icon.
        let beforeLostSlot = MenuItems.actions.count
        MenuItems.lostFinalSlot = true
        MenuItems.replies = Array(repeating: .notReady, count: temporaryDelays.count)
        controller.activate(first, secondary: false)
        for _ in temporaryDelays { DispatchQueue.main.nextRead() }
        MenuItems.lostFinalSlot = false
        guard controller.phase == .ready && controller.temporaryBundle == nil,
              MenuItems.actions.count == beforeLostSlot else {
            print("FAIL: the last unavailable frame still produced a manual click offer")
            exit(1)
        }
        writes += 2
        check(both, writes: writes)
        // A real click while the Option-only check is pending has priority
        // even though no automatic action ticket exists for this gesture.
        controller.revealOriginal(first)
        var userReturn: DispatchWorkItem?
        MenuAccess.beforeReply = {
            MenuAccess.beforeReply = {
                controller.scheduleTemporaryReturn(after: 30, token: controller.revision)
                userReturn = controller.activationWatchdog
            }
        }
        DispatchQueue.main.nextRead()
        guard let userReturn, controller.activationWatchdog === userReturn else {
            print("FAIL: a late manual prompt shortened an active popup's return timer")
            exit(1)
        }
        userReturn.perform()
        writes += 2
        check(both, writes: writes)
        // A gap in host membership cannot shorten the manual-click timer.
        // A sibling appearing in the same group revokes the reveal.
        controller.revealOriginal(first)
        DispatchQueue.main.nextRead()
        guard let close = controller.activationWatchdog else { fatalError("Missing manual reveal deadline") }
        controller.recheckTemporaryIcon()
        precondition(controller.activationWatchdog === close && controller.temporaryBundle == a)
        MenuItems.conflict = true
        controller.recheckTemporaryIcon()
        MenuItems.conflict = false
        writes += 2
        check(both, writes: writes)
        // A second copy can start while the icon is becoming visible.
        // Never send an action to a now ambiguous owner or hide both.
        let beforeDuplicate = MenuItems.actions.count
        controller.activate(first, secondary: false)
        let racingCopy = NSRunningApplication(a, 700098, first.originalOwner?.bundleURL)
        NSRunningApplication.running.append(racingCopy)
        DispatchQueue.main.nextRead()
        writes += 1
        guard controller.phase == .ready, controller.managedHidden == [b],
              MenuItems.actions.count == beforeDuplicate else {
            print("FAIL: a newly ambiguous temporary target was still offered or opened")
            exit(1)
        }
        store.verify(hidden: [b], writes: writes)
        NSRunningApplication.running.removeAll { $0.processIdentifier == racingCopy.processIdentifier }
        refresh([first])
        check([b], writes: writes)
        window.move(a, true)
        writes += 1
        check(both, writes: writes)

        // A second copy can start just after the reveal. Its presence
        // invalidates the old one-app decision, even before a workspace
        // launch notification arrives. Never hide both on the old timer.
        controller.revealOriginal(first)
        DispatchQueue.main.nextRead()
        let duplicate = NSRunningApplication(a, 700099, first.originalOwner?.bundleURL)
        NSRunningApplication.running.append(duplicate)
        controller.activationWatchdog!.perform()
        writes += 1
        guard controller.managedHidden == [b], store.writes == writes,
              controller.nativeHintText != nil, controller.temporaryBundle == nil else {
            print("FAIL: temporary return hid another running copy of the same app")
            exit(1)
        }
        store.verify(hidden: [b], writes: writes)
        NSRunningApplication.running.removeAll { $0.processIdentifier == duplicate.processIdentifier }
        refresh([first])
        check([b], writes: writes)
        window.move(a, true)
        writes += 1
        check(both, writes: writes)

        // An unrelated launch must not interrupt the requested return.
        controller.revealOriginal(first)
        DispatchQueue.main.nextRead()
        _ = try owner("test.organizer.unrelated", 700095)
        controller.activationWatchdog!.perform()
        writes += 2
        check(both, writes: writes)

        // A newly launched accessory in the same app can own its own
        // menu button before the next discovery updates the catalog.
        controller.revealOriginal(first)
        DispatchQueue.main.nextRead()
        let helperID = "test.organizer.alpha.helper"
        let url = first.originalOwner!.bundleURL!.appendingPathComponent("Contents/Helpers/Child.app", isDirectory: true)
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = ["CFBundlePackageType": "APPL", "CFBundleIdentifier": helperID]
        try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
        let helper = NSRunningApplication(helperID, 700097, url)
        NSRunningApplication.running.append(helper)
        controller.activationWatchdog!.perform()
        writes += 1
        guard controller.managedHidden == [b], store.writes == writes,
              controller.nativeHintText != nil, controller.temporaryBundle == nil else {
            print("FAIL: temporary return reused a switch after its app gained a new helper")
            exit(1)
        }
        store.verify(hidden: [b], writes: writes)
        NSRunningApplication.running.removeAll { $0.processIdentifier == helper.processIdentifier }
        refresh([first])
        check([b], writes: writes)
        window.move(a, true)
        writes += 1
        check(both, writes: writes)

        // A process can exit while the original is open. Even when its
        // replacement reuses all visible identifiers, a stale timer must
        // leave it alone until an explicit return through Organize Icons.
        let actions = MenuItems.actions.count
        controller.revealOriginal(first)
        DispatchQueue.main.nextRead()
        guard let timer = controller.activationWatchdog else { fatalError("Missing replacement guard") }
        NSRunningApplication.running.removeAll { $0.processIdentifier == first.pid }
        let replacement = try owner(a, first.pid)
        timer.perform()
        writes += 1
        precondition(controller.phase == .ready && controller.temporaryBundle == nil)
        precondition(controller.nativeHintText != nil && controller.managedHidden == [b])
        precondition(MenuItems.actions.count == actions)
        store.verify(hidden: [b], writes: writes)
        refresh([replacement])
        check([b], writes: writes)
        window.move(a, true)
        writes += 1
        // A replacement is a newly discovered process, even if its PID was
        // reused. The surviving owner keeps first place and its own badge.
        check(both, writes: writes, order: [b, a])
        // Opening the organizer returns a temporarily revealed icon first.
        // An uncertain write during that return transfers control to recovery.
        controller.status = NSStatusItem()
        MenuItems.isolated = second
        controller.revealOriginal(second)
        DispatchQueue.main.nextRead()
        precondition(controller.temporaryBundle == b)
        failAfterWrite = true
        controller.showOrganizer()
        failAfterWrite = false
        guard controller.nativeRecoveryBlocked, controller.nativeSession.recoveryPending,
              controller.phase == .paused, !window.isVisible else {
            print("FAIL: the organizer reopened over native recovery after a failed temporary return")
            exit(1)
        }
        writes += 2
        precondition(controller.restoreNative(bestEffort: true))
        store.verify(hidden: [], writes: writes + 1)
        precondition(!controller.nativeSession.active && !FileManager.default.fileExists(atPath: journal.path))
    }
}

// Exercise the actual move callbacks, including the edge where the last
// hidden button leaves the second row. Never create a real status item.
private extension AppController {
    static func testHostedAnchors(defaults: UserDefaults) {
        defaults.removeObject(forKey: nativeModeKey)
        defaults.removeObject(forKey: MenuBarPins.key)
        let host = NSRunningApplication("com.apple.MenuBarAgent", 720001)
        let friend = NSRunningApplication("test.stays.hidden", 720002)
        let companion = MenuItemRef(bundleID: friend.bundleIdentifier!, pid: friend.processIdentifier,
                                    identifier: "companion", originalOwner: friend)
        defer {
            NSRunningApplication.running = []
            TBMenuVisibility.requests = nil
            MenuItems.isolated = nil
        }
        for id in ["com.cloudflare.1dot1dot1dot1.macos", "com.jlcodes.cockpit-tools"] {
            let owner = NSRunningApplication(id, 720003, id.contains("cockpit") ? nil : URL(fileURLWithPath: "/test/Owner.app"))
            NSRunningApplication.running = [host, friend, owner]
            let item = MenuItemRef(bundleID: id, pid: owner.processIdentifier, identifier: "button", originalOwner: owner)
            MenuItems.isolated = item
            let app = AppController(defaults: defaults)
            TBMenuVisibility.requests = []
            app.catalog = [item, companion]
            app.lastHost = host.processIdentifier
            app.applySelection()
            DispatchQueue.main.nextRead()
            let initial = TBMenuVisibility.requests!.first!
            let both: Set<String> = [id, companion.bundleID]
            precondition(!app.nativeModeEnabled && app.managedHidden == both && initial.isDisjoint(with: both))
            for action: Bool? in [false, true, nil] {
                let count = MenuItems.actions.count, writes = TBMenuVisibility.requests!.count
                MenuItems.preflight = [.notReady, .eligible]
                if let action { app.activate(item, secondary: action) }
                else { app.revealOriginal(item) }
                precondition(app.managedHidden == both && TBMenuVisibility.requests!.count == writes)
                DispatchQueue.main.nextRead()
                precondition(app.temporaryBundle == id && app.managedHidden == [companion.bundleID])
                precondition(TBMenuVisibility.requests!.last == initial.union([id]))
                precondition(MenuItems.actions.count == count)
                DispatchQueue.main.nextRead()
                if let action {
                    precondition(MenuItems.actions.count == count + 1)
                    let sent = MenuItems.actions.last!
                    precondition(sent.0 == id && sent.1 == action && sent.2 == [companion.bundleID])
                } else {
                    precondition(MenuItems.actions.count == count)
                }
                guard let close = app.activationWatchdog else { fatalError("Missing return timer") }
                close.perform()
                DispatchQueue.main.nextRead()
                precondition(TBMenuVisibility.requests!.last == initial && TBMenuVisibility.requests!.count == writes + 2)
                precondition(app.phase == .ready && app.temporaryBundle == nil && app.managedHidden == both)
            }
            // The original button became invalid after its frame was
            // accepted. Don't invite the user to click a different target.
            MenuItems.replies = [.unavailable]
            app.activate(item, secondary: false)
            DispatchQueue.main.nextRead()
            guard app.temporaryBundle == nil, app.phase == .ready, app.managedHidden == both else {
                print("FAIL: an invalidated temporary button stayed exposed for a manual click")
                exit(1)
            }
            DispatchQueue.main.nextRead()
            // Display-only and refused clicks also need a foreground hit.
            // Another window can cover a still-valid AX menu bar frame.
            MenuItems.lostFinalSlot = true
            for displayOnly in [true, false] {
                let before = MenuItems.actions.count
                if displayOnly { app.revealOriginal(item) }
                else {
                    MenuItems.replies = [.manual]
                    app.activate(item, secondary: true)
                }
                for _ in 0...temporaryDelays.count where DispatchQueue.main.pending > 0 {
                    DispatchQueue.main.nextRead()
                }
                guard app.phase == .ready, app.temporaryBundle == nil, app.managedHidden == both,
                      MenuItems.actions.count == before else {
                    print("FAIL: a covered slot was offered for manual activation", id, displayOnly)
                    exit(1)
                }
            }
            MenuItems.lostFinalSlot = false
            // An unrelated launch and a temporarily incomplete application
            // list must not pull the original out from under its own menu.
            app.recentOwners = app.currentOwners()
            app.activate(item, secondary: false)
            DispatchQueue.main.nextRead()
            let timer = app.activationWatchdog
            let exposed = TBMenuVisibility.requests!.count
            NSWorkspace.shared.omittedPID = item.pid
            NSRunningApplication.running.append(NSRunningApplication("test.other", 720005,
                                                    URL(fileURLWithPath: "/test/Other.app")))
            app.appsChanged()
            NSWorkspace.shared.omittedPID = nil
            app.appsChanged()
            precondition(app.phase == .temporary && app.activationWatchdog === timer)
            precondition(app.managedHidden == [companion.bundleID] && TBMenuVisibility.requests!.count == exposed)
            // An additional instance may not yet have an application URL.
            // Even if discovery's PID set is unchanged, stop exposing both.
            NSRunningApplication.running.append(NSRunningApplication(id, 720006))
            app.appsChanged()
            precondition(app.phase == .ready && app.managedHidden == both && app.temporaryBundle == nil)
            precondition(timer?.isCancelled == true && TBMenuVisibility.requests!.count == exposed + 1)
            NSRunningApplication.running = [host, friend, owner]
            DispatchQueue.main.nextRead()
            // A second instance invalidates the preflight. It must never
            // authorize even a temporary slot, let alone a hidden press.
            let count = MenuItems.actions.count, writes = TBMenuVisibility.requests!.count
            MenuItems.preflight = [.notReady]
            app.activate(item, secondary: false)
            NSRunningApplication.running.append(NSRunningApplication(id, 720004))
            DispatchQueue.main.nextRead()
            DispatchQueue.main.nextRead()
            precondition(DispatchQueue.main.pending == 0 && app.managedHidden == both && app.phase == .ready)
            precondition(MenuItems.actions.count == count && TBMenuVisibility.requests!.count == writes)
            app.visibility.restore()
        }
        print("Simulated WARP and Cockpit Tools passed primary, secondary, display-only, return and duplicate-owner checks.")
    }

    static func testOwnerChanges(defaults: UserDefaults) {
        let home = URL(fileURLWithPath: "/test/Row.app")
        let pid: pid_t = 715001, id = "test.drawer.row"
        let system = BarMode.ProcessInfo.processInfo
        defer {
            NSRunningApplication.running = []
            BarMode.ProcessInfo.processInfo = system
        }
        for major in [27, 26, 28] {
            BarMode.ProcessInfo.processInfo.operatingSystemVersion.majorVersion = major
            let owner = NSRunningApplication(id, pid, home)
            let other = NSRunningApplication("test.other", pid + 1, home)
            let item = MenuItemRef(bundleID: id, pid: pid, identifier: id,
                                   classic: major == 27 ? nil : .init(), originalOwner: owner)
            NSRunningApplication.running = [owner, other]
            let app = AppController(defaults: defaults)
            if major != 27 {
                app.classic = ClassicBar()
                app.classicRow = [item]
            } else {
                TBMenuVisibility.requests = []
                app.visibility.apply([id], keeping: app.pins) { precondition($0) }
            }
            defer { app.visibility.restore(); TBMenuVisibility.requests = nil }
            app.catalog = [item]
            app.recentOwners = app.currentOwners()
            app.phase = .ready
            app.drawer.isVisible = true
            app.watchHiddenItems()
            NSRunningApplication.running = [owner]
            app.appsChanged()
            precondition(app.drawer.isVisible && app.badges.watched == [id], "Unrelated exit closed the row")
            if major == 27 {
                // A launched app with buttons still missing is visible in
                // the top bar and does not belong to the open drawer.
                NSRunningApplication.running = [owner, other]
                let waiting = MenuItemRef(bundleID: other.bundleIdentifier!, pid: other.processIdentifier,
                                          identifier: "waiting", originalOwner: other)
                app.catalog.append(waiting)
                app.awaitingButtons = [waiting.bundleID]
                app.recentOwners = app.currentOwners()
                precondition(app.chosenItems.map(\.bundleID) == [id])
                NSRunningApplication.running = [owner]
                app.appsChanged()
                guard app.drawer.isVisible && app.badges.watched == [id] else {
                    print("FAIL: an app waiting for its first complete button list closed an unrelated drawer")
                    exit(1)
                }
            }
            NSRunningApplication.running = []
            app.appsChanged()
            guard !app.drawer.isVisible, app.badges.watched.isEmpty, app.chosenItems.isEmpty else {
                print("FAIL: a closed app stayed in the open row on simulated macOS", major)
                exit(1)
            }
        }
        BarMode.ProcessInfo.processInfo = system
        let original = NSRunningApplication(id, pid, home)
        NSRunningApplication.running = [original]
        // Moving a hosted item out of the drawer can briefly remove its
        // slot. A timeout confirming its extras is not a second empty read.
        do {
            let old = MenuItemRef(bundleID: id, pid: pid, identifier: "pin", originalOwner: original)
            let check = VisibleOwnerCheck(previous: [old], selected: [pid: id])
            let empty = BarInventory<MenuItemRef>(items: [], slots: [:], live: true)
            MenuItems.extrasReply = nil
            let unanswered = check.apply(empty)
            precondition((MenuItems.lastExtraBudget ?? 0) > 0.32,
                         "An isolated owner needs room for four successful 79 ms reads")
            guard unanswered.deferred == [id] else {
                print("FAIL: a timeout confirming a pinned owner's extras counted as an empty response")
                exit(1)
            }
            MenuItems.extrasReply = []
            precondition(check.apply(empty).deferred.isEmpty, "Confirmed empty slots can still retire a pin's button")
            var extra = old
            extra.isSupplementary = true
            MenuItems.noExtrasBar = true
            precondition(check.apply(empty).deferred.isEmpty, "A pure host owner may have no extras bar")
            let knownExtra = VisibleOwnerCheck(previous: [extra], selected: [pid: id])
            precondition(knownExtra.apply(empty).deferred == [id], "A previously seen extras bar can be rebuilding")
            MenuItems.noExtrasBar = false
            MenuItems.extrasReply = [extra]
            precondition(check.apply(empty).inventory.items.first?.isSupplementary == true)
            MenuItems.extrasReply = []
        }
        // Missing slots and launches both require a final membership
        // check after the application, bar and per-button reads.
        do {
            let now = ProcessInfo.processInfo.systemUptime
            var recovery = PlaceholderRecovery()
            recovery.begin([pid])
            let slots = [pid: 1], owners = [pid: id]
            let sample = recovery.sample(owners: owners, slots: slots, live: true, known: [], excluding: [])
            recovery.completed([], observing: sample)
            MenuItems.lastExtraBudget = nil
            let check = PlaceholderCheck(recovery, owners: owners,
                inventory: BarInventory(items: [], slots: slots, live: true),
                known: [], excluding: [], deadline: now + 0.45)
            precondition(check.attempted.count == 1 && (MenuItems.lastExtraBudget ?? 0) > 0.32)
            for retry in [false, true] {
                let probe = AppController(defaults: defaults)
                probe.phase = .ready
                probe.probes.add(pid: pid, bundleID: id, url: home, at: now - 4)
                if retry { probe.probes.completed(probe.probes.ready(at: now - 4), at: now - 4) }
                MenuItems.lastExtraBudget = nil
                probe.scanNewButtons(token: probe.revision, generation: probe.appListGeneration)
                let budget = MenuItems.lastExtraBudget ?? 0
                precondition(retry ? (0.32...0.4).contains(budget) : budget == 0.24,
                             "A scheduled retry must have enough time to verify a slow app")
                DispatchQueue.main.runPendingReads()
                probe.stopTracking()
                probe.rescan?.cancel()
                probe.visibility.restore()
            }
        }
        // A launch probe can overlap a half-published multi-button group.
        // Keep the delayed retry until we can adopt all of its buttons.
        do {
            let fresh = AppController(defaults: defaults)
            fresh.phase = .ready
            fresh.probes.add(pid: pid, bundleID: id, url: home)
            let primary = MenuItemRef(bundleID: id, pid: pid, identifier: "first", originalOwner: original)
            let extra = MenuItemRef(bundleID: id, pid: pid, identifier: "second", originalOwner: original)
            MenuAccess.visible = [primary]
            MenuAccess.slotOverride = [pid: 2]
            TBMenuVisibility.requests = []
            fresh.scanNewButtons(token: fresh.revision, generation: fresh.appListGeneration)
            guard fresh.catalog.isEmpty, fresh.managedHidden.isEmpty, fresh.probes.contains(pid),
                  fresh.probes.ready().isEmpty, fresh.followUp != nil else {
                print("FAIL: a partial first menu bar cancelled the launched app's delayed retry")
                exit(1)
            }
            MenuAccess.visible = [primary, extra]
            fresh.scanNewButtons(token: fresh.revision, generation: fresh.appListGeneration)
            precondition(!fresh.probes.contains(pid) && fresh.catalog.count == 2 && fresh.managedHidden == [id])
            DispatchQueue.main.runPendingReads()
            fresh.stopTracking()
            fresh.rescan?.cancel()
            fresh.visibility.restore()
            TBMenuVisibility.requests = nil
            MenuAccess.slotOverride = nil
            MenuAccess.visible = []
        }
        let app = AppController(defaults: defaults)
        app.phase = .ready
        let first = MenuItemRef(bundleID: id, pid: pid, identifier: id, isSupplementary: true, originalOwner: original)
        TBMenuVisibility.requests = []
        app.visibility.apply([id], keeping: app.pins) { precondition($0) }
        defer { app.visibility.restore(); TBMenuVisibility.requests = nil }
        let second = MenuItemRef(bundleID: id, pid: pid, identifier: "extra", isSupplementary: true, originalOwner: original)
        app.catalog = [first, second]
        _ = app.hiddenGroups.updating(app.catalog, complete: app.catalog, requested: [pid: id])
        _ = app.hiddenGroups.updating(app.catalog, complete: [first], requested: [pid: id])
        precondition(app.hiddenGroups.confirming == [pid] && app.hiddenGroups.isVerified(app.catalog))
        app.recentOwners = app.currentOwners()
        app.watchHiddenItems()
        MenuAccess.visible = app.catalog
        MenuAccess.beforeReply = {
            app.drawer.isVisible = true
            NSRunningApplication.running = [NSRunningApplication(id, pid, home)]
            app.appsChanged()
            precondition(!app.drawer.isVisible && app.badges.watched.isEmpty && app.catalog.isEmpty)
            guard app.hiddenGroups.confirming.isEmpty && !app.hiddenGroups.isVerified([first, second]) else {
                print("FAIL: a reused PID inherited an earlier launch's pending button removal")
                exit(1)
            }
            precondition(app.probes.contains(pid))
        }
        app.scanNewButtons(token: app.revision, generation: app.appListGeneration)
        MenuAccess.visible = []
        guard app.catalog.isEmpty && app.refreshNeeded && app.probes.contains(pid) else {
            print("FAIL: an older scan overwrote the launch probe for a replacement app")
            exit(1)
        }
        print("Open rows discard exited owners and reused process IDs without closing on unrelated exits.")
    }

    static func testLiveOrganizer(defaults: UserDefaults) {
        let home = URL(fileURLWithPath: "/test/Reader.app")
        let previous = BarMode.ProcessInfo.processInfo
        defer {
            BarMode.ProcessInfo.processInfo = previous
            NSRunningApplication.running = []
            MenuItems.meters = []
            MenuAccess.visible = []
        }
        var failures = [String]()
        for major in [27, 26, 28] {
            BarMode.ProcessInfo.processInfo.operatingSystemVersion.majorVersion = major
            let owner = NSRunningApplication("test.organizer.paused", 712001, home)
            let item = MenuItemRef(bundleID: owner.bundleIdentifier!, pid: owner.processIdentifier,
                                   identifier: "reader", classic: major == 27 ? nil : .init(), originalOwner: owner)
            NSRunningApplication.running = [owner]
            MenuAccess.visible = [item]
            let controller = AppController(defaults: defaults)
            if major != 27 { controller.classic = ClassicBar() }
            controller.phase = .paused
            controller.recentOwners = controller.currentOwners()
            controller.catalog = [item]
            controller.showOrganizer()
            let window = controller.organizer!
            precondition(window.entries.map(\.id) == [item.bundleID])
            // Only run one trailing read for a burst of requests made
            // while a scan is in flight, even when its reply is outdated.
            let scans = MenuAccess.scans + MenuItems.passes
            MenuAccess.beforeReply = { for _ in 0..<10 { window.refresh() } }
            window.refresh()
            if MenuAccess.scans + MenuItems.passes != scans + 2 {
                failures.append("macOS \(major): repeated refresh queued redundant full scans")
            }
            // A newer refresh wins before the retry and while it is in flight.
            for reply in [false, true] {
                MenuAccess.visible = []
                window.refresh()
                precondition(DispatchQueue.main.pending == 1)
                if reply {
                    MenuAccess.beforeReply = { MenuAccess.visible = [item]; window.refresh() }
                } else {
                    window.close()
                    MenuAccess.visible = [item]
                    controller.showOrganizer()
                    MenuAccess.visible = []
                }
                DispatchQueue.main.nextRead()
                precondition(window.entries.map(\.id) == [item.bundleID])
            }
            if major == 27 {
                var extra = item
                extra.isSupplementary = true
                controller.catalog = [extra]
                MenuAccess.visible = []
                MenuItems.extrasReply = nil
                window.refresh()
                if DispatchQueue.main.pending == 1 { DispatchQueue.main.nextRead() }
                if window.entries.isEmpty { failures.append("an unreadable supplementary menu removed a verified row") }
                MenuItems.extrasReply = []
                controller.catalog = [extra]
                window.refresh()
                DispatchQueue.main.nextRead()
                precondition(window.entries.isEmpty, "Confirmed empty menus must still be removable")
            } else {
                // Simulate a timeout after the first app. Rotate through
                // unknown owners without dropping the previously known app.
                let slow = NSRunningApplication("test.paused.slow", 712007, home)
                let last = NSRunningApplication("test.paused.late", 712008, home)
                let button = MenuItemRef(bundleID: last.bundleIdentifier!, pid: last.processIdentifier,
                                         identifier: "later", classic: .init(), originalOwner: last)
                NSRunningApplication.running = [owner, slow, last]
                MenuAccess.visible = [button]
                MenuItems.sampleLimit = 1
                for _ in 0..<3 { window.refresh() }
                if Set(window.entries.map(\.id)) != [item.bundleID, button.bundleID] {
                    failures.append("macOS \(major): last app starved by interrupted scans")
                }
                MenuItems.sampleLimit = nil
                NSRunningApplication.running = [owner]
            }
            MenuAccess.visible = [item]
            window.refresh()
            precondition(window.entries.map(\.id) == [item.bundleID])
            // Refresh must be read-only while all originals are visible.
            // A slow app or a brief rebuild cannot disprove a working button.
            MenuAccess.visible = []
            if major != 27 {
                MenuItems.incomplete = [item.pid]
                window.refresh()
                precondition(DispatchQueue.main.pending == 0 && window.entries.count == 1)
                MenuItems.incomplete = []
            }
            window.refresh()
            precondition(window.entries.count == 1)
            MenuAccess.visible = [item]
            DispatchQueue.main.nextRead()
            precondition(window.entries.count == 1)
            MenuAccess.visible = []
            window.refresh()
            precondition(window.entries.count == 1)
            DispatchQueue.main.nextRead()
            if !window.entries.isEmpty { failures.append("macOS \(major): disabled button survives confirmed refresh") }
            MenuAccess.visible = [item]
            window.refresh()
            precondition(window.entries.map(\.id) == [item.bundleID])
            NSRunningApplication.running = []
            MenuAccess.visible = []
            controller.appsChanged()
            if !window.entries.isEmpty { failures.append("macOS \(major): closed app remains in paused organizer") }
            precondition(controller.phase == .paused && !controller.visibility.isFiltering)
            precondition(controller.classic?.starts ?? 0 == 0 && controller.pins.identifiers.isEmpty)
            window.close()
        }
        BarMode.ProcessInfo.processInfo = previous
        let status = NSRunningApplication("com.bjango.istatmenus.status", 712002)
        let meter = MenuItemRef(bundleID: status.bundleIdentifier!, pid: status.processIdentifier,
                                identifier: "cpu", originalOwner: status)
        let controller = AppController(defaults: defaults)
        controller.phase = .ready
        controller.showOrganizer()
        let window = controller.organizer!
        precondition(window.entries.isEmpty)
        NSRunningApplication.running = [status]
        MenuItems.meters = [meter]
        controller.appsChanged()
        if window.entries.map(\.id) != [meter.bundleID] {
            failures.append("running iStat with a verified button never appeared in the open organizer")
        }
        let reads = MenuItems.meterReads
        NSRunningApplication.running.append(NSRunningApplication("test.unrelated", 712003))
        controller.appsChanged()
        precondition(MenuItems.meterReads == reads, "Unrelated apps must not trigger extra meter reads")
        let relaunched = NSRunningApplication(meter.bundleID, meter.pid)
        NSRunningApplication.running = [relaunched]
        MenuItems.meters = [MenuItemRef(bundleID: meter.bundleID, pid: meter.pid,
                                       identifier: "gpu", originalOwner: relaunched)]
        controller.appsChanged()
        if controller.organizerMeters[meter.pid]?.identifier != "gpu" {
            failures.append("iStat relaunch using the same process ID was missed")
        }
        // A new meter helper can take longer than the 350 ms confirmation
        // delay to publish its first button. No row before positive evidence.
        NSRunningApplication.running = [status]
        MenuItems.meters = []
        controller.appsChanged()
        // A manual refresh supersedes the first read, not the new
        // launch's delayed opportunity to publish a button.
        window.refresh()
        controller.meterRetry?.perform()
        precondition(window.entries.isEmpty)
        MenuItems.meters = [meter]
        controller.meterRetry?.perform()
        if window.entries.map(\.id) != [meter.bundleID] {
            failures.append("a slow iStat launch needed a manual refresh")
        }
        precondition(controller.meterRetry == nil)
        precondition(controller.catalog.isEmpty && controller.badges.watched.isEmpty)
        window.close()
        let closedReads = MenuItems.meterReads
        NSRunningApplication.running = [status]
        controller.appsChanged()
        precondition(MenuItems.meterReads == closedReads)
        if !failures.isEmpty {
            for problem in failures { print("FAIL:", problem) }
            exit(1)
        }
        print("Open organizer followed iStat launch and paused app exits on simulated macOS 26, 27 and 28.")
    }

    // Workspace notifications can precede the list they describe, or be
    // coalesced when a helper relaunches. Never wait for a second event.
    static func testQuietMeterChanges(defaults: UserDefaults) {
        let id = "com.bjango.istatmenus.status"
        let pid: pid_t = 713003
        var failures: [String] = []
        for paused in [false, true] {
            let app = AppController(defaults: defaults)
            app.status = NSStatusItem()
            app.phase = paused ? .paused : .ready
            defer {
                app.organizer?.close()
                NSRunningApplication.running = []
                MenuItems.meters = []
            }
            func ticks(_ n: Int = 4) { for _ in 0..<n { app.checkPermission() } }
            func publish(_ launch: NSRunningApplication, _ name: String) {
                NSRunningApplication.running = [launch]
                MenuItems.meters = [MenuItemRef(bundleID: id, pid: pid, identifier: name, originalOwner: launch)]
            }
            let first = NSRunningApplication(id, pid)
            let second = NSRunningApplication(id, pid)
            app.showOrganizer()
            let window = app.organizer!
            app.appsChanged()
            let initial = MenuItems.meterReads
            ticks(8)
            publish(first, "cpu")
            ticks(3)
            precondition(window.entries.isEmpty && MenuItems.meterReads == initial)
            ticks(1)
            if window.entries.map(\.id) != [id] || MenuItems.meterReads != initial + 1 {
                failures.append("late first iStat launch missed while paused=\(paused)")
                window.refresh()
            }
            let reads = MenuItems.meterReads
            ticks(8)
            precondition(MenuItems.meterReads == reads, "Do not keep reading a healthy meter")
            publish(second, "gpu")
            ticks()
            if app.organizerMeters[pid]?.identifier != "gpu" || MenuItems.meterReads != reads + 1 {
                failures.append("silent iStat relaunch retained the previous process while paused=\(paused)")
                window.refresh()
            }
            precondition(window.entries.count == 1 && !window.entries[0].movable && !window.entries[0].inDrawer)
            let beforeExit = MenuItems.meterReads
            second.markTerminated()
            NSRunningApplication.running = [NSRunningApplication("test.unrelated", pid)]
            ticks()
            if !window.entries.isEmpty { failures.append("terminated iStat row stayed visible while paused=\(paused)") }
            window.close()
            publish(first, "cpu")
            ticks(8)
            precondition(MenuItems.meterReads == beforeExit && app.catalog.isEmpty && app.pins.identifiers.isEmpty)
        }
        if !failures.isEmpty {
            for issue in failures { print("FAIL:", issue) }
            exit(1)
        }
        print("iStat discovery, same-PID relaunch and exit recovered without a second workspace event.")
    }

    static func testLateMeterAllowlist(defaults: UserDefaults) {
        let host = NSRunningApplication("com.apple.MenuBarAgent", 713000)
        let owner = NSRunningApplication("test.reader", 713001)
        let item = MenuItemRef(bundleID: owner.bundleIdentifier!, pid: owner.processIdentifier,
                               identifier: "reader", originalOwner: owner)
        for organize in [true, false] {
            NSRunningApplication.running = [host, owner]
            MenuAccess.visible = [item]
            MenuItems.meters = []
            TBMenuVisibility.requests = []
            let app = AppController(defaults: defaults)
            defer {
                app.visibility.restore()
                app.organizer?.close()
                NSRunningApplication.running = []
                MenuAccess.visible = []
                MenuItems.meters = []
                TBMenuVisibility.requests = nil
            }
            func drain() {
                for _ in 0..<8 {
                    app.rescan?.perform()
                    DispatchQueue.main.runPendingReads()
                    if app.rescan == nil && DispatchQueue.main.pending == 0 { return }
                }
                fatalError("Unbounded refresh for a locked meter")
            }
            app.lastHost = host.processIdentifier
            app.catalog = [item]
            app.recentOwners = app.currentOwners()
            app.applySelection()
            drain()
            if organize { app.showOrganizer(); drain() }
            if !organize {
                // The launch notification can precede the updated workspace
                // list. No second callback, organizer or button read required.
                app.appsChanged()
                drain()
                let delayed = "com.bjango.istatmenus.delayed"
                let writes = TBMenuVisibility.requests!.count
                let reads = MenuItems.meterReads
                NSRunningApplication.running.append(NSRunningApplication(delayed, 713004))
                for _ in 0..<3 { app.barChanges.onPoll(); drain() }
                guard let allowed = TBMenuVisibility.requests!.last, allowed.contains(delayed),
                      !allowed.contains(item.bundleID), app.managedHidden == [item.bundleID] else {
                    print("FAIL: a helper listed after its only launch event stayed hidden with organizer closed")
                    exit(1)
                }
                precondition(TBMenuVisibility.requests!.count == writes + 1 && MenuItems.meterReads == reads)
            }
            // KVO can report the helper before a URL or an ordinary app
            // appears. A different helper may then reuse the very same PID.
            for suffix in ["cpu", "gpu"] {
                let id = "com.bjango.istatmenus." + suffix
                let helper = NSRunningApplication(id, 713002)
                let count = TBMenuVisibility.requests!.count
                NSRunningApplication.running = [host, owner, helper]
                MenuItems.meters = [MenuItemRef(bundleID: id, pid: helper.processIdentifier,
                                                identifier: suffix, originalOwner: helper)]
                app.appsChanged()
                drain()
                app.appsChanged()
                drain()
                guard TBMenuVisibility.requests!.last!.contains(id) else {
                    print("FAIL: a new meter with no bundle URL stayed hidden", suffix, organize)
                    exit(1)
                }
                precondition(TBMenuVisibility.requests!.count == count + 1 && app.managedHidden == [item.bundleID])
                if organize {
                    precondition(app.organizer!.entries.contains { $0.id == id && !$0.movable && !$0.inDrawer })
                }
            }
        }
        print("URL-less iStat helpers remained visible across launches and PID reuse.")
    }

    static func testMeterRefresh(defaults: UserDefaults, meterID: String) {
        let host = NSRunningApplication("com.apple.MenuBarAgent", 711000)
        let owner = NSRunningApplication("test.organizer.reader", 711001)
        let status = NSRunningApplication(meterID, 711002)
        let app = MenuItemRef(bundleID: owner.bundleIdentifier!, pid: owner.processIdentifier,
                              identifier: "reader", originalOwner: owner)
        let meter = MenuItemRef(bundleID: status.bundleIdentifier!, pid: status.processIdentifier,
                                identifier: "cpu", originalOwner: status)
        NSRunningApplication.running = [host, owner, status]
        MenuAccess.visible = []
        MenuItems.missingMeter = .inconclusive
        TBMenuVisibility.requests = []
        let controller = AppController(defaults: defaults)
        defer {
            controller.visibility.restore()
            TBMenuVisibility.requests = nil
            NSRunningApplication.running = []
            MenuItems.meters = []
            MenuItems.missingMeter = .absent
            MenuAccess.visible = []
        }
        controller.lastHost = host.processIdentifier
        controller.catalog = [app]
        controller.applySelection()
        DispatchQueue.main.nextRead() // initial geometry
        controller.showOrganizer()
        let window = controller.organizer!
        func meterCount() -> Int {
            window.entries.filter { $0.id == meter.bundleID && !$0.inDrawer && !$0.movable }.count
        }
        func finishRefresh() {
            let scans = MenuAccess.scans
            guard let work = controller.rescan else { fatalError("Expected scheduled organizer refresh") }
            work.perform()
            DispatchQueue.main.nextRead() // delayed app discovery
            DispatchQueue.main.nextRead() // refreshed geometry
            precondition(MenuAccess.scans == scans + 1 && !controller.refreshInFlight && !controller.refreshNeeded)
        }
        func retryMeter() {
            guard let retry = controller.meterRetry else { fatalError("Expected a meter retry") }
            retry.perform()
            precondition(controller.meterRetry == nil, "Meter retry must be bounded")
        }
        finishRefresh() // opening the organizer also requests a scan
        precondition(meterCount() == 0, "Running iStat alone cannot establish a button")
        MenuItems.meters = [meter]
        retryMeter()
        precondition(meterCount() == 1)

        let beforeBurst = MenuItems.meterReads
        MenuAccess.beforeReply = { for _ in 0..<15 { window.refresh() } }
        window.refresh()
        let burstReads = MenuItems.meterReads - beforeBurst
        guard burstReads == 2 && meterCount() == 1 else {
            print("FAIL: repeated organizer refreshes queued", burstReads, "iStat reads instead of two")
            exit(1)
        }
        finishRefresh()

        // The meter's separate AX request can time out while its original
        // owner is still running. Refresh Icons must keep the verified row.
        MenuItems.meters = []
        for first in [MeterReading<MenuItemRef>.inconclusive, .absent] {
            MenuItems.missingMeter = first
            window.refresh()
            precondition(meterCount() == 1, "Refresh Icons removed the verified row on the first miss")
            MenuItems.missingMeter = .inconclusive
            retryMeter()
            finishRefresh()
            precondition(meterCount() == 1, "The locked iStat row disappeared after discovery and layout")
        }
        precondition(controller.managedHidden == [app.bundleID] && controller.badges.watched == [app.bundleID])
        precondition(controller.pins.identifiers.isEmpty && TBMenuVisibility.requests?.count == 1)

        // A new host triggers full discovery instead of an incremental scan.
        // Its inventory contains apps, never the separately read meters.
        let newHost = NSRunningApplication("com.apple.MenuBarAgent", 711003)
        NSRunningApplication.running = [newHost, owner, status]
        MenuAccess.visible = [app]
        window.refresh()
        let superseded = controller.meterRetry!
        MenuItems.meters = [meter]
        window.refresh()
        precondition(superseded.isCancelled && controller.meterRetry == nil)
        finishRefresh()
        precondition(controller.lastHost == newHost.processIdentifier && meterCount() == 1)
        precondition(window.entries.filter(\.inDrawer).map(\.id) == [app.bundleID])

        // A newer Refresh Icons result wins even if the old retry already
        // read an empty bar and its reply is waiting on the main queue.
        MenuItems.meters = []
        MenuItems.missingMeter = .absent
        window.refresh()
        MenuAccess.beforeReply = {
            MenuItems.meters = [meter]
            window.refresh()
        }
        retryMeter()
        finishRefresh()
        precondition(meterCount() == 1, "Stale empty reply overrode a newer result")

        // The same helper can rebuild every button for longer than the
        // short confirmation interval. No later user action should be needed.
        MenuItems.meters = []
        for final in [MeterReading<MenuItemRef>.found(meter), .inconclusive, .absent] {
            MenuItems.missingMeter = .absent
            window.refresh()
            precondition(meterCount() == 1)
            controller.meterRetry?.perform()
            finishRefresh()
            guard meterCount() == 1, controller.meterRetry != nil else {
                print("FAIL: two brief misses dropped the locked iStat row with no recovery pending")
                exit(1)
            }
            for _ in 0..<10 { controller.updateOrganizer() }
            precondition(meterCount() == 1)
            MenuItems.missingMeter = final
            retryMeter()
            if case .absent = final {
                precondition(meterCount() == 0, "Confirmed removal must eventually retire a disabled meter")
            } else {
                precondition(meterCount() == 1, "The delayed read lost a live meter")
            }
        }
        // The owner may still be rebuilding its bar on the next refresh.
        window.refresh()
        precondition(meterCount() == 0, "Do not invent a row for an empty bar")
        MenuItems.meters = [meter]
        retryMeter()
        finishRefresh()
        precondition(meterCount() == 1, "A late first button should appear without reopening the window")

        // End the entire initial retry sequence, then publish a button in
        // the same process without a workspace event or another manual scan.
        controller.status = NSStatusItem()
        MenuItems.meters = []
        MenuItems.missingMeter = .absent
        window.refresh()
        controller.meterRetry?.perform()
        retryMeter()
        finishRefresh()
        precondition(meterCount() == 0 && controller.meterRetry == nil)
        let beforeLateButton = MenuItems.meterReads
        MenuItems.meters = [meter]
        for _ in 0..<3 { controller.checkPermission() }
        precondition(MenuItems.meterReads == beforeLateButton, "Late button checks must stay throttled")
        controller.checkPermission()
        guard meterCount() == 1, MenuItems.meterReads == beforeLateButton + 1 else {
            print("FAIL: iStat rebuilt after all retries and required a manual refresh")
            exit(1)
        }
        for _ in 0..<8 { controller.checkPermission() }
        precondition(MenuItems.meterReads == beforeLateButton + 1, "Never poll a healthy meter")

        // Process lookup can fail even when the workspace still lists the
        // same helper. The fallback is only for this non-interactive row.
        MenuAccess.beforeReply = { NSRunningApplication.unavailablePID = meter.pid }
        window.refresh()
        precondition(meterCount() == 1, "A temporary PID lookup failure removed the locked meter")
        NSRunningApplication.unavailablePID = nil
        finishRefresh()
        precondition(meterCount() == 1)

        // Workspace enumeration and direct lookup can disagree in either direction.
        NSWorkspace.shared.omittedPID = meter.pid
        window.refresh()
        finishRefresh()
        guard meterCount() == 1 else {
            print("FAIL: workspace omission discarded a verified, directly resolvable launch")
            exit(1)
        }
        guard TBMenuVisibility.requests?.last?.contains(meterID) == true else {
            print("FAIL: verified iStat entry locked in organizer but omitted from host filter", meterID)
            exit(1)
        }
        NSWorkspace.shared.omittedPID = nil

        // A workspace notification can race the PID lookup during a
        // refresh. A bundle query still identifies this exact live launch.
        NSWorkspace.shared.omittedPID = meter.pid
        NSRunningApplication.unavailablePID = meter.pid
        controller.appsChanged()
        guard meterCount() == 1 else {
            print("FAIL: workspace change removed a verified iStat meter despite the same live launch")
            exit(1)
        }
        NSWorkspace.shared.omittedPID = nil
        NSRunningApplication.unavailablePID = nil
        precondition(controller.managedHidden == [app.bundleID] && controller.badges.watched == [app.bundleID])

        // A single missing workspace snapshot must not require reopening.
        NSRunningApplication.running = [newHost, owner]
        controller.appsChanged()
        precondition(meterCount() == 1 && controller.meterRetry != nil,
                     "Brief workspace, PID and bundle lookup gaps must be confirmed")
        NSRunningApplication.running = [newHost, owner, status]
        retryMeter()
        precondition(meterCount() == 1)

        // A longer lookup gap can outlast the fast retry. Keep no row
        // while unresolved. Recover from fresh evidence without a manual
        // scan, even if macOS never posts a second workspace event.
        NSRunningApplication.running = [newHost, owner]
        controller.appsChanged()
        retryMeter()
        precondition(meterCount() == 0 && controller.missingMeterOwners[meter.pid]?.isEqual(status) == true)
        let beforeGap = MenuItems.meterReads
        for _ in 0..<8 { controller.checkPermission() }
        precondition(MenuItems.meterReads == beforeGap && meterCount() == 0)
        NSRunningApplication.running = [newHost, owner, status]
        for _ in 0..<12 { controller.checkPermission() }
        precondition(meterCount() == 1 && controller.missingMeterOwners.isEmpty)
        precondition(MenuItems.meterReads == beforeGap + 1, "A returned helper needs a single fresh read")

        // Never probe a different process that received the old PID,
        // even if a previous meter reply is still available.
        NSRunningApplication.running = [newHost, owner]
        controller.appsChanged()
        retryMeter()
        let beforeReuse = MenuItems.meterReads
        let stranger = NSRunningApplication("test.unrelated.helper", meter.pid)
        NSRunningApplication.running = [newHost, owner, stranger]
        for _ in 0..<8 { controller.checkPermission() }
        precondition(controller.missingMeterOwners.isEmpty && meterCount() == 0)
        precondition(MenuItems.meterReads == beforeReuse, "A recycled PID cannot authorize a meter read")
        NSRunningApplication.running = [newHost, owner, status]
        controller.appsChanged()
        precondition(meterCount() == 1)

        NSRunningApplication.running = [newHost, owner]
        MenuItems.meters = []
        window.refresh()
        precondition(meterCount() == 1, "A manual refresh dropped a live helper before confirmation")
        NSRunningApplication.running = [newHost, owner, status]
        MenuItems.meters = [meter]
        controller.meterRetry?.perform()
        finishRefresh()
        precondition(meterCount() == 1 && controller.meterRetry == nil)

        // A newer refresh supersedes a pending slow confirmation.
        MenuItems.meters = []
        window.refresh()
        controller.meterRetry?.perform()
        let lateRetry = controller.meterRetry!
        MenuItems.meters = [meter]
        window.refresh()
        finishRefresh()
        precondition(lateRetry.isCancelled && controller.meterRetry == nil && meterCount() == 1)

        // A late result must not transfer the row to a different launch,
        // even when the new status process reuses the same PID and bundle ID.
        let replacement = NSRunningApplication(meter.bundleID, meter.pid)
        MenuAccess.beforeReply = {
            NSRunningApplication.running = [newHost, owner, replacement]
            controller.appsChanged()
            precondition(!window.entries.contains { $0.id == meter.bundleID })
        }
        window.refresh()
        finishRefresh()
        precondition(!window.entries.contains { $0.id == meter.bundleID })
        MenuItems.meters = [MenuItemRef(bundleID: meter.bundleID, pid: meter.pid, identifier: "cpu",
                                       originalOwner: replacement)]
        window.refresh()
        finishRefresh()
        precondition(meterCount() == 1)
        // A real exit during the long confirmation must remove the row
        // immediately. Its pending read cannot resurrect the old launch.
        MenuItems.meters = []
        window.refresh()
        controller.meterRetry?.perform()
        finishRefresh()
        let pendingAtExit = controller.meterRetry!
        replacement.markTerminated()
        NSRunningApplication.running = [newHost, owner]
        controller.appsChanged()
        precondition(!window.entries.contains { $0.id == meter.bundleID }, "Quit meter stayed in the organizer")
        let readsAtExit = MenuItems.meterReads
        precondition(pendingAtExit.isCancelled && controller.meterRetry == nil)
        pendingAtExit.perform()
        precondition(MenuItems.meterReads == readsAtExit && meterCount() == 0)
        print("Refresh Icons passed iStat missed reads, stale replies, confirmed removal, relaunch and exit.", meterID)
    }

    static func testHostedAndMirror(defaults: UserDefaults) {
        defaults.removeObject(forKey: nativeModeKey)
        defaults.removeObject(forKey: MenuBarPins.key)
        NSRunningApplication.running = []
        func item(_ id: String, _ pid: pid_t) -> MenuItemRef {
            let app = NSRunningApplication(id, pid)
            NSRunningApplication.running.append(app)
            return MenuItemRef(bundleID: id, pid: pid, identifier: id, originalOwner: app)
        }
        let app = item("test.organizer.app", 710001)
        let meter = item("com.bjango.istatmenus.status", 710002)
        let group = item("com.apple.menuextra.controlcenter-BentoBox-1", 710003)
        let focus = item("com.apple.menuextra.focus", 710004)
        let id = app.bundleID
        TBMenuVisibility.requests = []
        let hosted = AppController(defaults: defaults)
        hosted.catalog = [app]
        hosted.extras = [group, focus]
        hosted.applySelection()
        precondition(hosted.mode == .hosted && hosted.managedHidden == [id])
        precondition(TBMenuVisibility.requests?.last?.contains(meter.bundleID) == true)
        hosted.showOrganizer()
        let window = hosted.organizer!
        func row(_ item: MenuItemRef) -> IconOrganizer.Entry {
            let matches = window.entries.filter { $0.id == item.bundleID }
            precondition(matches.count == 1)
            return matches[0]
        }
        func checkHiddenGroup() {
            precondition(hosted.tuckedExtras.map(\.bundleID) == [group.bundleID, focus.bundleID])
            precondition(hosted.rowExtras.map(\.bundleID) == [focus.bundleID], "Keep unrelated system controls in the row")
            precondition(hosted.overviewState().icons.count == 2, "Only the app and Focus belong in the preview")
            precondition(!window.entries.contains { $0.id == group.bundleID }, "Hidden group leaked into the organizer")
            precondition(row(app).inDrawer && row(app).movable)
            precondition(hosted.managedHidden == [id] && hosted.pins.identifiers.isEmpty)
            precondition(hosted.badges.watched == [id] && hosted.visibility.isFiltering)
        }
        // Seeing a running iStat helper alone must not manufacture a row.
        precondition(!window.entries.contains { $0.id == meter.bundleID })
        MenuItems.meters = [meter, meter]
        window.refresh()
        precondition(!row(meter).movable && !row(meter).inDrawer && row(meter).note != nil)
        // The filter is active before the first geometry check completes.
        checkHiddenGroup()
        MenuItems.systemVisible = [group.bundleID]
        DispatchQueue.main.nextRead()
        precondition(!row(group).inDrawer && !row(group).movable && row(group).note != nil)
        precondition(hosted.rowExtras.map(\.bundleID) == [focus.bundleID] && hosted.overviewState().icons.count == 2)
        window.move(group.bundleID, true)
        window.move(meter.bundleID, true)
        precondition(hosted.pins.identifiers.isEmpty && hosted.chosenItems.map(\.bundleID) == [id])
        precondition(TBMenuVisibility.requests?.count == 1)
        window.move(id, false)
        precondition(!row(app).inDrawer && row(app).movable && !row(group).inDrawer)
        precondition(hosted.pins.identifiers == [id] && hosted.managedHidden.isEmpty)
        precondition(!hosted.visibility.isFiltering && hosted.badges.watched.isEmpty)
        window.move(id, false)
        MenuItems.systemVisible = []
        window.move(id, true)
        DispatchQueue.main.nextRead()
        checkHiddenGroup()
        // A stale drag from the previously visible group must change nothing.
        let requests = TBMenuVisibility.requests!
        let saved = defaults.stringArray(forKey: MenuBarPins.key)
        window.move(group.bundleID, true)
        window.move(group.bundleID, false)
        checkHiddenGroup()
        precondition(requests.count == 2 && requests.first == requests.last && TBMenuVisibility.requests == requests)
        precondition(defaults.stringArray(forKey: MenuBarPins.key) == saved)
        // A reused PID and identical bundle ID do not identify the same meter.
        NSRunningApplication.running.removeAll { $0.processIdentifier == meter.pid }
        _ = item(meter.bundleID, meter.pid)
        hosted.updateOrganizer()
        precondition(!window.entries.contains { $0.id == meter.bundleID })
        hosted.visibility.restore()
        hosted.organizer?.close()
        TBMenuVisibility.requests = nil
        MenuItems.meters = []

        // Mirror mode publishes a second-row selection while leaving the
        // original in place. Exercise both saved moves while grouping is
        // paused, then simulate ClassicBar publishing the resulting selection.
        TBMenuVisibility.supported = false
        defer { TBMenuVisibility.supported = true }
        let mirror = AppController(defaults: defaults)
        var copy = app
        copy.classic = .init()
        mirror.classic = ClassicBar()
        mirror.catalog = [copy]
        mirror.classicRow = [copy]
        mirror.phase = .ready
        mirror.showOrganizer()
        let view = mirror.organizer!
        func checkMirror(_ selected: Bool) {
            mirror.updateOrganizer()
            precondition(mirror.mode == .mirror && !mirror.visibility.isFiltering)
            precondition(view.entries.count == 1 && view.entries[0].inDrawer == selected)
            precondition(view.entries[0].movable && view.entries[0].note == "Original stays in the menu bar")
            precondition(mirror.chosenItems.count == (selected ? 1 : 0))
        }
        checkMirror(true)
        for selected in [false, true] {
            mirror.phase = .paused
            mirror.classicRow = []
            mirror.updateOrganizer()
            view.move(id, selected)
            precondition(view.entries[0].inDrawer == selected && mirror.pins.keepsVisible(id) != selected)
            precondition(defaults.stringArray(forKey: MenuBarPins.key) == (selected ? [] : [id]))
            mirror.classicRow = selected ? [copy] : []
            mirror.phase = .ready
            checkMirror(selected)
        }
    }
}

// A shared native switch may already have been acquired by the automatic
// selection. The organizer must show the real location without offering a
// drag that would silently change a sibling's switch.
private extension AppController {
    static func testSharedSwitch(defaults: UserDefaults, root: URL) throws {
        NSRunningApplication.running = []
        func button(_ id: String, pid: pid_t, in folder: URL) throws -> MenuItemRef {
            let url = folder.appendingPathComponent(id + ".app", isDirectory: true)
            let contents = url.appendingPathComponent("Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let info = ["CFBundlePackageType": "APPL", "CFBundleIdentifier": id]
            try PropertyListEncoder().encode(info).write(to: contents.appendingPathComponent("Info.plist"))
            let app = NSRunningApplication(id, pid, url)
            NSRunningApplication.running.append(app)
            return MenuItemRef(bundleID: id, pid: pid, identifier: id, originalOwner: app)
        }
        let parent = try button("test.shared", pid: 720001, in: root)
        let helpers = root.appendingPathComponent("test.shared.app/Contents/Helpers", isDirectory: true)
        let helper = try button("test.shared.helper", pid: 720002, in: helpers)
        let missing = try button("test.no-switch", pid: 720003, in: root)
        let owner = ["bundle": ["_0": parent.bundleID]]
        let child = ["bundle": ["_0": helper.bundleID]]
        // A second helper's unresolved slot is independent evidence of a
        // shared owner even while the stored switch still looks singular.
        let second = try button("test.shared.extra", pid: 720004, in: helpers)
        do {
            // Even before this running helper appears in the menu, its
            // saved pin protects the shared parent in the organizer too.
            let store = SwitchStore([parent.bundleID])
            let app = AppController(defaults: defaults)
            app.pins = MenuBarPins(saved: [second.bundleID])
            app.nativeSession = NativeSession(journalURL: root.appendingPathComponent("pinned-helper/undo.json"),
                                              read: { store.data }, replace: store.replace)
            app.catalog = [parent]
            app.applyNativeSelection()
            let entry = app.organizerEntries().first { $0.id == parent.bundleID }
            precondition(app.managedHidden.isEmpty && entry?.movable == false && entry?.inDrawer == false)
            store.verify(hidden: [], writes: 0)
            NSRunningApplication.running.removeAll { $0.processIdentifier == second.pid }
            precondition(app.organizerEntries().first { $0.id == parent.bundleID }?.movable == true)
            NSRunningApplication.running.append(second.originalOwner!)
        }
        for (visible, membership) in [(parent, owner), (helper, child)] {
            let row: [Any] = [owner, ["location": owner, "menuItemLocations": [membership], "isAllowed": true]]
            let shared = try PropertyListSerialization.data(fromPropertyList: row, format: .binary, options: 0)
            let app = AppController(defaults: defaults)
            app.status = NSStatusItem()
            app.nativeSession = NativeSession(journalURL: root.appendingPathComponent("incomplete-helper/undo.json"),
                                              read: { shared }, replace: { _, _ in fatalError("Shared switch changed") })
            MenuAccess.visible = [visible]
            MenuAccess.slotOverride = [visible.pid: 1, second.pid: 1]
            app.start()
            for _ in 0..<3 { DispatchQueue.main.nextRead() }
            precondition(app.phase == .ready && app.awaitingButtons.contains(second.bundleID))
            precondition(app.managedHidden.isEmpty && app.organizerEntries().first?.movable == false)
            MenuAccess.visible = [visible, second]
            app.scanNewButtons(token: app.revision, generation: app.appListGeneration)
            precondition(app.managedHidden.isEmpty && app.awaitingButtons.isEmpty)
            app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            MenuAccess.visible = []
            MenuAccess.slotOverride = nil
        }
        let pair: [Any] = [owner, ["location": owner, "menuItemLocations": [owner, child], "isAllowed": true]]
        var data = try PropertyListSerialization.data(fromPropertyList: pair, format: .binary, options: 0)
        var writes = 0
        let controller = AppController(defaults: defaults)
        let journal = root.appendingPathComponent("shared-session/undo.json")
        controller.nativeSession = NativeSession(journalURL: journal, read: { data }, replace: { old, new in
            precondition(old == data && new != old)
            data = new
            writes += 1
        })
        controller.catalog = [parent, helper, missing]
        controller.applyNativeSelection()
        controller.showOrganizer()
        let window = controller.organizer!
        for selected in [true, false] {
            if !selected {
                controller.pins = MenuBarPins(saved: [parent.bundleID])
                controller.applyNativeSelection()
            }
            let hidden: Set<String> = selected ? [parent.bundleID, helper.bundleID] : []
            let pins = controller.pins.saved
            precondition(controller.managedHidden == hidden)
            precondition(window.entries.count == 3 && window.entries.allSatisfy { !$0.movable && $0.note != nil })
            precondition(Set(window.entries.filter(\.inDrawer).map(\.id)) == hidden)
            for row in window.entries { window.move(row.id, !row.inDrawer) }
            precondition(controller.pins.saved == pins && controller.managedHidden == hidden)
            precondition(writes == (selected ? 1 : 2))
        }
        precondition(!controller.nativeSession.active)
    }
}
