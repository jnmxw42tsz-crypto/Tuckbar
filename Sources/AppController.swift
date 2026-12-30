import AppKit
import ApplicationServices
import ServiceManagement

extension MenuItemRef: OwnerExtra {}

extension BarMode {
    @MainActor static var currentMajorVersion: Int {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    }

    @MainActor static var current: Self {
        select(majorVersion: currentMajorVersion, hostSupported: TBMenuVisibility.supported)
    }
}

@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private static let nativeModeKey = "Tuckbar.NativeHidingEnabled"
    private enum Phase {
        case starting, waitingForTray, permission, filtering, ready, opening, temporary, returning
        case clock, paused, failed, unsupported, exiting
    }

    private let defaults: UserDefaults
    private let mode: BarMode
    private var classic: ClassicBar?
    private var classicRow: [MenuItemRef] = []
    private var pins: MenuBarPins
    private var missingPins: [pid_t: String] = [:]
    private let visibility = Visibility()
    /// The native path is opt-in. It edits only the single Control Center
    /// switch value after the user has chosen that exact file.
    private lazy var nativeAccess = NativeSwitchAccess(defaults: defaults)
    private lazy var nativeSession: NativeSession = {
        let access = nativeAccess
        return NativeSession(
            defaults: defaults,
            read: { try access.read() },
            replace: { old, new in
                do {
                    try access.replace(old, with: new)
                } catch let error as NativeSwitchAccess.AccessError where error.guaranteesNoWrite {
                    // A failed preflight never reached preferences. Release
                    // the staged record without losing any earlier claims.
                    throw NativeSession.Error.conflict
                }
            }
        )
    }()
    private let drawer = Drawer()
    private var status: NSStatusItem!
    private weak var attachedButton: AnyObject?
    private lazy var badges = BadgeCenter(status: status, drawer: drawer)
    private lazy var artwork = LiveArtworkCenter(drawer: drawer, defaults: defaults)
    private var phase: Phase = .starting
    // A permission prompt temporarily replaces the paused page. Restoring
    // access or changing the hiding backend is not a request to resume.
    private var pausedByUser = false
    private var revision = 0
    private var catalog: [MenuItemRef] = []
    private var awaitingButtons = Set<String>()
    private var extras: [MenuItemRef] = []
    private var tuckedExtras: [MenuItemRef] = []
    private var clocks: [CGRect] = []
    private var buttons: [CGRect] = []
    private var clockMonitor: Any?
    private var clockReturn: DispatchWorkItem?
    private var rescan: DispatchWorkItem?
    private var permissionCheck: Timer?
    private var trayChecksRemaining = 0
    private var missedTrayCheck = false
    private var activationWatchdog: DispatchWorkItem?
    private var activationTicket: Progress?
    private var temporaryOwner: MenuItemRef?
    private var temporaryFrames: [CGRect] = []
    private var temporaryMonitor: Any?
    private var checkingTemporaryMembership = false
    private var hint: MenuHint?
    private var refreshNeeded = false
    private var appListGeneration = 0
    private var workspaceObservation: NSKeyValueObservation?
    private var lastHost: pid_t?
    private var followUp: DispatchWorkItem?
    private var followUpDeadline: TimeInterval = 0
    private var startupCheckDeadline: TimeInterval = 0
    private var recentOwners = Set<pid_t>()
    private var probes = PendingMenuProbes()
    private var placeholderRecovery = PlaceholderRecovery()
    private var hiddenSweep = MenuOwnerSweep()
    private var hiddenGroups = HiddenMenuGroups<MenuItemRef>()
    private var visibleSweep = MenuOwnerSweep()
    private var checkingSiblings = false
    private var siblingCheckDue = false
    private var clockClick = 0
    private var refreshInFlight = false
    private var openAfterDiscovery = false
    private var confirmation = BarInventory<MenuItemRef>.Confirmations()
    private var scanRetries = 0
    private var nativeHintText: String?
    private var organizer: IconOrganizer?
    private var pausedRead = 0
    private var pausedReading = false
    private var pausedCursor = 0
    // Only verified read-only meters belong here. They must never enter
    // the app catalog used for hiding, badges, or drawer actions.
    private var organizerMeters: [pid_t: MenuItemRef] = [:]
    private var meterOwners: [pid_t: NSRunningApplication] = [:]
    // A lookup gap outlasting the confirmation timer must not leave a
    // stale row or require a new workspace event to recover. Keep only
    // the launch identity, never a button, until confirmed or terminated.
    private var missingMeterOwners: [pid_t: NSRunningApplication] = [:]
    private var meterRead = 0
    private var readingMeters = false
    private var pendingMeterLaunches: Set<pid_t> = []
    private var meterRetry: DispatchWorkItem?
    private var missingMeterTicks = 0
    private var nativeTemporaryID: String?
    private var nativePeers: [NSRunningApplication]?
    private var nativeRecoveryBlocked = false
    private var requestingNativeAccess = false
    private var showingOptions = false
    private lazy var rowShortcut = RowShortcut(defaults: defaults) { [weak self] in
        self?.invokeTray(options: false)
    }
    private lazy var barChanges = BarChanges(
        onChange: { [weak self] in self?.queueRefresh() },
        onPoll: { [weak self] in self?.checkHiddenSiblings() }
    )

    private lazy var setup = SetupWindow(
        onCancel: { [weak self] in self?.cancelSetup() },
        onAuthorize: { [weak self] in self?.requestPermission() },
        onRetry: { [weak self] in self?.start() },
        onQuit: { [weak self] in self?.quit() },
        onOverview: { [weak self] in self?.performOverviewAction($0) }
    )

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mode = .current
        pins = MenuBarPins(saved: defaults.stringArray(forKey: MenuBarPins.key) ?? [])
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installButton()
        let workspace = NSWorkspace.shared.notificationCenter
        // Accessory apps do not always post the normal application launch notifications.
        workspaceObservation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { self?.appsChanged() }
        }
        workspace.addObserver(self, selector: #selector(appActivated),
                              name: NSWorkspace.didActivateApplicationNotification, object: nil)
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(layoutChanged), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(layoutChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        permissionCheck = Timer.scheduledTimer(timeInterval: 1.5, target: self, selector: #selector(checkPermission),
                                                userInfo: nil, repeats: true)
        permissionCheck?.tolerance = 0.3
        start()
        if mode != .unavailable { rowShortcut.restore() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showOverview()
        // We handled the request, including bringing a minimized panel back.
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        transition(to: .exiting)
        rowShortcut.stop()
        stopTracking()
        visibility.restore()
        restoreNative(bestEffort: true)
        rescan?.cancel()
        meterRetry?.cancel()
        barChanges.stop()
        workspaceObservation?.invalidate()
        permissionCheck?.invalidate()
        organizer?.close()
        drawer.close()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    // Keep the same item: the badge renderer and the classic divider hold
    // references to it. Do not reset a position the user chose by dragging.
    private func ensureButtonVisible() {
        guard phase != .exiting, let status else { return }
        if !status.isVisible { status.isVisible = true }
        guard let button = status.button else { return }
        missedTrayCheck = false
        let replaced = attachedButton !== button
        let detached = button.target !== self || button.action != #selector(statusClicked)
        guard replaced || detached || !button.isEnabled || button.image == nil else { return }
        attachedButton = button
        button.isEnabled = true
        button.setAccessibilityIdentifier("TuckbarButton")
        button.target = self
        button.action = #selector(statusClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        if replaced || button.image == nil {
            badges.restoreButton()
            updateButtonHelp()
        }
    }

    private func installButton() {
        let key = "NSStatusItem Preferred Position Tuckbar"
        if defaults.object(forKey: key) == nil { defaults.set(1, forKey: key) }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.autosaveName = "Tuckbar"
        ensureButtonVisible()
        if mode == .classic || mode == .mirror {
            classic = ClassicBar(mode: mode, tray: status, defaults: defaults, canUpdate: { [weak self] in
                guard let self else { return false }
                return (self.phase == .starting || self.phase == .ready) && !self.drawer.isVisible
            }, publish: { [weak self] catalog, row in
                guard let self, self.phase == .starting || self.phase == .ready else { return }
                self.catalog = catalog
                self.classicRow = row
                ItemPresentation.prime(catalog)
                guard self.classic?.isDrawerSafe == true else {
                    // A preliminary scan cannot drive badges or open the
                    // drawer. Either would change or freeze slot geometry.
                    self.phase = .starting
                    self.updateOverview()
                    return
                }
                self.phase = .ready
                self.watchHiddenItems()
                self.openPendingDrawer()
            }, lostAccess: { [weak self] in self?.setUpAccess() })
        }
        drawer.didClose = { [weak self] in
            self?.status.button?.highlight(false)
            self?.artwork.close()
            self?.classic?.drawerClosed()
            if self?.refreshNeeded == true { self?.scheduleRefresh() }
            if self?.siblingCheckDue == true { self?.checkHiddenSiblings() }
        }
    }

    // Invalidate all pending scans, click waits and menu continuations together.
    @discardableResult
    private func transition(to newPhase: Phase) -> Int {
        revision += 1
        phase = newPhase
        if newPhase != .temporary {
            temporaryOwner = nil
            nativePeers = nil
            temporaryFrames = []
            checkingTemporaryMembership = false
            if let temporaryMonitor { NSEvent.removeMonitor(temporaryMonitor) }
            temporaryMonitor = nil
        }
        if newPhase == .clock {
            missingPins.removeAll()
            hiddenGroups = HiddenMenuGroups()
        }
        activationWatchdog?.cancel()
        activationWatchdog = nil
        activationTicket?.cancel()
        activationTicket = nil
        hint?.close()
        hint = nil
        clockReturn?.cancel()
        clockReturn = nil
        if newPhase != .clock, let clockMonitor {
            NSEvent.removeMonitor(clockMonitor)
            self.clockMonitor = nil
        }
        return revision
    }

    private func setUpAccess() {
        openAfterDiscovery = false
        transition(to: .permission)
        organizer?.close()
        meterOwners.removeAll()
        missingMeterOwners.removeAll()
        missingMeterTicks = 0
        pendingMeterLaunches.removeAll()
        organizerMeters.removeAll()
        meterRetry?.cancel()
        meterRetry = nil
        meterRead += 1
        stopTracking()
        barChanges.stop()
        drawer.close()
        visibility.restore()
        restoreNative(bestEffort: true)
        setup.present(.permission)
    }

    private func requestPermission() {
        if AXIsProcessTrusted() { start(); return }
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func checkPermission() {
        guard phase != .exiting else { return }
        ensureButtonVisible()
        if phase == .waitingForTray {
            if status.button != nil {
                start()
            } else if trayChecksRemaining > 0 && !NSScreen.screens.isEmpty {
                trayChecksRemaining -= 1
                if trayChecksRemaining == 0 { showTrayRetry() }
            }
            return
        }
        guard phase != .unsupported else { return }
        if AXIsProcessTrusted() {
            if phase == .permission {
                start()
            } else if status.button == nil, phase != .paused, phase != .failed {
                // A brief reload should leave the bar alone. If there is
                // still no entry on the next poll, release our own claims
                // and wait for the same item to become usable again.
                if missedTrayCheck { start() }
                else { missedTrayCheck = true }
            } else if mode == .hosted, phase == .ready, refreshNeeded, !drawer.isVisible {
                // A selection may have finished during a short tray reload.
                // Resume only once the button can be used again.
                scheduleRefresh()
            }
            checkForLateMeter()
        } else if phase != .permission {
            setUpAccess()
        }
    }

    private func showTrayRetry() {
        trayChecksRemaining = 0
        setup.present(.failure(L(
            "Waiting for macOS to create the Tuckbar button. Your icons will stay visible until the button is ready.",
            "正在等待 macOS 创建托盘按钮。按钮就绪前，Tuckbar 会让图标留在顶栏。"
        )))
    }

    private func start() {
        guard phase != .exiting else { return }
        drawer.close()
        visibility.restore()
        // Recovery must check the OS before touching the lazy session, even
        // if a previous version left a journal or native mode was disabled.
        guard restoreNative(bestEffort: true) else {
            enterRecovery()
            return
        }
        nativeRecoveryBlocked = false
        tuckedExtras = []
        guard mode != .unavailable, mode == .hosted || classic != nil else {
            transition(to: .unsupported)
            barChanges.stop()
            setup.present(.unsupported)
            return
        }
        // Do not start hiding before the user has a way to reach the row.
        // A delayed AppKit button is independent of OS compatibility.
        ensureButtonVisible()
        if pausedByUser {
            guard AXIsProcessTrusted() else { setUpAccess(); return }
            if phase != .paused {
                transition(to: .paused)
                setup.dismiss()
            }
            updateButtonHelp()
            updateOrganizer()
            updateOverview()
            return
        }
        guard status.button != nil else {
            transition(to: .waitingForTray)
            stopTracking()
            barChanges.stop()
            setup.dismiss()
            trayChecksRemaining = 2
            return
        }
        guard AXIsProcessTrusted() else { setUpAccess(); return }
        setup.dismiss()
        recentOwners = currentOwners()
        if let classic {
            startClassic(classic)
            return
        }
        // Forget launch timers, but keep moves made while paused. The next
        // scan may be the only way to find a previously unpinned extra.
        probes.retain([])
        barChanges.start()
        readBar()
    }

    private func startClassic(_ classic: ClassicBar) {
        transition(to: .starting)
        classicRow.removeAll()
        badges.stop()
        artwork.stop()
        classic.start(pins: pins)
        updateOverview()
    }

    private func readBar(attempt: Int = 0, confirming: BarInventory<MenuItemRef>.Confirmations = [:]) {
        if attempt == 0 {
            missingPins.removeAll()
            hiddenGroups = HiddenMenuGroups()
            probes.notePins(pins)
            placeholderRecovery.begin(recentOwners)
        }
        let token = transition(to: .starting)
        updateOverview()
        let generation = appListGeneration
        // Wait for MenuBarAgent to lay out items after lifting a filter.
        let delay = [0.18, 0.28, 0.55, 0.8][attempt]
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.revision == token else { return }
            guard AXIsProcessTrusted() else { self.setUpAccess(); return }
            self.readReleasedBar(confirming: confirming) { [weak self] snapshot, deferred in
                guard let self, self.revision == token else { return }
                if !AXIsProcessTrusted() { self.setUpAccess(); return }
                let updates = self.selectionUpdate(snapshot.inventory, previous: self.activeCatalog,
                                                   deferred: deferred, confirming: confirming)
                let empty = snapshot.inventory.items.isEmpty
                let transient = self.appListGeneration != generation || !snapshot.inventory.live ||
                    !updates.confirm.isEmpty || empty
                // Short first reads can miss an owner which is still drawing
                // several icons. Retain its good entries through the retries.
                if (transient && attempt < 3) || (updates.unresolved && attempt < 2) {
                    if !updates.items.isEmpty { self.catalog = updates.items }
                    self.readBar(attempt: attempt + 1, confirming: updates.confirm)
                    return
                }
                self.lastHost = self.menuHost
                self.refreshNeeded = self.appListGeneration != generation || !self.probes.pendingPins.isEmpty
                self.confirmation = updates.confirm
                self.scanRetries = 0
                self.catalog = updates.items
                ItemPresentation.prime(self.catalog)
                if snapshot.inventory.live { self.extras = snapshot.system }
                self.clocks = snapshot.clocks
                if !snapshot.buttons.isEmpty { self.buttons = snapshot.buttons }
                self.applySelection()
                // A button can become usable without changing its host
                // group. Give an incomplete startup one later pass.
                self.startupCheckDeadline = self.awaitingButtons.isEmpty ? 0 : ProcessInfo.processInfo.systemUptime + 8
                self.scheduleFollowUp()
            }
        }
    }

    // A restored button or newly granted access can precede the timer.
    // An explicit open should not get stuck on the obsolete prompt.
    private var promptResolved: Bool {
        (phase == .waitingForTray && status.button != nil) || (phase == .permission && AXIsProcessTrusted())
    }

    @objc private func showOverview() {
        // Reopening from Finder must not dismiss the pending action or
        // put the overview on top of a file picker or recovery alert.
        guard phase != .exiting, !requestingNativeAccess, NSApp.modalWindow == nil else { return }
        clockClick &+= 1
        openAfterDiscovery = false
        ensureButtonVisible()
        if setup.isVisible && !promptResolved {
            updateOverview()
            setup.bringForward()
            return
        }
        if phase == .waitingForTray && status.button == nil { showTrayRetry(); return }
        if phase == .permission || phase == .failed || phase == .unsupported || phase == .waitingForTray {
            start()
            if phase == .waitingForTray { showTrayRetry(); return }
            if setup.isVisible { return }
        }
        drawer.close()
        if phase == .opening { finishDirectPress() }
        if phase == .temporary { endTemporaryIcon() }
        if setup.isVisible { setup.bringForward(); return }
        guard AXIsProcessTrusted() else { setUpAccess(); return }
        setup.present(.overview(overviewState()))
    }

    private func overviewState() -> OverviewState {
        let stage: OverviewState.Phase
        switch phase {
        case .paused: stage = nativeRecoveryBlocked ? .recovery : .paused
        case .starting, .filtering, .returning: stage = .discovering
        default: stage = .ready
        }
        let entries = stage == .ready ? chosenItems : []
        let icons = entries.isEmpty ? [] : ItemPresentation.row(entries + rowExtras).map(\.icon)
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.surteesstudios.Bartender").isEmpty
        return OverviewState(phase: stage, icons: icons, bartenderRunning: running,
                             note: stage == .discovering ? nil : compatibilityNote)
    }

    private func updateOverview() {
        guard setup.isOverview, setup.isVisible, phase != .exiting else { return }
        setup.updateOverview(overviewState())
    }

    private func performOverviewAction(_ action: OverviewAction) {
        guard phase != .exiting, setup.isVisible, setup.isOverview, !NSScreen.screens.isEmpty else { return }
        guard AXIsProcessTrusted() || (action == .resume && pausedByUser) else { setUpAccess(); return }
        ensureButtonVisible()
        // A callback from a previous page must not pause an already running
        // session, or turn an ordinary resume into native switch recovery.
        let state = overviewState()
        guard state.accepts(action) else { updateOverview(); return }
        setup.dismiss()
        switch action {
        case .openRow: requestRow(toggle: false)
        case .options: showOptions()
        case .organize: showOrganizer()
        case .resume:
            openAfterDiscovery = true
            togglePause()
        }
    }

    private var compatibilityNote: String? {
        if let nativeHintText { return nativeHintText }
        if nativeModeEnabled && phase != .paused {
            return L("Using macOS app switches. Apps without an available switch stay in the menu bar.",
                     "正在使用 macOS 的逐应用开关。没有可用开关的应用会留在顶栏。")
        }
        guard let classic else { return nil }
        if mode == .mirror {
            return L("This system supports the second row only. Original icons stay in the menu bar.",
                     "当前系统仅提供第二排，原图标保留在菜单栏中。")
        }
        if classic.isAdjusting {
            return L("⌘-drag the divider past the icons to hide. Keep Tuckbar, pinned apps and meters on its right. Choose Resume Hiding.",
                     "按住 ⌘，将竖线拖到要收起的图标右侧。让 Tuckbar、保留的应用和实时读数都在竖线右侧，然后选择“恢复隐藏”。")
        }
        if phase == .paused { return nil }
        switch classic.placement {
        case .verified:
            return L("Hidden by Tuckbar · \(classic.foldedCount). Icons to the right of the divider stay in the menu bar.",
                     "Tuckbar 已收起 \(classic.foldedCount) 个图标。分隔线右侧的图标留在顶栏。")
        case .overflow:
            return L("These buttons were already outside the visible menu bar. No divider was needed.",
                     "这些按钮原本就超出了顶栏的显示范围，无需分隔线即可在第二排使用。")
        case .checking:
            return L("Tuckbar is checking which icons can move together.", "正在确认哪些图标可以一起收起。")
        case .empty, .mirror: return nil
        case .incomplete, .unavailable:
            return L("macOS hasn’t reported a complete layout. Tuckbar will check again automatically.",
                     "系统尚未提供完整的菜单栏布局，Tuckbar 会自动重试。")
        case .misplaced, .blocked, .unverified:
            return L("Tuckbar couldn’t confirm a safe section to hide. Right-click Tuckbar and choose Place Divider Automatically to retry, or Adjust Divider to set the boundary.",
                     "暂时无法确认可收起的范围。右击 Tuckbar，选择“自动放置分隔线”重试，也可以选择“调整分隔线”指定范围。")
        }
    }

    private func placementLabel(_ classic: ClassicBar) -> String {
        if phase == .paused { return L("Grouping paused", "已暂停收起图标") }
        switch classic.placement {
        case .checking: return L("Checking the menu bar…", "正在检查菜单栏…")
        case .empty: return L("No eligible icons", "暂无可收起的图标")
        case .overflow: return L("Already outside the bar · \(classic.parkedCount)", "顶栏已溢出 \(classic.parkedCount) 个图标")
        case .incomplete: return L("Waiting for app buttons", "正在等待应用返回按钮")
        case .unavailable: return L("Menu bar layout unavailable", "暂时无法读取顶栏布局")
        case .blocked: return L("No safe section to hide", "暂无可安全收起的连续图标")
        case .misplaced: return L("Divider position not confirmed", "未能确认分隔线位置")
        case .unverified: return L("Hiding not confirmed · Icons restored", "未能确认收起效果，已恢复顶栏")
        case .verified:
            return L("Hidden · \(classic.foldedCount)   Overflow · \(classic.parkedCount)",
                     "已收起 \(classic.foldedCount) 个 · 另有 \(classic.parkedCount) 个溢出")
        case .mirror: return L("Second row · Originals visible", "第二排 · 原图标仍在顶栏")
        }
    }

    @objc private func copyPlacementStatus() {
        guard let classic, mode == .classic else { return }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let summary = phase == .paused ? "placement=paused" : classic.diagnostic
        let line = "Tuckbar \(version) macOS=\(os.majorVersion).\(os.minorVersion).\(os.patchVersion) \(summary)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(line, forType: .string)
    }

    private func cancelSetup() {
        guard phase != .exiting else { return }
        if phase == .permission, AXIsProcessTrusted() { start(); return }
        if phase == .waitingForTray { openAfterDiscovery = false }
        // Closing a setup prompt must leave the sole menu bar entry alive.
        // The permission timer continues to pick up a grant made later.
        if setup.isVisible { setup.dismiss() }
        ensureButtonVisible()
    }

    private func showFailure() {
        openAfterDiscovery = false
        transition(to: .failed)
        stopTracking()
        barChanges.stop()
        drawer.close()
        visibility.restore()
        guard restoreNative(bestEffort: true) else { enterRecovery(); return }
        setup.present(.failure(L(
            "macOS couldn't update the menu bar. All items have been released. Try again or quit Tuckbar.",
            "macOS 未能更新菜单栏，已恢复显示所有项目。请重试或退出 Tuckbar。"
        )))
    }

    // Keep native exceptions in discovery so unpinning needs no new launch.
    // Only the hidden subset participates in the drawer and badge tracking.
    private var activeCatalog: [MenuItemRef] {
        catalog.filter { !BarPolicy.nativeMeter($0.bundleID) && currentOwner(of: $0) }
    }

    private func currentOwner(of item: MenuItemRef) -> Bool {
        if let origin = item.classic { return origin.isCurrent(pid: item.pid, id: item.bundleID) }
        guard let app = NSRunningApplication(processIdentifier: item.pid), !app.isTerminated,
              app.bundleIdentifier == item.bundleID else { return false }
        guard let original = item.originalOwner else { return false }
        return !original.isTerminated && app.isEqual(original)
    }

    // A completed read may predate a relaunch. Its slot counts can still
    // signal incomplete discovery, but old handles cannot satisfy new probes.
    private func currentInventory(_ inventory: BarInventory<MenuItemRef>) -> BarInventory<MenuItemRef> {
        BarInventory(items: inventory.items.filter(currentOwner), slots: inventory.slots, live: inventory.live)
    }

    // Only a committed filter explains missing slots. A cached group from
    // an earlier retry, a paused organizer or a deferred owner read cannot.
    private func selectionUpdate(_ inventory: BarInventory<MenuItemRef>, previous: [MenuItemRef],
                                 deferred: Set<String>, retaining: Set<String> = [],
                                 confirming: BarInventory<MenuItemRef>.Confirmations) -> BarInventory<MenuItemRef>.Update {
        let hidden = managedHidden
        let update = inventory.updating(previous, hidden: hidden, retaining: retaining.union(deferred),
                                        confirming: confirming) { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
        awaitingButtons = update.incompleteBundles.union(deferred.subtracting(hidden))
        return update
    }

    // A hidden custom Control Center group loses its click target. Keep the
    // raw snapshot for visibility checks, including the first layout pass.
    // The overview and drawer must offer the same usable system controls.
    private var rowExtras: [MenuItemRef] {
        tuckedExtras.filter { !ItemPresentation.isCustomGroup($0) }
    }

    private var chosenItems: [MenuItemRef] {
        if classic != nil {
            return classicRow.filter {
                !pins.keepsVisible($0.bundleID) && $0.classic?.isCurrent(pid: $0.pid, id: $0.bundleID) == true
            }
        }
        // Discovery can finish one owner while another is still retrying.
        // Keep the drawer, overview and badges on the committed selection
        // until the new filter (or a native switch change) succeeds.
        let hidden = managedHidden
        return activeCatalog.filter { hidden.contains($0.bundleID) }
    }

    private func watchHiddenItems() {
        updateOrganizer()
        updateRowTracking()
    }

    private func updateRowTracking() {
        updateOverview()
        let items = chosenItems
        badges.watch(items)
        artwork.watch(items)
        updateButtonHelp(items: items)
    }

    private func updateButtonHelp(items current: [MenuItemRef]? = nil) {
        guard badges.values.isEmpty, let button = status?.button else { return }
        if let nativeHintText {
            button.toolTip = nativeHintText
            return
        }
        if phase == .paused {
            button.toolTip = L("Tuckbar · All items visible", "Tuckbar · 已显示所有项目")
            return
        }
        guard phase == .ready else {
            button.toolTip = L("Tuckbar · Click for overview", "Tuckbar · 点击查看概览")
            return
        }
        let items = current ?? chosenItems
        if mode == .classic, items.isEmpty, let classic, classic.placement != .empty {
            button.toolTip = "Tuckbar · " + placementLabel(classic)
        } else if !items.isEmpty {
            button.toolTip = L("Tuckbar · Click for hidden items", "Tuckbar · 点击展开隐藏的项目")
        } else if !activeCatalog.isEmpty {
            button.toolTip = L("Tuckbar · Click to organize icons", "Tuckbar · 点击整理图标")
        } else if pins.identifiers.isEmpty {
            button.toolTip = L("Tuckbar · Click for overview", "Tuckbar · 点击查看概览")
        } else {
            button.toolTip = L("Tuckbar · Click for options", "Tuckbar · 点击打开选项")
        }
    }

    private func stopTracking(keepDivider: Bool = false) {
        classic?.stop(keepDivider: keepDivider)
        classicRow.removeAll()
        tuckedExtras = []
        followUp?.cancel()
        followUp = nil
        followUpDeadline = 0
        startupCheckDeadline = 0
        probes.retain([])
        missingPins.removeAll()
        siblingCheckDue = false
        confirmation.removeAll()
        hiddenSweep = MenuOwnerSweep()
        hiddenGroups = HiddenMenuGroups()
        visibleSweep = MenuOwnerSweep()
        badges.stop()
        artwork.stop()
    }

    private var concealedBundles: Set<String> {
        // This request may include owners still visible in the menu bar.
        var ids = Set(activeCatalog.map(\.bundleID)).filter {
            !pins.keepsVisible($0) && !awaitingButtons.contains($0)
        }
        // An existing Bartender installation can contribute its own dividers.
        // They return automatically when this temporary filter is released.
        if !ids.isEmpty { ids.insert("com.surteesstudios.Bartender") }
        return ids
    }

    private func applySelection() {
        guard phase != .exiting, !nativeRecoveryBlocked else { return }
        guard AXIsProcessTrusted() else { setUpAccess(); return }
        if let status, status.button == nil {
            if phase == .ready, !managedHidden.isEmpty {
                // Keep the existing filter through the same grace period
                // as the permission timer. Never acquire a new one here.
                refreshNeeded = true
            } else {
                start()
            }
            return
        }
        if nativeModeEnabled {
            applyNativeSelection()
            return
        }
        let token = transition(to: .filtering)
        let bundles = concealedBundles
        visibility.apply(bundles, keeping: pins) { [weak self] success in
            guard let self, self.revision == token else { return }
            guard AXIsProcessTrusted() else { self.setUpAccess(); return }
            guard success else { self.showFailure(); return }
            self.phase = .ready
            if self.visibility.isFiltering {
                self.installClockMonitor()
                self.tuckedExtras = self.extras
                self.refreshGeometry(token: token)
            } else {
                self.tuckedExtras = []
            }
            self.watchHiddenItems()
            if self.refreshNeeded { self.scheduleRefresh() }
            self.openPendingDrawer()
        }
    }

    private var nativeModeEnabled: Bool {
        mode == .hosted && defaults.bool(forKey: Self.nativeModeKey)
    }

    private var managedHidden: Set<String> {
        nativeModeEnabled ? nativeSession.hidden : visibility.hidden
    }

    private var temporaryBundle: String? {
        nativeModeEnabled ? nativeTemporaryID : visibility.temporaryBundle
    }

    // The native bar is made up of independently owned switches. A refresh
    // can discover a new app without releasing a single existing switch.
    private func applyNativeSelection() {
        guard nativeModeEnabled, !nativeRecoveryBlocked else { return }
        transition(to: .filtering)
        tuckedExtras = []
        nativeTemporaryID = nil
        let selection = NativeSelection(items: activeCatalog, pins: pins, awaitingButtons: awaitingButtons)
        do {
            try nativeSession.apply(selection.desired, owners: selection.owners)
            nativeHintText = nil
        } catch {
            if nativeSession.recoveryPending {
                enterRecovery()
                return
            }
            // This failure happened before a write. Leave earlier verified
            // claims alone and never fall through to a whole-bar assertion.
            nativeHintText = L("Couldn’t update macOS app switches. Right-click Tuckbar to retry access.",
                               "未能更新 macOS 菜单栏开关。请右击 Tuckbar，重新选择控制中心偏好设置。")
            refreshNeeded = false
        }
        phase = .ready
        watchHiddenItems()
        if refreshNeeded { scheduleRefresh() }
        openPendingDrawer()
    }

    // Stop acquiring switches while a previous write is uncertain. The
    // journal stays intact. Only an explicit retry, reauthorization, pause
    // or a later launch can run recovery.
    private func enterRecovery() {
        openAfterDiscovery = false
        transition(to: .paused)
        stopTracking()
        barChanges.stop()
        drawer.close()
        visibility.restore()
        nativeTemporaryID = nil
        nativeRecoveryBlocked = true
        setup.dismiss()
        nativeHintText = L("Some menu bar switches still need recovery. Right-click Tuckbar to retry or choose the preferences file again.",
                           "部分菜单栏开关仍待恢复。请右击 Tuckbar 重试，或重新选择控制中心偏好设置文件。")
        status.button?.toolTip = nativeHintText
        organizer?.close()
    }

    @discardableResult
    private func restoreNative(bestEffort: Bool) -> Bool {
        // Only macOS 27 has a verified switch format. On other systems leave
        // the journal and Control Center untouched, including on pause/quit.
        // A missing host on 27 still permits restoring previously owned rows.
        guard BarMode.currentMajorVersion == 27 else { return true }
        nativeTemporaryID = nil
        do {
            if nativeSession.active { try nativeSession.restore() }
            nativeHintText = nil
            nativeRecoveryBlocked = false
            return true
        } catch {
            if mode == .mirror {
                // This mode cannot acquire switches or offer reauthorization.
                // Keep the second row usable and preserve the recovery record.
                nativeHintText = L("Mirror mode is active. Some previous menu bar switches could not be restored. Check them in System Settings.",
                                   "已启用镜像模式。部分旧的菜单栏开关未能恢复，请在系统设置中检查。")
                return true
            }
            nativeHintText = L("Some native menu bar switches still need recovery. Your previous choices are saved.",
                               "部分 macOS 菜单栏开关仍待恢复。已保留恢复记录。")
            if !bestEffort { showNativeFailure() }
            return false
        }
    }

    private func showNativeFailure() {
        let alert = NSAlert()
        alert.messageText = L("Couldn’t restore macOS native hiding", "无法恢复 macOS 原生隐藏")
        alert.informativeText = nativeHintText ?? L("The affected app buttons were left visible where possible.",
                                                     "已尽可能让受影响的应用按钮保持显示。")
        alert.addButton(withTitle: L("OK", "好"))
        alert.runModal()
    }

    private func missingSlots(_ verified: [pid_t: String], slots: [pid_t: Int], live: Bool) -> [pid_t: String] {
        guard !verified.isEmpty, live, lastHost != nil, menuHost == lastHost else { return [:] }
        var running: [pid_t: String] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            running[app.processIdentifier] = app.bundleIdentifier
        }
        return pins.missingSlots(for: verified, running: running, slots: slots, live: live)
    }

    private func refreshGeometry(token: Int, verifying missing: [pid_t: String] = [:]) {
        guard !nativeModeEnabled else { return }
        let controls = extras
        let generation = appListGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.revision == token else { return }
            guard AXIsProcessTrusted() else { self.setUpAccess(); return }
            MenuAccess.read({
                MenuItems.withSnapshot {
                    // Reuse the geometry snapshot for a second independent
                    // host reading. Neither lookup makes another AX request.
                    let live = !missing.isEmpty && MenuItems.hasLiveBar()
                    let slots = live ? MenuItems.slotCounts() : [:]
                    return (MenuItems.ownButtonFrames(), MenuItems.clockFrames(), MenuItems.hitTestableSystemIDs(controls),
                            live, slots)
                }
            }) { [weak self] frames, clockFrames, visible, live, slots in
                guard let self, self.revision == token else { return }
                guard AXIsProcessTrusted() else { self.setUpAccess(); return }
                self.buttons = frames
                self.clocks = clockFrames
                self.tuckedExtras = controls.filter { !visible.contains($0.bundleID) }
                if !missing.isEmpty, self.appListGeneration == generation {
                    self.missingPins = self.missingSlots(missing, slots: slots, live: live)
                }
                self.updateOrganizer()
                self.updateOverview()
            }
        }
    }

    @objc private func statusClicked() {
        let event = NSApp.currentEvent
        let options = event?.type == .rightMouseUp ||
            event?.modifierFlags.intersection([.control, .option]).isEmpty == false
        invokeTray(options: options)
    }

    // The shortcut itself includes Control and Option. Only a click should
    // interpret those modifiers as a request for the options menu.
    private func invokeTray(options: Bool) {
        guard phase != .exiting, drawer.usesInteractiveEvents, !requestingNativeAccess,
              !showingOptions, NSApp.modalWindow == nil else { return }
        clockClick &+= 1
        ensureButtonVisible()
        if !options, phase == .waitingForTray, status.button == nil {
            // Keep the retry prompt available during a long gap. The
            // shortcut still cancels a request made before it appeared.
            requestRow(toggle: true)
            if setup.isVisible { setup.bringForward() }
            return
        }
        if setup.isVisible {
            guard setup.isOverview || (!options && promptResolved) else { setup.bringForward(); return }
            setup.dismiss()
        }
        if options {
            showOptions()
            return
        }
        requestRow(toggle: true)
    }

    private func requestRow(toggle: Bool) {
        guard phase != .exiting else { return }
        if drawer.isVisible {
            if toggle { drawer.close() }
            return
        }
        if phase == .waitingForTray, status.button == nil {
            // The shortcut still works without a button. Keep the last
            // intent without restarting the tray recovery countdown.
            openAfterDiscovery = toggle ? !openAfterDiscovery : true
            return
        }
        if phase == .permission || phase == .failed || phase == .unsupported || phase == .waitingForTray {
            let requested = toggle ? !openAfterDiscovery : true
            start()
            if phase == .starting || phase == .filtering || phase == .waitingForTray {
                openAfterDiscovery = requested
            }
            return
        }
        guard AXIsProcessTrusted() else { setUpAccess(); return }
        if phase == .paused { showOptions(); return }
        if phase == .temporary {
            openAfterDiscovery = true
            endTemporaryIcon()
            return
        }
        if phase == .returning {
            // A slow return can outlast the user's original request. A
            // second tray click or shortcut cancels just the queued row.
            openAfterDiscovery = toggle ? !openAfterDiscovery : true
            if openAfterDiscovery {
                showHint { $0.showReturnPending(below: $1) }
            } else {
                hint?.close()
                hint = nil
            }
            return
        }
        if phase == .opening { finishDirectPress() }
        if phase == .clock {
            // An empty filter can finish synchronously.
            openAfterDiscovery = true
            applySelection()
            return
        }
        if phase == .starting || phase == .filtering || classic?.isDrawerSafe == false {
            openAfterDiscovery = toggle ? !openAfterDiscovery : true
            return
        }
        guard phase == .ready else { return }
        if !toggle && chosenItems.isEmpty { showOptions(); return }
        showDrawer()
    }

    /// Never start a click while the host is still committing a new filter.
    /// This runs in both the initial grouping and the incremental scan path.
    private func openPendingDrawer() {
        guard openAfterDiscovery, phase == .ready, classic?.isDrawerSafe != false else { return }
        openAfterDiscovery = false
        showDrawer()
    }

    private func showDrawer() {
        hint?.close()
        hint = nil
        let entries = chosenItems
        guard !entries.isEmpty else {
            if nativeHintText != nil { showOptions() }
            else if !activeCatalog.isEmpty { showOrganizer() }
            else if pins.identifiers.isEmpty { showOverview() }
            else { showOptions() }
            return
        }
        guard let anchor = BarAnchor.current(button: status.button, hostFrames: buttons) else { return }
        status.button?.highlight(true)
        let reveal: ((MenuItemRef) -> Void)?
        if mode == .hosted {
            reveal = { [weak self] item in self?.revealOriginal(item) }
        } else {
            reveal = nil
        }
        drawer.show(ItemPresentation.row(entries + rowExtras), below: anchor, open: { [weak self] item, secondary in
            self?.activate(item, secondary: secondary)
        }, options: { [weak self] sender in self?.showOptions(from: sender) }, reveal: reveal)
        drawer.updateBadges(badges.values)
        artwork.open(entries)
    }

    @objc private func showOrganizer() {
        guard AXIsProcessTrusted(), !nativeRecoveryBlocked, phase != .exiting else { return }
        clockClick &+= 1
        drawer.close()
        if phase == .temporary { endTemporaryIcon() }
        if phase == .opening { finishDirectPress() }
        // Returning the original can enter recovery and close this window.
        // Never resurrect its stale move controls over that recovery state.
        guard !nativeRecoveryBlocked, phase != .permission, phase != .exiting, AXIsProcessTrusted() else { return }
        if organizer == nil {
            organizer = IconOrganizer(move: { [weak self] id, toDrawer in
                self?.moveOrganizerItem(id, toDrawer: toDrawer)
            }, refresh: { [weak self] in self?.refreshOrganizer() })
        }
        organizer?.present(organizerEntries())
        refreshOrganizer()
    }

    private func refreshOrganizer() {
        guard !nativeRecoveryBlocked, organizer?.isVisible == true, AXIsProcessTrusted() else { return }
        refreshOrganizerMeters()
        if phase == .paused {
            pausedRead += 1
            refreshPausedOrganizer(request: pausedRead, token: revision)
        } else if let classic {
            if phase == .ready { classic.refresh() }
        } else if phase == .ready {
            queueRefresh()
        }
        updateOrganizer()
    }

    // Show All Items stops the normal scanner. Refresh the list without
    // installing a filter, moving a divider or touching a saved selection.
    private func refreshPausedOrganizer(request: Int, token: Int, confirming: BarInventory<MenuItemRef>.Confirmations = [:]) {
        guard !pausedReading, request == pausedRead, revision == token, phase == .paused,
              !nativeRecoveryBlocked, organizer?.isVisible == true, AXIsProcessTrusted() else { return }
        pausedReading = true
        let accept: @MainActor (BarInventory<MenuItemRef>, [MenuItemRef], Set<String>) -> Void = {
            [weak self] inventory, system, deferred in
            guard let self else { return }
            self.pausedReading = false
            // A whole burst of refreshes needs only the latest reread.
            if self.pausedRead != request {
                self.refreshPausedOrganizer(request: self.pausedRead, token: self.revision)
                return
            }
            guard self.revision == token, self.phase == .paused, inventory.live || self.classic != nil,
                  !self.nativeRecoveryBlocked, self.organizer?.isVisible == true, AXIsProcessTrusted() else { return }
            let update = inventory.updating(self.activeCatalog, hidden: deferred, confirming: confirming)
            self.catalog = update.items
            self.extras = system
            self.updateOrganizer()
            // One complete miss might be a transient rebuild. Confirm once
            // on this refresh, discarding work after a new request or resume.
            guard confirming.isEmpty, !update.confirm.isEmpty else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.refreshPausedOrganizer(request: request, token: token, confirming: update.confirm)
            }
        }
        if classic != nil {
            let apps = NSWorkspace.shared.runningApplications.filter(ClassicBar.monitors)
            let known = Set(activeCatalog.map(\.pid))
            let ordered = ClassicLayout.rotated(apps, cursor: &pausedCursor) {
                known.contains($0.processIdentifier) || pins.keepsVisible($0.bundleIdentifier ?? "")
            }
            MenuAccess.read({ MenuItems.classicSnapshot(applications: ordered) }) { [weak self] snapshot in
                guard let self else { return }
                let incomplete = snapshot.unanswered.union(snapshot.unresolved)
                let deferred = Set(self.activeCatalog.filter { incomplete.contains($0.pid) }.map(\.bundleID))
                let items = snapshot.items.filter { self.currentOwner(of: $0) && !BarPolicy.nativeMeter($0.bundleID) }
                accept(BarInventory(items: items, slots: [:], live: !snapshot.interrupted), [], deferred)
            }
        } else {
            readReleasedBar(confirming: confirming) { snapshot, deferred in
                accept(snapshot.inventory, snapshot.system, deferred)
            }
        }
    }

    // Only these read-only rows may fall back to the workspace snapshot.
    // An actionable button always needs currentOwner's fresh PID lookup.
    private func currentMeter(_ item: MenuItemRef) -> Bool {
        guard BarPolicy.nativeMeter(item.bundleID), let original = item.originalOwner,
              !original.isTerminated, let listed = meterOwners[item.pid],
              listed.bundleIdentifier == item.bundleID, !listed.isTerminated,
              listed.isEqual(original) else { return false }
        guard let current = NSRunningApplication(processIdentifier: item.pid) else { return true }
        return !current.isTerminated && current.bundleIdentifier == item.bundleID && current.isEqual(original)
    }

    private func refreshOrganizerMeters(onlyIfChanged: Bool = false, recheckingOwner: Bool = false) {
        var owners = [pid_t: NSRunningApplication]()
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if let id = app.bundleIdentifier, BarPolicy.nativeMeter(id) {
                owners[app.processIdentifier] = app
            }
        }
        // Enumeration and lookup can briefly disagree. Keep an omitted
        // helper only if direct lookup still confirms the exact same launch.
        var missing = [pid_t: NSRunningApplication]()
        let previous = meterOwners.merging(missingMeterOwners) { current, _ in current }
        for (pid, original) in previous where owners[pid] == nil {
            guard let id = original.bundleIdentifier, !original.isTerminated else { continue }
            // A workspace callback can arrive before both the workspace
            // list and PID lookup settle. A bundle lookup may still confirm
            // this exact launch. Never adopt a replacement through this path.
            let current = NSRunningApplication(processIdentifier: pid) ??
                NSRunningApplication.runningApplications(withBundleIdentifier: id)
                    .first { $0.processIdentifier == pid }
            if let current {
                if !current.isTerminated, current.bundleIdentifier == id, current.isEqual(original) {
                    owners[pid] = current
                }
            } else {
                missing[pid] = original
            }
        }
        missingMeterOwners = missing
        // Compare launches, not just PIDs. Ignore unrelated workspace churn.
        let launched = Set(owners.compactMap { meterOwners[$0.key]?.isEqual($0.value) == true ? nil : $0.key })
        if onlyIfChanged, owners.count == meterOwners.count, launched.isEmpty { return }
        meterRetry?.cancel()
        meterRetry = nil
        meterRead += 1

        // Both manual refreshes and workspace notifications can briefly
        // miss a live helper, even before its first button was published.
        // A confirmed termination or PID replacement needs no grace period.
        if !recheckingOwner, missing.keys.contains(where: { meterOwners[$0] != nil }) {
            scheduleMeterRetry(after: 0.35) { controller in
                controller.refreshOrganizerMeters(recheckingOwner: true)
                controller.updateOrganizer()
            }
            return
        }

        meterOwners = owners
        visibility.rememberMeters(Set(owners.values.compactMap(\.bundleIdentifier)))
        organizerMeters = organizerMeters.filter { currentMeter($0.value) }
        pendingMeterLaunches.formIntersection(owners.keys)
        pendingMeterLaunches.formUnion(launched)
        startMeterRead()
    }

    // AX reads share a serial queue with icon activation. Collapse refreshes
    // while a read is in flight, then query the latest owners exactly once.
    private func startMeterRead() {
        guard !readingMeters, meterRetry == nil, !meterOwners.isEmpty, canReadMeters(meterRead) else { return }
        readOrganizerMeters(meterOwners.compactMapValues(\.bundleIdentifier), request: meterRead)
    }

    private func canReadMeters(_ request: Int) -> Bool {
        request == meterRead && phase != .exiting && !nativeRecoveryBlocked &&
            organizer?.isVisible == true && AXIsProcessTrusted()
    }

    private func scheduleMeterRetry(after delay: TimeInterval, _ action: @escaping @MainActor (AppController) -> Void) {
        let request = meterRead
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.meterRead == request else { return }
            self.meterRetry = nil
            guard self.canReadMeters(request) else { return }
            action(self)
        }
        meterRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // A workspace notification can arrive before its new helper is listed,
    // including on the first launch. Reconcile missing or retired launches
    // on the existing timer. Never ask a healthy meter for its buttons here.
    private func checkForLateMeter() {
        guard phase == .ready || phase == .paused, !drawer.isVisible,
              organizer?.isVisible == true, !nativeRecoveryBlocked,
              meterRetry == nil, !readingMeters else { return }
        missingMeterTicks += 1
        guard missingMeterTicks >= 4 else { return }
        missingMeterTicks = 0
        let oldCount = organizerMeters.count
        organizerMeters = organizerMeters.filter { currentMeter($0.value) }
        if organizerMeters.count != oldCount { updateOrganizer() }
        guard organizerMeters.isEmpty else { return }
        let request = meterRead
        refreshOrganizerMeters(onlyIfChanged: true)
        // A recovered launch starts its own read. Never ask the same
        // owner twice or send an AX request to an unresolved process.
        if meterRead != request {
            if phase == .ready, visibility.needsMeterRefresh { queueRefresh() }
            return
        }
        let owners = meterOwners.filter { !$0.value.isTerminated }.compactMapValues(\.bundleIdentifier)
        guard !owners.isEmpty else { return }
        readOrganizerMeters(owners, request: meterRead, pass: .poll)
    }

    private enum MeterPass { case initial, confirm, delayed, poll }

    // A verified meter can rebuild all its buttons for longer than the
    // first 350 ms. Require a third complete miss after the rebuild window.
    private func readOrganizerMeters(_ owners: [pid_t: String], request: Int,
                                     pass: MeterPass = .initial, previousEmpty: Set<pid_t> = []) {
        missingMeterTicks = 0
        readingMeters = true
        MenuAccess.read({ MenuItems.organizerMeters(for: owners) }) { [weak self] readings in
            guard let self else { return }
            self.readingMeters = false
            guard self.meterRead == request else { self.startMeterRead(); return }
            guard self.canReadMeters(request) else { return }
            var retry = [pid_t: String]()
            var empty = Set<pid_t>()
            for (pid, id) in owners {
                if let old = self.organizerMeters[pid], !self.currentMeter(old) {
                    self.organizerMeters[pid] = nil
                }
                switch readings[pid] ?? .inconclusive {
                case .found(let item):
                    if item.pid == pid, item.bundleID == id, self.currentMeter(item) {
                        self.organizerMeters[pid] = item
                        self.pendingMeterLaunches.remove(pid)
                        continue
                    }
                case .absent:
                    if pass == .initial || previousEmpty.contains(pid) { empty.insert(pid) }
                case .inconclusive:
                    break
                }
                switch pass {
                case .initial:
                    retry[pid] = id
                case .confirm:
                    if self.pendingMeterLaunches.contains(pid) ||
                        (empty.contains(pid) && self.organizerMeters[pid] != nil) {
                        retry[pid] = id
                    }
                case .delayed:
                    self.pendingMeterLaunches.remove(pid)
                    if empty.contains(pid) { self.organizerMeters[pid] = nil }
                case .poll:
                    break
                }
            }
            if pass != .poll || !self.organizerMeters.isEmpty { self.updateOrganizer() }
            guard !retry.isEmpty else { return }
            self.scheduleMeterRetry(after: pass == .initial ? 0.35 : 1.65) { [retry, empty] controller in
                controller.readOrganizerMeters(retry, request: request,
                                               pass: pass == .initial ? .confirm : .delayed, previousEmpty: empty)
            }
        }
    }

    private func organizerEntries() -> [IconOrganizer.Entry] {
        let current = activeCatalog
        var unavailable = Set<String>()
        if nativeModeEnabled {
            // Inspect visible pins as possible moves, but keep protecting
            // the switches of running pinned helpers with no button yet.
            let missingPins = pins.identifiers.subtracting(current.map(\.bundleID))
            let candidates = NativeSelection(items: current, pins: MenuBarPins(saved: Array(missingPins)),
                                             awaitingButtons: awaitingButtons)
            let before = nativeSession.hidden
            let usable = (try? nativeSession.availableForOrganizer(owners: candidates.owners)) ?? []
            // A preview may be our first evidence of a user re-enabling
            // an app. Drop the obsolete target and count even if the next
            // discovery pass can't run while the row is open.
            if phase == .ready, before != nativeSession.hidden {
                drawer.close()
                updateRowTracking()
            }
            unavailable = Set(current.map(\.bundleID)).subtracting(usable)
            // A saved pin for an enclosing app protects its helper even
            // when the parent itself has no button in the live catalog.
            let pinned = Set(pins.identifiers.map { $0.lowercased() })
            for (id, owner) in candidates.owners where id != owner && pinned.contains(owner.lowercased()) {
                unavailable.insert(id)
            }
        } else if lastHost != nil, lastHost == menuHost {
            unavailable = Set(current.filter { $0.isSupplementary && missingPins[$0.pid] == $0.bundleID }.map(\.bundleID))
        }
        let meters = organizerMeters.values.filter(currentMeter)
        // The organizer also needs to know which system controls disappeared
        // with the committed filter so it can omit inaccessible groups.
        var displayed = mode == .hosted ? managedHidden : Set(chosenItems.map(\.bundleID))
        if !displayed.isEmpty { displayed.formUnion(tuckedExtras.map(\.bundleID)) }
        return OrganizerPolicy.entries(catalog: current + meters, extras: extras + tuckedExtras,
                                       inDrawer: displayed, pins: pins,
                                       mode: mode, native: nativeModeEnabled,
                                       paused: phase == .paused, unavailable: unavailable,
                                       awaitingButtons: awaitingButtons)
    }

    private func updateOrganizer() {
        guard let organizer, organizer.isVisible else { return }
        organizer.update(organizerEntries())
    }

    private func moveOrganizerItem(_ id: String, toDrawer: Bool) {
        // Revalidate against the same live catalog that produced the row. A
        // stale drag must never turn a closed app or an arbitrary bundle ID
        // into a saved launcher preference.
        guard !nativeRecoveryBlocked, AXIsProcessTrusted(), !requestingNativeAccess,
              phase == .ready || phase == .paused || phase == .filtering,
              let entry = organizerEntries().first(where: { $0.id == id }), entry.movable,
              entry.inDrawer != toDrawer, MenuBarPins.canPin(id) else {
            updateOrganizer()
            return
        }
        var proposed = pins
        let changed = proposed.setInDrawer(toDrawer, id: id)
        if toDrawer, nativeModeEnabled {
            // An explicit retry can be meaningful even when the user had
            // never pinned this app. Verify the proposed, unpinned state.
            let selection = NativeSelection(items: activeCatalog, pins: proposed, awaitingButtons: awaitingButtons)
            guard let owner = selection.owners[id] else {
                updateOrganizer()
                return
            }
            nativeSession.resetHold(for: id, owner: owner)
        } else if !changed && !(nativeModeEnabled && nativeSession.hidden.contains(id)) {
            updateOrganizer()
            return
        }
        pins = proposed
        savePins()
    }

    private func activate(_ item: MenuItemRef, secondary: Bool) {
        drawer.close()
        guard AXIsProcessTrusted() else { setUpAccess(); return }
        guard phase == .ready else { return }
        // These two popovers require a live anchor on the first primary
        // action. If isolation fails, never press their hidden button.
        let anchored = mode == .hosted && BarPolicy.needsVisibleAnchor(item.bundleID)
        if !item.isSystem && ((anchored && !secondary) || ((nativeModeEnabled || anchored) && canReveal(item))) {
            revealOriginal(item, action: secondary)
            return
        }
        beginActivation(item, secondary: secondary)
    }

    private func beginActivation(_ item: MenuItemRef, secondary: Bool) {
        let token = transition(to: .opening)
        let ticket = Progress(totalUnitCount: 1)
        activationTicket = ticket
        // Use the exact button retained at discovery. Its owner can present
        // an NSMenu or a popover while the menu host still hides this slot.
        // A timeout is ambiguous, so never synthesize a second click.
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.revision == token else { return }
            self.finishDirectPress()
        }
        activationWatchdog = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + MenuAccess.pressTimeout, execute: timeout)
        let unique = item.isSystem || catalog.filter { item.matches($0) }.count == 1
        MenuAccess.attemptDirectPress(item, secondary: secondary, ticket: ticket, uniqueID: unique) { [weak self] result in
            self?.directPressCompleted(result, item: item, secondary: secondary, token: token)
        }
    }

    private func directPressCompleted(_ result: DirectPressResult, item: MenuItemRef, secondary _: Bool, token: Int) {
        guard revision == token, phase == .opening else { return }
        // A definite refusal of either button action may show its owner.
        // Never convert an unsupported right-click into a primary press.
        if (result == .unsupported || result == .stale), mode == .hosted, !item.isSystem, canReveal(item) {
            revealOriginal(item)
            return
        }
        finishDirectPress()
        guard result != .handled, phase == .ready else { return }
        if item.isSystem {
            explainSystemLimit(item)
            return
        }
        let available = canReveal(item)
        let name = ItemPresentation.displayName(for: item)
        showHint { $0.showUnavailable(name: name, canReveal: available, below: $1) }
    }

    /// Manual Option-click also covers an app that accepts a press but places
    /// its popover outside the visible display. Never dispatch another action.
    private func canReveal(_ item: MenuItemRef) -> Bool {
        guard mode == .hosted, item.classic == nil, MenuBarPins.canPin(item.bundleID),
              managedHidden.contains(item.bundleID), !pins.keepsVisible(item.bundleID),
              temporaryBundle == nil, let host = menuHost, lastHost == host,
              !nativeModeEnabled || nativeSession.canRevealOnly(item.bundleID) else { return false }
        return hasSingleOriginal(item)
    }

    private func hasSingleOriginal(_ item: MenuItemRef) -> Bool {
        let current = activeCatalog
        let candidates = current.filter { $0.bundleID == item.bundleID }
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: item.bundleID)
            .filter { !$0.isTerminated }
        guard candidates.count == 1, candidates[0].sameElement(as: item), currentOwner(of: item),
              instances.count == 1, instances[0].processIdentifier == item.pid else { return false }
        guard nativeModeEnabled else { return true }
        // A second copy or a newly discovered helper can turn a formerly
        // independent switch into an app-wide one during the reveal.
        let owners = NativeSelection(items: current, pins: pins, awaitingButtons: awaitingButtons).owners
        guard let owner = nativeSession.singleOwner(for: item.bundleID),
              owners[item.bundleID] == owner else { return false }
        guard owners.values.filter({ $0.lowercased() == owner.lowercased() }).count == 1 else { return false }
        guard let before = nativePeers else { return true }
        return switchPeers(of: item, owner: owner).allSatisfy { peer in
            before.contains { $0.isEqual(peer) }
        }
    }

    // Discovery pauses during a reveal. A newly launched menu helper in
    // the same application can change the scope of its shared switch before
    // its button or switch record arrives. Ignore unrelated background jobs.
    private func switchPeers(of item: MenuItemRef, owner: String) -> [NSRunningApplication] {
        guard let parts = item.originalOwner?.bundleURL?.pathComponents,
              let root = parts.firstIndex(where: { $0.lowercased().hasSuffix(".app") }) else { return [] }
        let prefix = NSString.path(withComponents: Array(parts[...root])) + "/Contents/"
        return NSWorkspace.shared.runningApplications.filter { app in
            guard !app.isTerminated, app.processIdentifier != item.pid, app.activationPolicy != .prohibited,
                  let id = app.bundleIdentifier, let url = app.bundleURL,
                  id == owner || url.path.hasPrefix(prefix) else { return false }
            return NativeSwitches.outerOwner(for: id, bundleURL: url) == owner
        }
    }

    private func showHint(_ show: (MenuHint, BarAnchor) -> Void) {
        guard drawer.usesInteractiveEvents,
              let anchor = BarAnchor.current(button: status.button, hostFrames: buttons) else { return }
        hint?.close()
        let message = MenuHint()
        show(message, anchor)
        hint = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak message] in message?.close() }
    }

    private func explainSystemLimit(_ item: MenuItemRef) {
        guard phase == .ready, visibility.isFiltering else { return }
        let group = ItemPresentation.isCustomGroup(item)
        showHint { $0.showSystemLimit(group: group, below: $1) }
    }

    /// A nil action is display-only (Option-click or a refused direct
    /// action). Never convert a secondary gesture into a primary click.
    private func revealOriginal(_ item: MenuItemRef, action: Bool? = nil) {
        guard phase == .ready || phase == .opening else { return }
        drawer.close()
        guard AXIsProcessTrusted() else { setUpAccess(); return }
        if item.isSystem {
            explainSystemLimit(item)
            return
        }
        let name = ItemPresentation.displayName(for: item)
        guard canReveal(item) else {
            finishDirectPress()
            if phase == .ready { showHint { $0.showMissing(name: name, below: $1) } }
            return
        }
        let token = transition(to: .temporary)
        temporaryOwner = item
        if nativeModeEnabled, let owner = nativeSession.singleOwner(for: item.bundleID) {
            nativePeers = switchPeers(of: item, owner: owner)
        }
        // One cancellation ticket spans the reveal, all readiness checks
        // and the only delivery. A later check must never rearm a click.
        if action != nil { activationTicket = Progress(totalUnitCount: 1) }
        watchTemporaryIcon(token: token)
        // Keep a hard deadline even if discovery is busy. No timeout may
        // start another press or fall back to releasing the whole bar.
        let deadline = DispatchTime.now() + 5
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self, self.revision == token else { return }
            self.endTemporaryIcon(unavailable: name)
        }
        activationWatchdog = watchdog
        DispatchQueue.main.asyncAfter(deadline: deadline, execute: watchdog)
        prepareTemporaryIcon(item, name: name, action: action, token: token, deadline: deadline, attempt: 0)
    }

    // macOS can rebuild a hidden app's menu bar between the click and
    // our first inspection. Retry only incomplete observations. These
    // reads share a deadline and cannot repeat a reveal or a click.
    private static let isolationDelays = [0.09, 0.18]

    private func prepareTemporaryIcon(_ item: MenuItemRef, name: String, action: Bool?, token: Int,
                                      deadline: DispatchTime, attempt: Int) {
        guard revision == token, phase == .temporary else { return }
        guard AXIsProcessTrusted() else { setUpAccess(); return }
        guard activationTicket?.isCancelled != true, DispatchTime.now() < deadline,
              canReveal(item) else { endTemporaryIcon(unavailable: name); return }
        let appID = item.bundleID
        let native = nativeModeEnabled
        // A second icon may have appeared since the row was populated.
        // Verify the only owner again before changing the host filter.
        MenuAccess.read({
            MenuItems.isolation(item, allowMissingOwner: native)
        }) { [weak self] result in
            guard let self, self.revision == token, self.phase == .temporary else { return }
            guard AXIsProcessTrusted() else { self.setUpAccess(); return }
            guard self.activationTicket?.isCancelled != true, DispatchTime.now() < deadline,
                  self.nativeModeEnabled == native, self.canReveal(item) else {
                self.endTemporaryIcon(unavailable: name)
                return
            }
            if result == .notReady && attempt < Self.isolationDelays.count {
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.isolationDelays[attempt]) { [weak self] in
                    self?.prepareTemporaryIcon(item, name: name, action: action, token: token,
                                               deadline: deadline, attempt: attempt + 1)
                }
                return
            }
            guard result == .eligible else { self.endTemporaryIcon(unavailable: name); return }
            let ready: (Bool) -> Void = { [weak self] success in
                guard let self, self.revision == token else { return }
                guard success, self.temporaryBundle == appID, DispatchTime.now() < deadline else {
                    self.endTemporaryIcon(unavailable: name)
                    return
                }
                self.checkTemporaryIcon(item, name: name, token: token, attempt: 0, action: action,
                                        deadline: min(deadline, .now() + MenuAccess.pressTimeout))
            }
            if self.nativeModeEnabled {
                do {
                    let released = try self.nativeSession.revealOnly(appID)
                    if released { self.nativeTemporaryID = appID }
                    ready(released)
                } catch {
                    if self.nativeSession.recoveryPending { self.enterRecovery() }
                    else { ready(false) }
                }
            } else {
                self.visibility.revealTemporarily(appID, completion: ready)
            }
        }
    }

    private static let temporaryDelays = [0.06, 0.12, 0.22, 0.35, 0.50, 0.65]

    private func checkTemporaryIcon(_ item: MenuItemRef, name: String, token: Int, attempt: Int,
                                    action: Bool?, deadline: DispatchTime) {
        let hidden = managedHidden
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.temporaryDelays[attempt]) { [weak self] in
            guard let self, self.revision == token, self.activationTicket?.isCancelled != true else { return }
            MenuAccess.read({
                MenuItems.temporaryFrames(for: item, keepingHidden: hidden)
            }) { [weak self] frames in
                guard let self, self.revision == token, self.activationTicket?.isCancelled != true else { return }
                guard AXIsProcessTrusted() else { self.setUpAccess(); return }
                guard self.menuHost == self.lastHost, self.temporaryBundle == item.bundleID,
                      self.hasSingleOriginal(item) else {
                    self.endTemporaryIcon(unavailable: name)
                    return
                }
                let screens = NSScreen.screens
                let usable = frames.filter { frame in
                    guard let primary = screens.first else { return false }
                    let point = CGPoint(x: frame.midX, y: primary.frame.maxY - frame.midY)
                    return screens.contains {
                        $0.frame.contains(point) && $0.frame.maxY - point.y <= max(56, $0.safeAreaInsets.top)
                    }
                }
                guard !usable.isEmpty else {
                    if attempt + 1 < Self.temporaryDelays.count {
                        self.checkTemporaryIcon(item, name: name, token: token, attempt: attempt + 1,
                                                action: action, deadline: deadline)
                    } else {
                        self.endTemporaryIcon(unavailable: name)
                    }
                    return
                }
                // The five-second watchdog stays armed until the target
                // is verified for either delivery or a manual click.
                self.temporaryFrames = usable
                guard let secondary = action, let ticket = self.activationTicket, DispatchTime.now() < deadline,
                      !self.drawer.usesInteractiveEvents || self.temporaryMonitor != nil else {
                    self.offerManualClick(name: name)
                    return
                }
                self.openTemporaryIcon(item, name: name, frames: usable, secondary: secondary, token: token,
                                       attempt: attempt, deadline: deadline, ticket: ticket)
            }
        }
    }

    private func openTemporaryIcon(_ item: MenuItemRef, name: String, frames: [CGRect],
                                   secondary: Bool, token: Int, attempt: Int, deadline: DispatchTime, ticket: Progress) {
        let hidden = managedHidden
        MenuAccess.read({
            MenuItems.openOriginal(item, secondary: secondary, keepingHidden: hidden,
                                   usableFrames: frames, shouldProceed: {
                !ticket.isCancelled && DispatchTime.now() < deadline
            })
        }) { [weak self] result in
            guard let self, self.revision == token, self.phase == .temporary,
                  self.temporaryBundle == item.bundleID, !ticket.isCancelled else { return }
            switch result {
            case .sent:
                // Give the app time to present its own menu or popover.
                // Do not remove its anchor after a successful AX reply.
                self.activationTicket = nil
                self.scheduleTemporaryReturn(after: 30, token: token)
            case .notReady where attempt + 1 < Self.temporaryDelays.count && DispatchTime.now() < deadline:
                // A placeholder was present before the live button. Re-read
                // the slot as well as its target, never reuse old coordinates.
                self.checkTemporaryIcon(item, name: name, token: token, attempt: attempt + 1,
                                        action: secondary, deadline: deadline)
            case .unavailable:
                // Contradictory identity or a revoked target invalidates
                // the previous geometry. Never invite a click on that slot.
                self.endTemporaryIcon(unavailable: name)
            case .manual, .notReady:
                self.offerManualClick(name: name)
            }
        }
    }

    // A display-only reveal, a timeout or a refused action can all leave
    // the old frame covered. Confirm the topmost hit before inviting a click.
    private func offerManualClick(name: String) {
        guard phase == .temporary, let item = temporaryOwner else { return }
        let token = revision, ticket = activationTicket, hidden = managedHidden
        let frames = temporaryFrames, watchdog = activationWatchdog
        MenuAccess.read({
            MenuItems.temporaryFrames(for: item, keepingHidden: hidden, requireFrontmost: true)
        }) { [weak self] current in
            guard let self, self.revision == token, self.phase == .temporary,
                  self.activationWatchdog === watchdog, self.activationTicket === ticket,
                  ticket?.isCancelled != true else { return }
            guard AXIsProcessTrusted() else { self.setUpAccess(); return }
            let verified = frames.filter { current.contains($0) }
            guard !verified.isEmpty, self.menuHost == self.lastHost,
                  self.temporaryBundle == item.bundleID, self.hasSingleOriginal(item) else {
                self.endTemporaryIcon(unavailable: name)
                return
            }
            self.temporaryFrames = verified
            self.activationTicket = nil
            self.scheduleTemporaryReturn(after: 12, token: token)
            self.showHint { $0.showTemporary(name: name, below: $1) }
        }
    }

    private func watchTemporaryIcon(token: Int) {
        guard drawer.usesInteractiveEvents else { return }
        // Only react to clicks begun after this gesture. In particular,
        // the mouse-up of the initial Option-click must not dismiss it.
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown,
                                           .leftMouseUp, .rightMouseUp, .otherMouseUp]
        var pressed = Set<Int>()
        temporaryMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self, self.revision == token else { return }
            if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
                pressed.insert(event.buttonNumber)
                // A real click after the reveal takes precedence over a
                // queued automatic action. Never race a user's own click.
                self.activationTicket?.cancel()
                if self.temporaryFrames.isEmpty { self.endTemporaryIcon(); return }
                self.hint?.close()
                self.scheduleTemporaryReturn(after: 30, token: token)
            } else if pressed.remove(event.buttonNumber) != nil, let point = event.cgEvent?.location {
                self.temporaryMouseUp(at: point, token: token)
            }
        }
    }

    private func temporaryMouseUp(at point: CGPoint, token: Int) {
        let hit = BarLayout.temporaryClick(at: point, frames: temporaryFrames)
        guard hit != .onIcon else { return }
        scheduleTemporaryReturn(after: 0.35, token: token)
        // The tray can change width between revealing and using the original.
        // Only a verified hit on the same owner may extend the deadline. A
        // later click, cancellation or a slow reply makes this read obsolete.
        guard hit == .sameRow, let item = temporaryOwner, let pending = activationWatchdog else { return }
        let hidden = managedHidden
        MenuAccess.read({
            MenuItems.temporaryFrames(for: item, keepingHidden: hidden)
        }) { [weak self] frames in
            guard let self, self.revision == token, self.activationWatchdog === pending,
                  BarLayout.temporaryClick(at: point, frames: frames) == .onIcon else { return }
            self.temporaryFrames = frames
            self.scheduleTemporaryReturn(after: 30, token: token)
        }
    }

    private func recheckTemporaryIcon() {
        guard phase == .temporary, let item = temporaryOwner, !temporaryFrames.isEmpty,
              !checkingTemporaryMembership else { return }
        checkingTemporaryMembership = true
        let token = revision, hidden = managedHidden
        // During a modal menu the app's AX button can stop responding.
        // Only a complete host reading can establish a new sibling.
        MenuAccess.read({
            MenuItems.temporaryConflict(for: item, keepingHidden: hidden)
        }) { [weak self] conflict in
            guard let self, self.revision == token else { return }
            self.checkingTemporaryMembership = false
            if conflict { self.endTemporaryIcon() }
        }
    }

    private func scheduleTemporaryReturn(after delay: TimeInterval, token: Int) {
        activationWatchdog?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.revision == token else { return }
            self.endTemporaryIcon()
        }
        activationWatchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func endTemporaryIcon(unavailable: String? = nil, attempt: Int = 0) {
        guard phase == .temporary || phase == .returning else { return }
        // Check against the launch snapshot before transition clears it.
        let canReturn = nativeModeEnabled && temporaryOwner.map {
            $0.bundleID == nativeTemporaryID && hasSingleOriginal($0)
        } == true
        let token = transition(to: .returning)
        if nativeModeEnabled {
            let id = nativeTemporaryID
            nativeTemporaryID = nil
            var returned = true
            if let id {
                if canReturn {
                    do { returned = try nativeSession.hideAgain(id) }
                    catch {
                        if nativeSession.recoveryPending { enterRecovery(); return }
                        returned = false
                    }
                } else {
                    nativeSession.cancelTemporaryReveal(id)
                    returned = false
                }
            }
            if !returned {
                // hideAgain consumes its authorization even on conflict.
                // Never automatically replay the reveal or another press.
                nativeHintText = L("The temporary icon remains in the menu bar. Move it back in Organize Icons.",
                                   "临时图标仍在顶栏。可在“整理图标”中将它移回第二排。")
            }
            finishDirectPress()
            guard phase == .ready else { return }
            watchHiddenItems()
            if let unavailable, !openAfterDiscovery { showHint { $0.showMissing(name: unavailable, below: $1) } }
            openPendingDrawer()
            return
        }
        visibility.endTemporaryReveal { [weak self] success in
            guard let self, self.revision == token else { return }
            guard AXIsProcessTrusted() else { self.setUpAccess(); return }
            if !success {
                // Keep the current restricted filter. A failed return must
                // not show all the other apps or change saved exceptions.
                if attempt == 1 { self.showHint { $0.showReturnPending(below: $1) } }
                let retry = DispatchWorkItem { [weak self] in
                    guard let self, self.revision == token else { return }
                    self.endTemporaryIcon(unavailable: unavailable, attempt: attempt + 1)
                }
                self.activationWatchdog = retry
                DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0.35 : 4), execute: retry)
                return
            }
            self.finishDirectPress()
            guard self.phase == .ready else { return }
            if let unavailable, !self.openAfterDiscovery {
                self.showHint { $0.showMissing(name: unavailable, below: $1) }
            }
            self.refreshGeometry(token: self.revision)
            self.openPendingDrawer()
        }
    }

    private func finishDirectPress() {
        guard AXIsProcessTrusted() else { setUpAccess(); return }
        transition(to: .ready)
        updateOverview()
        if !nativeModeEnabled && visibility.isFiltering { installClockMonitor() }
        if refreshNeeded { scheduleRefresh() }
    }

    private var menuHost: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier
    }

    @objc private func appActivated() {
        if drawer.isVisible { drawer.close() }
    }

    private func rememberRunningMeters(_ running: [NSRunningApplication]) {
        visibility.rememberMeters(Set(running.compactMap { $0.isTerminated ? nil : $0.bundleIdentifier }))
    }

    private func appsChanged() {
        guard phase != .exiting else { return }
        // Meter helpers aren't part of the actionable catalog, and can
        // exit or relaunch without changing the set of app PIDs.
        let meterCount = organizerMeters.count
        organizerMeters = organizerMeters.filter { currentMeter($0.value) }
        if organizer?.isVisible == true, !nativeRecoveryBlocked, AXIsProcessTrusted() {
            refreshOrganizerMeters(onlyIfChanged: true)
        }
        let running = NSWorkspace.shared.runningApplications
        let owners = currentOwners(in: running)
        // Scans pause while a row is visible. Remove stale targets now,
        // including relaunches that reused their former process IDs.
        let stale = catalog.filter { !currentOwner(of: $0) }
        if organizerMeters.count != meterCount || (phase == .paused && !stale.isEmpty) {
            updateOrganizer()
        }
        let expired = Set(stale.map(\.pid))
        let newcomers = owners.subtracting(recentOwners).union(owners.intersection(expired))
        if let classic {
            guard owners != recentOwners || !expired.isEmpty else { return }
            // A new extra can be created behind a wide divider before it has
            // a usable AX button. Recheck with the original slots visible.
            let addedOwner = !newcomers.isEmpty
            recentOwners = owners
            let rowChanged = classicRow.contains { expired.contains($0.pid) }
            catalog.removeAll { expired.contains($0.pid) }
            classicRow.removeAll { expired.contains($0.pid) }
            if addedOwner && mode == .classic && (phase == .ready || phase == .starting || phase == .opening) {
                drawer.close()
                classicRow.removeAll()
                badges.stop()
                artwork.stop()
                if phase == .ready { phase = .starting }
            } else if !expired.isEmpty {
                if rowChanged && drawer.isVisible { drawer.close() }
                if phase == .ready { watchHiddenItems() }
            }
            classic.refresh(protectNewOwner: addedOwner)
            updateOverview()
            return
        }
        let hostChanged = menuHost != lastHost
        // Some meter helpers have no bundle URL. Their identity can also
        // change without changing the set of running process IDs.
        rememberRunningMeters(running)
        // Discovery skips processes without an app URL. That set cannot
        // prove the original has exited or that a second copy hasn't opened.
        if let item = temporaryOwner, hostChanged || !hasSingleOriginal(item) {
            endTemporaryIcon()
        }
        guard owners != recentOwners || hostChanged || !expired.isEmpty || visibility.needsMeterRefresh else { return }
        if drawer.isVisible && (hostChanged || stale.contains(where: { managedHidden.contains($0.bundleID) })) {
            drawer.close()
        }
        // Any newly launched app can publish its extras after the host's
        // first update. Ask only new owners, keeping the filter in place.
        for pid in expired {
            confirmation[pid] = nil
            hiddenGroups.forget(pid)
        }
        probes.retain(owners.subtracting(expired))
        placeholderRecovery.retain(owners.subtracting(expired))
        if phase != .permission, phase != .unsupported, phase != .failed, phase != .paused, phase != .waitingForTray {
            for pid in newcomers {
                guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
                      let id = app.bundleIdentifier, let url = app.bundleURL else { continue }
                probes.add(pid: pid, bundleID: id, url: url)
            }
            scheduleFollowUp()
        }
        recentOwners = owners
        // A workspace event can arrive during a brief PID lookup gap.
        // Cache the exact, independently listed launch until the queued
        // scan. activeCatalog still demands a fresh lookup for every use.
        let hidden = managedHidden
        let previousCount = catalog.count
        catalog.removeAll { item in
            guard !BarPolicy.nativeMeter(item.bundleID) else { return true }
            guard !currentOwner(of: item) else { return false }
            guard phase == .ready, hidden.contains(item.bundleID),
                  let original = item.originalOwner, !original.isTerminated,
                  NSRunningApplication(processIdentifier: item.pid) == nil else { return true }
            return !running.contains {
                $0.processIdentifier == item.pid && $0.bundleIdentifier == item.bundleID &&
                    !$0.isTerminated && $0.isEqual(original)
            }
        }
        if !stale.isEmpty || previousCount != catalog.count, phase == .ready || phase == .opening || phase == .filtering {
            watchHiddenItems()
        }
        queueRefresh()
    }

    private func currentOwners(in snapshot: [NSRunningApplication]? = nil) -> Set<pid_t> {
        let running = snapshot ?? NSWorkspace.shared.runningApplications
        if classic != nil {
            return Set(running.filter(ClassicBar.monitors).map(\.processIdentifier))
        }
        return Set(running.compactMap { app in
            guard let id = app.bundleIdentifier, let kind = app.bundleURL?.pathExtension,
                  kind == "app" || (kind == "xpc" && app.activationPolicy == .accessory && !id.hasPrefix("com.apple."))
            else { return nil }
            return app.processIdentifier
        })
    }

    private func queueRefresh() {
        guard phase != .exiting else { return }
        if phase == .temporary { recheckTemporaryIcon() }
        missingPins.removeAll()
        appListGeneration += 1
        if !refreshNeeded { scanRetries = 0 }
        refreshNeeded = true
        scheduleRefresh()
    }

    // Share a single timer. A later burst cannot push back an earlier owner's
    // next check. The default also covers a host refresh with no new process.
    private func scheduleFollowUp(at deadline: TimeInterval? = nil) {
        let now = ProcessInfo.processInfo.systemUptime
        let scheduled = max(now + 0.1, deadline ?? now + 3.5)
        if followUp != nil && followUpDeadline <= scheduled { return }
        followUp?.cancel()
        followUpDeadline = scheduled
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.followUpDeadline == scheduled else { return }
            self.followUp = nil
            if scheduled >= self.startupCheckDeadline { self.startupCheckDeadline = 0 }
            guard self.phase != .exiting, self.phase != .paused, self.phase != .permission else { return }
            self.queueRefresh()
        }
        followUp = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (scheduled - now), execute: work)
    }

    private func scheduleRefresh() {
        guard rescan == nil, !refreshInFlight, phase == .ready else { return }
        if let status, status.button == nil { return }
        // Keep the first deadline so a stream of short-lived helpers cannot
        // postpone discovery indefinitely.
        let work = DispatchWorkItem { [weak self] in
            self?.rescan = nil
            self?.rescanRunningApps()
        }
        rescan = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func rescanRunningApps() {
        guard phase == .ready, !drawer.isVisible, refreshNeeded else { return }
        if let status, status.button == nil { return }
        guard AXIsProcessTrusted() else { setUpAccess(); return }
        if menuHost != lastHost {
            if !nativeModeEnabled { visibility.restore() }
            readBar()
            return
        }
        if nativeModeEnabled {
            // Existing claims are retained by inventory.updating. Only new
            // owners and externally changed switches need reconciliation.
            refreshInFlight = true
            scanNewButtons(token: revision, generation: appListGeneration)
            return
        }
        // Newly launched apps aren't yet in the host's allowlist. Let their
        // buttons register before trying to learn their identities.
        let token = transition(to: .filtering)
        let generation = appListGeneration
        // A previously unseen process might be partway through registering
        // several icons. Don't hide it between the two confirmation reads.
        let remaining = visibility.hidden.intersection(concealedBundles)
        visibility.apply(remaining, keeping: pins) { [weak self] success in
            guard let self, self.revision == token else { return }
            guard AXIsProcessTrusted() else { self.setUpAccess(); return }
            guard success else { self.showFailure(); return }
            self.phase = .ready
            if self.visibility.isFiltering { self.installClockMonitor() }
            self.openPendingDrawer()
            self.refreshInFlight = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self else { return }
                if self.revision == token {
                    self.scanNewButtons(token: token, generation: generation)
                } else {
                    self.finishRefresh()
                }
            }
        }
    }

    private func finishRefresh() {
        refreshInFlight = false
        if refreshNeeded { scheduleRefresh() }
        if siblingCheckDue { checkHiddenSiblings() }
    }

    /// A hidden owner can add or remove buttons without a new launch or
    /// visible slot. Check its own complete extras bar with the filter on.
    private func checkHiddenSiblings() {
        if phase == .temporary { recheckTemporaryIcon(); return }
        guard phase == .ready, !managedHidden.isEmpty, !checkingSiblings, AXIsProcessTrusted() else { return }
        // Keep keyboard focus and click targets stable while the row is open.
        siblingCheckDue = refreshInFlight || drawer.isVisible
        guard !siblingCheckDue else { return }
        // A launch event can arrive before the helper enters the workspace
        // list. Reuse the existing poll, even with the organizer closed.
        // A known meter needs neither an AX read nor a new filter.
        if visibility.isFiltering, !refreshNeeded {
            rememberRunningMeters(NSWorkspace.shared.runningApplications)
            if visibility.needsMeterRefresh {
                queueRefresh()
                return
            }
        }
        var owners: [pid_t: String] = [:]
        for item in chosenItems where managedHidden.contains(item.bundleID) {
            owners[item.pid] = item.bundleID
        }
        hiddenGroups.retain(owners)
        let requested = hiddenSweep.next(owners, confirming: hiddenGroups.confirming)
        guard !requested.isEmpty else { return }
        let token = revision
        checkingSiblings = true
        MenuAccess.read({
            let budget = 0.45 / Double(requested.count)
            return requested.flatMap { pid, id in
                MenuItems.supplementaryItems(for: [pid: id], skipping: [], budget: budget, requireComplete: true)
            }
        }) { [weak self] extras in
            guard let self else { return }
            self.checkingSiblings = false
            guard self.revision == token, self.phase == .ready, AXIsProcessTrusted(), !self.drawer.isVisible else {
                self.hiddenGroups.interrupt()
                if self.drawer.isVisible { self.siblingCheckDue = true }
                return
            }
            let previous = self.activeCatalog
            guard let next = self.hiddenGroups.updating(previous, complete: extras.filter(self.currentOwner),
                                                       requested: requested) else { return }
            self.catalog = next
            ItemPresentation.prime(next)
            self.watchHiddenItems()
        }
    }

    // A pinned app's extras may be the only controls available for a later
    // unpin. Revalidate those identities before retiring missing host slots.
    // The read runs on the discovery queue, with a fixed budget per owner.
    private struct VisibleOwnerCheck {
        let previous: [MenuItemRef]
        let selected: [pid_t: String]

        func apply(_ host: BarInventory<MenuItemRef>) -> (inventory: BarInventory<MenuItemRef>, deferred: Set<String>) {
            let needed = previous.filter { $0.isSupplementary || host.slots[$0.pid, default: 0] == 0 }
            let supplementary = Set(needed.filter(\.isSupplementary).map(\.pid))
            // Share the previous four-owner ceiling. Let a slow app use
            // spare time for the final membership check when fewer apply.
            let budget = BarPolicy.ownerReadLimit / Double(max(1, selected.count))
            return host.recheckingExtras(needed, selected: selected) { pid, id in
                // A missing extras bar is normal for a host-only owner.
                // A timeout reading an existing one never confirms removal.
                MenuItems.supplementaryReading(for: [pid: id], skipping: [], budget: budget,
                                               hostOnly: !supplementary.contains(pid))
            }
        }
    }

    private func visibleOwnerCheck(_ items: [MenuItemRef], confirming: BarInventory<MenuItemRef>.Confirmations) -> VisibleOwnerCheck {
        let previous = items.filter { $0.isSupplementary || pins.keepsVisible($0.bundleID) }
        let owners = Dictionary(previous.map { ($0.pid, $0.bundleID) }, uniquingKeysWith: { first, _ in first })
        return VisibleOwnerCheck(previous: previous, selected: visibleSweep.next(owners, confirming: Set(confirming.keys)))
    }

    private func readReleasedBar(confirming: BarInventory<MenuItemRef>.Confirmations,
                                 verifyingEmpty owners: [pid_t: String] = [:],
                                 _ receive: @escaping @MainActor (BarSnapshot, Set<String>) -> Void) {
        let check = visibleOwnerCheck(activeCatalog, confirming: confirming)
        MenuAccess.read({
            var snapshot = MenuAccess.snapshot()
            let result = check.apply(snapshot.inventory)
            snapshot.inventory = result.inventory
            // Tuckbar alone can make the host live before a temporary release
            // has reached every owner. Require an explicit, stable empty list
            // from those apps as well before dropping the entire drawer.
            if !owners.isEmpty, snapshot.inventory.live, snapshot.inventory.items.isEmpty {
                guard snapshot.inventory.slots.isEmpty,
                      MenuItems.supplementaryReading(for: owners, skipping: [], budget: 0.1,
                                                     requireComplete: true)?.isEmpty == true else {
                    return (snapshot, result.deferred.union(owners.values))
                }
            }
            return (snapshot, result.deferred)
        }) { [weak self] snapshot, deferred in
            guard let self else { return }
            var current = snapshot
            current.inventory = self.currentInventory(snapshot.inventory)
            receive(current, deferred)
        }
    }

    /// Observe unresolved slots during the normal refresh retries. Only
    /// spend leftover discovery time after the host has had its last turn.
    private struct PlaceholderCheck {
        let sample: [pid_t: PlaceholderRecovery.Owner]
        var attempted: [PlaceholderRecovery.Owner] = []
        var resolved: [(NSRunningApplication, [MenuItemRef])] = []

        init(_ recovery: PlaceholderRecovery, owners: [pid_t: String], inventory: BarInventory<MenuItemRef>,
             known: Set<pid_t>, excluding: Set<String>, deadline: TimeInterval?) {
            sample = recovery.sample(owners: owners, slots: inventory.slots, live: inventory.live,
                                     known: known.union(inventory.items.map(\.pid)),
                                     excluding: excluding.union(inventory.items.map(\.bundleID)))
            guard let deadline else { return }
            var batches: [(PlaceholderRecovery.Owner, NSRunningApplication, [MenuItemRef])] = []
            for request in recovery.ready(sample) {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0.08 else { break }
                guard let app = NSRunningApplication(processIdentifier: request.pid), !app.isTerminated,
                      app.bundleIdentifier == request.bundleID else { continue }
                attempted.append(request)
                let items = MenuItems.supplementaryItems(for: [request.pid: request.bundleID], skipping: [],
                                                         budget: min(BarPolicy.ownerReadLimit, remaining), requireComplete: true)
                if items.count == request.count { batches.append((request, app, items)) }
            }
            guard !batches.isEmpty else { return }
            // A user can disable an item or the host can lay it out while
            // the owner is replying. Never hide it on stale slot evidence.
            let (latest, slots) = MenuItems.withSnapshot { (MenuItems.placeholderOnlyOwners(), MenuItems.slotCounts()) }
            for (request, app, items) in batches where request.accepts(owners: latest, slots: slots, buttons: items.count) {
                resolved.append((app, items))
            }
        }
    }

    private func scanNewButtons(token: Int, generation: Int) {
        guard AXIsProcessTrusted() else { setUpAccess(); finishRefresh(); return }
        let existing = activeCatalog
        let known = Set(existing.map(\.pid))
        // A restored pin or an unpin can concern an owner that was running
        // before Tuckbar started. It will not get another launch event.
        if !probes.pendingPins.isEmpty {
            let running = NSWorkspace.shared.runningApplications.compactMap { app -> (pid_t, String, URL)? in
                guard !app.isTerminated, let id = app.bundleIdentifier, let url = app.bundleURL else { return nil }
                return (app.processIdentifier, id, url)
            }
            probes.recover(running, skipping: known)
        }
        let launches = probes
        let pending = launches.ready()
        let recovery = placeholderRecovery
        let excluded = pins.identifiers.union(managedHidden).union(existing.map(\.bundleID))
        let lastAttempt = scanRetries >= 2
        let visible = visibleOwnerCheck(existing.filter {
            pins.keepsVisible($0.bundleID) || awaitingButtons.contains($0.bundleID)
        }, confirming: confirmation)
        MenuAccess.read({
            let (host, placeholders) = MenuItems.withSnapshot {
                (MenuAccess.inventory(), MenuItems.placeholderOnlyOwners())
            }
            let seen = Set(host.items.map(\.pid))
            let skip = known.union(seen)
            // A partial host group still used this launch's current turn.
            // Defer its next look instead of polling it in a tight loop.
            var checked = pending.filter { skip.contains($0.pid) }
            var extras: [MenuItemRef] = []
            let deadline = ProcessInfo.processInfo.systemUptime + 0.45
            for request in pending where !skip.contains(request.pid) {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard let budget = request.readBudget(remaining: remaining) else { break }
                extras += MenuItems.supplementaryItems(for: [request.pid: request.bundleID], skipping: [],
                                                       budget: budget)
                checked.append(request)
            }
            // The pinned check has its own 400 ms cap. Only launch probes
            // and placeholder recovery share this 450 ms allowance.
            let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
            let result = visible.apply(host.addingUnseenOwners(extras, excluding: known))
            let check = PlaceholderCheck(recovery, owners: placeholders, inventory: result.inventory,
                                         known: known.union(placeholders.keys.filter(launches.contains)),
                                         excluding: excluded,
                                         deadline: lastAttempt ? ProcessInfo.processInfo.systemUptime + remaining : nil)
            return (result.inventory, result.deferred, checked, check)
        }) { [weak self] scanned, deferred, checked, check in
            guard let self else { return }
            defer { self.finishRefresh() }
            guard self.revision == token else { return }
            guard AXIsProcessTrusted() else { self.setUpAccess(); return }
            let current = !check.sample.isEmpty && !self.drawer.isVisible &&
                self.appListGeneration == generation && self.lastHost != nil && self.menuHost == self.lastHost
            self.placeholderRecovery.completed(check.attempted, observing: current ? check.sample : [:])
            // Share the timer only after spending an attempt and only for
            // owners still waiting for a first turn. Failure never loops.
            if !check.attempted.isEmpty && self.placeholderRecovery.hasUntriedOwners {
                self.scheduleFollowUp()
            }
            guard !self.drawer.isVisible else { return }
            // The owner may have exited or relaunched during a slow AX read.
            // Leave interrupted scans pending and consume only completed ones.
            let previous = self.activeCatalog
            var inventory = self.currentInventory(scanned)
            if current, !check.resolved.isEmpty {
                let blocked = self.pins.identifiers.union(self.managedHidden).union(previous.map(\.bundleID))
                for (app, items) in check.resolved {
                    guard let first = items.first, !app.isTerminated, self.currentOwner(of: first),
                          app.bundleIdentifier == first.bundleID,
                          app.processIdentifier == first.pid, !blocked.contains(first.bundleID),
                          !self.probes.contains(first.pid) else { continue }
                    inventory = inventory.addingUnseenOwners(items, excluding: Set(previous.map(\.pid)))
                }
            }
            // These handles came from an owner's extras bar. The host may
            // omit them even before filtering, especially during launch bursts.
            // Keep them until we commit this batch or the owner exits.
            let retained = Set(previous.filter { $0.isSupplementary && !self.pins.keepsVisible($0.bundleID) }
                .map(\.bundleID)).subtracting(self.awaitingButtons)
            let update = self.selectionUpdate(inventory, previous: previous, deferred: deferred,
                                              retaining: retained, confirming: self.confirmation)
            self.catalog = update.items
            self.confirmation = update.confirm
            ItemPresentation.prime(self.catalog)
            // A sibling may have appeared while this read was in flight.
            // Keep the owner exposed for another read, with a fixed budget
            // so a stream of unrelated launches cannot defer hiding forever.
            let changed = self.appListGeneration != generation
            let partial = update.unresolved || !update.confirm.isEmpty
            let retry = (partial || changed) && self.scanRetries < 2
            // Retire probes only when committing a complete group. A
            // sibling can appear between the initial read and its retry.
            if !retry {
                for item in update.items where !self.awaitingButtons.contains(item.bundleID) {
                    self.probes.discovered(pid: item.pid, bundleID: item.bundleID)
                }
            }
            self.probes.completed(checked)
            if let deadline = self.probes.nextDeadline { self.scheduleFollowUp(at: deadline) }
            self.refreshNeeded = changed || retry
            if retry {
                self.scanRetries += 1
                return
            }
            self.scanRetries = 0
            // Share the timer with launches without extending the
            // original deadline, even when every read stays partial.
            if self.awaitingButtons.isEmpty { self.startupCheckDeadline = 0 }
            if self.startupCheckDeadline > ProcessInfo.processInfo.systemUptime {
                self.scheduleFollowUp(at: self.startupCheckDeadline)
            }
            if self.nativeModeEnabled || Visibility.runningTargets(self.concealedBundles) != self.visibility.hidden {
                self.applySelection()
            } else {
                self.watchHiddenItems()
                // Only a fresh, verified owner extra can establish that a
                // missing native slot belongs to an active menu item.
                var verified: [pid_t: String] = [:]
                for item in inventory.items where item.isSupplementary && self.pins.identifiers.contains(item.bundleID) {
                    verified[item.pid] = item.bundleID
                }
                let missing = self.missingSlots(verified, slots: inventory.slots, live: inventory.live)
                self.refreshGeometry(token: token, verifying: missing)
            }
        }
    }

    @objc private func layoutChanged() {
        ensureButtonVisible()
        if let classic {
            guard phase == .ready || phase == .starting || phase == .opening else { return }
            drawer.close()
            startClassic(classic)
            return
        }
        missingPins.removeAll()
        hiddenGroups.interrupt()
        confirmation.removeAll()
        drawer.close()
        if phase == .opening || phase == .starting || phase == .filtering {
            // Defer geometry and discovery until the active operation
            // commits. A pending press must never be issued a second time.
            queueRefresh()
            return
        }
        if phase == .temporary || phase == .returning {
            queueRefresh()
            if phase == .temporary { endTemporaryIcon() }
            return
        }
        if phase == .clock { applySelection() }
        if phase == .ready {
            refreshGeometry(token: revision)
            queueRefresh()
        }
    }

    // A cached position is only a cheap prefilter. Check the actual clock
    // at mouse-down so a moving meter can never trigger a full reveal.
    private func installClockMonitor() {
        guard !nativeModeEnabled, drawer.usesInteractiveEvents, clockMonitor == nil else { return }
        clockMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self else { return }
            self.handleClockClick(at: event.cgEvent?.location, time: event.timestamp)
        }
    }

    private func handleClockClick(at point: CGPoint?, time: TimeInterval) {
        clockClick &+= 1
        if phase == .clock { applySelection(); return }
        guard phase == .ready, visibility.isFiltering, !drawer.isVisible,
              let point, clocks.contains(where: { $0.contains(point) }),
              let host = lastHost, menuHost == host, AXIsProcessTrusted() else { return }
        let token = revision, sequence = clockClick, generation = appListGeneration
        MenuAccess.read({
            guard BarPolicy.recentClick(time, now: ProcessInfo.processInfo.systemUptime) else { return false }
            return MenuItems.clockHit(at: point)
        }) { [weak self] verified in
            // A display or host change can invalidate this reply while
            // a refresh is queued and before the phase revision changes.
            guard let self, verified, self.revision == token, self.clockClick == sequence,
                  self.appListGeneration == generation, self.menuHost == host, self.lastHost == host,
                  self.phase == .ready, self.visibility.isFiltering, !self.drawer.isVisible, AXIsProcessTrusted(),
                  BarPolicy.recentClick(time, now: ProcessInfo.processInfo.systemUptime) else { return }
            let committed = self.chosenItems.filter { self.visibility.hidden.contains($0.bundleID) }
            self.transition(to: .clock)
            self.visibility.restore()
            self.observeReleasedBar(self.revision, released: Dictionary(grouping: committed, by: \.bundleID))
            self.checkClockExit(self.revision, until: .now() + 3)
        }
    }

    private func trackClockExit() {
        guard phase == .clock, let first = NSScreen.screens.first else { return }
        let cursor = NSEvent.mouseLocation
        if clocks.contains(where: { BarLayout.appKitRect($0, primaryTop: first.frame.maxY).contains(cursor) }) {
            clockReturn?.cancel()
            clockReturn = nil
        } else if clockReturn == nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.phase == .clock else { return }
                self.applySelection()
            }
            clockReturn = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }
    }

    private func checkClockExit(_ token: Int, until deadline: DispatchTime) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self, self.revision == token, self.phase == .clock else { return }
            if DispatchTime.now() >= deadline {
                self.applySelection()
                return
            }
            self.trackClockExit()
            self.checkClockExit(token, until: deadline)
        }
    }

    // Take advantage of a naturally visible bar to retire controls removed
    // by a still-running app. Never reveal icons just to check for removal.
    private func observeReleasedBar(_ token: Int, released: [String: [MenuItemRef]],
                                    confirming: BarInventory<MenuItemRef>.Confirmations = [:]) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.48) { [weak self] in
            guard let self, self.revision == token, self.phase == .clock else { return }
            let owners = Dictionary(self.activeCatalog.map { ($0.pid, $0.bundleID) },
                                    uniquingKeysWith: { first, _ in first })
            self.readReleasedBar(confirming: confirming, verifyingEmpty: owners) { [weak self] snapshot, deferred in
                guard let self, self.revision == token, self.phase == .clock, self.lastHost != nil,
                      self.menuHost == self.lastHost, AXIsProcessTrusted(), snapshot.inventory.live else { return }
                let update = self.selectionUpdate(snapshot.inventory, previous: self.activeCatalog,
                                                  deferred: deferred, confirming: confirming)
                // One missing or inconclusive reading must not unhide an
                // existing group. A new launch or extra slot still needs
                // complete evidence before joining the filter.
                for (id, group) in released where self.awaitingButtons.contains(id) && group.allSatisfy(self.currentOwner) {
                    let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
                    if running.allSatisfy({ app in
                        let pid = app.processIdentifier
                        return group.filter { $0.pid == pid }.count >= max(1, snapshot.inventory.slots[pid, default: 0])
                    }) { self.awaitingButtons.remove(id) }
                }
                self.catalog = update.items
                ItemPresentation.prime(self.catalog)
                if !snapshot.clocks.isEmpty { self.extras = snapshot.system }
                if !update.confirm.isEmpty && confirming.isEmpty {
                    self.observeReleasedBar(token, released: released, confirming: update.confirm)
                }
            }
        }
    }

    private func pause(keepDivider: Bool = false) {
        openAfterDiscovery = false
        transition(to: .paused)
        barChanges.stop()
        stopTracking(keepDivider: keepDivider)
        visibility.restore()
        // Keep the user's request even if releasing a switch needs a retry.
        pausedByUser = true
        guard restoreNative(bestEffort: false) else { enterRecovery(); return }
        drawer.close()
        updateOrganizer()
        updateOverview()
        status.button?.toolTip = L("Tuckbar · All items visible", "Tuckbar · 已显示所有项目")
    }

    @objc private func togglePause() {
        if nativeRecoveryBlocked {
            // Retry Recovery has the same menu action as Resume Hiding.
            start()
        } else if phase == .paused || pausedByUser {
            pausedByUser = false
            start()
        } else {
            pause()
        }
    }

    @objc private func adjustDivider() {
        guard mode == .classic, AXIsProcessTrusted(), let classic else { return }
        pause(keepDivider: true)
        classic.adjustDivider()
        showOverview()
    }

    @objc private func automaticDivider() {
        guard mode == .classic, let classic else { return }
        classic.stop()
        classic.resetDivider()
        start()
    }

    @objc private func toggleLiveIcons() { artwork.enabled.toggle() }

    @objc private func toggleNativeMode(_ sender: NSMenuItem) {
        guard mode == .hosted, !requestingNativeAccess else { return }
        if nativeModeEnabled {
            guard restoreNative(bestEffort: false) else { enterRecovery(); return }
            defaults.set(false, forKey: Self.nativeModeKey)
            nativeSession.resetHolds()
            start()
            return
        }
        guard nativeAccess.hasBookmark else {
            requestNativeAccess(enable: true)
            return
        }
        defaults.set(true, forKey: Self.nativeModeKey)
        nativeHintText = nil
        start()
    }

    private func requestNativeAccess(enable: Bool) {
        guard !requestingNativeAccess else { return }
        requestingNativeAccess = true
        nativeAccess.request { [weak self] granted in
            guard let self else { return }
            self.requestingNativeAccess = false
            guard granted, self.phase != .exiting else { return }
            if enable { self.defaults.set(true, forKey: Self.nativeModeKey) }
            self.nativeHintText = nil
            self.start()
        }
    }

    @objc private func reauthorizeNativeAccess() {
        // The picker atomically replaces the bookmark only after validation.
        // A cancellation must leave recovery and the previous grant intact.
        requestNativeAccess(enable: nativeModeEnabled)
    }

    @objc private func togglePin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, MenuBarPins.canPin(id) else { return }
        pins.toggle(id)
        savePins()
    }

    @objc private func toggleLiveApps() {
        pins.toggleLiveApps()
        savePins()
    }

    private func savePins() {
        defer { updateOrganizer() }
        if classic != nil {
            defaults.set(pins.saved, forKey: MenuBarPins.key)
            if phase == .ready || phase == .opening || phase == .starting {
                drawer.close()
                start()
            }
            return
        }
        let saved = MenuBarPins(saved: defaults.stringArray(forKey: MenuBarPins.key) ?? [])
        probes.notePins(pins, replacing: saved)
        missingPins.removeAll()
        hiddenGroups.interrupt()
        confirmation.removeAll()
        defaults.set(pins.saved, forKey: MenuBarPins.key)
        // Changes made while paused take effect on Resume Hiding. The
        // initial discovery pass also reads the latest selection at commit.
        switch phase {
        case .ready, .opening, .filtering, .clock, .temporary, .returning:
            drawer.close()
            refreshNeeded = true
            scanRetries = 0
            applySelection()
        default:
            break
        }
    }

    private func pinMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let group = menu.addItem(withTitle: L("Keep ChatGPT and WeChat Live in Menu Bar",
                                              "在顶栏保留 ChatGPT 和微信实时图标"),
                                 action: #selector(toggleLiveApps), keyEquivalent: "")
        group.target = self
        group.toolTip = L("Keep the apps’ own buttons visible, including builds that use the Codex identifier.",
                          "保留应用原有的菜单栏按钮，包含使用 Codex 标识符的版本。")
        switch pins.groupState {
        case .off: group.state = .off
        case .mixed: group.state = .mixed
        case .on: group.state = .on
        }

        var names: [String: String] = [:]
        let active = activeCatalog
        let sameHost = !missingPins.isEmpty && lastHost != nil && menuHost == lastHost
        let unavailable = Set(active.filter { $0.isSupplementary && missingPins[$0.pid] == $0.bundleID }.map(\.bundleID))
        for item in active where names[item.bundleID] == nil && MenuBarPins.canPin(item.bundleID) {
            names[item.bundleID] = ItemPresentation.displayName(for: item)
        }
        // A closed or uninstalled app must still be possible to unpin.
        // Resolve names locally so preferences contain bundle IDs alone.
        for id in pins.identifiers where names[id] == nil {
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            names[id] = url?.deletingPathExtension().lastPathComponent ?? id
        }
        let rows = names.sorted { lhs, rhs in
            let order = lhs.value.localizedCaseInsensitiveCompare(rhs.value)
            return order == .orderedSame ? lhs.key < rhs.key : order == .orderedAscending
        }
        let duplicates = Dictionary(grouping: rows, by: { $0.value.lowercased() })
        if !rows.isEmpty { menu.addItem(.separator()) }
        for (id, name) in rows {
            let duplicate = (duplicates[name.lowercased()]?.count ?? 0) > 1
            let title = duplicate ? "\(name) · \(id)" : name
            let option = menu.addItem(withTitle: title, action: #selector(togglePin(_:)), keyEquivalent: "")
            option.target = self
            option.representedObject = id
            option.toolTip = id
            option.state = pins.keepsVisible(id) ? .on : .off
            if phase == .ready, sameHost, option.state == .on, unavailable.contains(id) {
                let note = L("No menu bar button detected", "未检测到顶栏按钮")
                let help = L("Uncheck to use this app in Tuckbar’s drawer.", "取消勾选后可在第二排使用此应用。")
                option.title = "\(title) · \(note)"
                option.toolTip = help
                option.setAccessibilityLabel(option.title)
                option.setAccessibilityHelp(help)
            }
        }
        return menu
    }

    private func showOptions(from sender: NSButton? = nil) {
        guard !showingOptions, phase != .exiting, !requestingNativeAccess else { return }
        clockClick &+= 1
        showingOptions = true
        defer { showingOptions = false }
        openAfterDiscovery = false
        if phase == .opening { finishDirectPress() }
        if phase == .temporary { endTemporaryIcon() }
        let point: NSPoint
        if let sender, let window = sender.window {
            let rect = window.convertToScreen(sender.convert(sender.bounds, to: nil))
            point = NSPoint(x: rect.minX, y: rect.minY)
        } else {
            point = NSEvent.mouseLocation
        }
        drawer.close()
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
            return item
        }
        if !nativeRecoveryBlocked && AXIsProcessTrusted() {
            let organize = add(L("Organize Icons…", "整理图标…"), #selector(showOrganizer), "i")
            organize.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil)
        }
        _ = add(L("About Tuckbar", "关于 Tuckbar"), #selector(showOverview))
        if let classic {
            menu.addItem(withTitle: placementLabel(classic), action: nil, keyEquivalent: "")
        }
        if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.surteesstudios.Bartender").isEmpty {
            _ = add(L("Bartender Is Running…", "Bartender 正在运行…"), #selector(showOverview))
        }
        menu.addItem(.separator())
        let live = add(L("Prefer Live Icons", "优先显示实时图标"), #selector(toggleLiveIcons))
        live.state = artwork.enabled ? .on : .off
        live.toolTip = L("When a live image is unavailable, the row uses a static menu bar symbol or app icon.",
                         "无法获取实时图像时，第二排将显示静态菜单栏图案或应用图标。")
        let pinning = NSMenuItem(title: L("Keep in Menu Bar", "保留在菜单栏"), action: nil, keyEquivalent: "")
        pinning.submenu = pinMenu()
        menu.addItem(pinning)
        if mode == .hosted {
            menu.addItem(.separator())
            let native = add(L("Use macOS Native App Hiding", "使用 macOS 原生应用隐藏"),
                             #selector(toggleNativeMode(_:)))
            native.state = nativeModeEnabled ? .on : .off
            native.toolTip = L("Uses macOS’s per-app menu-bar switches and keeps Apple’s Control Center groups visible.",
                               "使用 macOS 的逐应用菜单栏开关，并保留 Apple 的控制中心分组。")
            if let nativeHintText {
                native.toolTip = nativeHintText
                menu.addItem(withTitle: nativeRecoveryBlocked
                    ? L("Menu bar switches need recovery", "菜单栏开关待恢复")
                    : L("Check native menu bar access", "请检查原生菜单栏访问权限"),
                    action: nil, keyEquivalent: "")
            }
            if nativeModeEnabled || nativeRecoveryBlocked {
                let access = add(L("Choose Control Center Preferences…", "选择控制中心偏好设置…"),
                                 #selector(reauthorizeNativeAccess))
                access.toolTip = L("Choose only the exact Control Center preferences file.",
                                   "只选择指定的控制中心偏好设置文件。")
            }
        }
        if mode == .classic && AXIsProcessTrusted() {
            _ = add(L("Adjust Divider…", "调整分隔线…"), #selector(adjustDivider))
            _ = add(L("Place Divider Automatically", "自动放置分隔线"), #selector(automaticDivider))
            let copy = add(L("Copy Hiding Status", "复制收起状态"), #selector(copyPlacementStatus))
            copy.toolTip = L("Copies only the Tuckbar and macOS versions, placement result and icon totals.",
                             "只复制 Tuckbar 和系统版本、收起结果及图标数量，不含应用名称或未读数。")
        }
        menu.addItem(.separator())
        let pauseTitle = nativeRecoveryBlocked ? L("Retry Recovery", "重试恢复菜单栏开关") :
            (phase == .paused || pausedByUser ? L("Resume Hiding", "恢复隐藏") : L("Show All Items", "显示所有项目"))
        _ = add(pauseTitle, #selector(togglePause))
        menu.addItem(.separator())
        let shortcut = add(L("Toggle Row with ⌃⌥⌘T", "用 ⌃⌥⌘T 切换第二排"), #selector(toggleRowShortcut))
        shortcut.state = rowShortcut.enabled ? .on : (rowShortcut.requested ? .mixed : .off)
        if shortcut.state == .mixed {
            shortcut.title += L(" · Unavailable", " · 暂不可用")
            shortcut.toolTip = L("Turn this off and on to try registering the shortcut again.",
                                 "先取消勾选，再重新勾选，即可重试。")
        } else {
            shortcut.toolTip = L("Press Control–Option–Command–T in any app to open or close the row.",
                                 "在任意应用中按 Control、Option、Command 和 T 即可展开或收起第二排。")
        }
        if #available(macOS 13, *) {
            let login = add(L("Open at Login", "登录时打开"), #selector(toggleLogin))
            login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        }
        menu.addItem(.separator())
        _ = add(L("Quit Tuckbar", "退出 Tuckbar"), #selector(quit), "q")
        menu.popUp(positioning: nil, at: CGPoint(x: point.x - 10, y: point.y - 5), in: nil)
    }

    @objc private func toggleRowShortcut() {
        guard !rowShortcut.setEnabled(!rowShortcut.requested) else { return }
        showHint { $0.showShortcutUnavailable(below: $1) }
    }

    @objc private func toggleLogin() {
        guard #available(macOS 13, *) else { return }
        do {
            let service = SMAppService.mainApp
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default:
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
