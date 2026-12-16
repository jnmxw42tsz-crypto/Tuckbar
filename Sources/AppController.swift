import AppKit
import ApplicationServices
import ServiceManagement

extension MenuItemRef: OwnerExtra {}

extension BarMode {
    @MainActor static var current: Self {
        select(majorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
               hostSupported: TBMenuVisibility.supported)
    }
}

@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private enum Phase {
        case starting, permission, filtering, ready, opening, temporary, returning, clock, paused, failed, unsupported, exiting
    }

    private let defaults: UserDefaults
    private let mode: BarMode
    private var classic: ClassicBar?
    private var classicRow: [MenuItemRef] = []
    private var pins: MenuBarPins
    private var missingPins: [pid_t: String] = [:]
    private let visibility = Visibility()
    private let drawer = Drawer()
    private var status: NSStatusItem!
    private lazy var badges = BadgeCenter(status: status, drawer: drawer)
    private lazy var artwork = LiveArtworkCenter(drawer: drawer, defaults: defaults)
    private var phase: Phase = .starting
    private var revision = 0
    private var catalog: [MenuItemRef] = []
    private var extras: [MenuItemRef] = []
    private var tuckedExtras: [MenuItemRef] = []
    private var clocks: [CGRect] = []
    private var buttons: [CGRect] = []
    private var clockMonitor: Any?
    private var clockReturn: DispatchWorkItem?
    private var rescan: DispatchWorkItem?
    private var permissionCheck: Timer?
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
    private var confirmation = [pid_t: Int]()
    private var scanRetries = 0
    private lazy var barChanges = BarChanges(
        onChange: { [weak self] in self?.queueRefresh() },
        onPoll: { [weak self] in self?.checkHiddenSiblings() }
    )

    private lazy var setup = SetupWindow(
        onCancel: { [weak self] in self?.cancelSetup() },
        onAuthorize: { [weak self] in self?.requestPermission() },
        onRetry: { [weak self] in self?.start() },
        onQuit: { [weak self] in self?.quit() }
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
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if setup.isVisible {
            setup.bringForward()
        } else {
            showOverview()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        transition(to: .exiting)
        stopTracking()
        visibility.restore()
        rescan?.cancel()
        barChanges.stop()
        workspaceObservation?.invalidate()
        permissionCheck?.invalidate()
        drawer.close()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    private func installButton() {
        let key = "NSStatusItem Preferred Position Tuckbar"
        if defaults.object(forKey: key) == nil { defaults.set(1, forKey: key) }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.autosaveName = "Tuckbar"
        status.isVisible = true
        guard let button = status.button else { return }
        button.image = TuckbarMark.menuImage()
        button.toolTip = L("Tuckbar · Click for hidden items", "Tuckbar · 点击展开隐藏的项目")
        button.setAccessibilityLabel("Tuckbar")
        button.setAccessibilityIdentifier("TuckbarButton")
        button.target = self
        button.action = #selector(statusClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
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
                    return
                }
                self.phase = .ready
                self.watchHiddenItems()
                self.openPendingDrawer()
            }, lostAccess: { [weak self] in self?.setUpAccess() })
        }
        drawer.didClose = { [weak self, weak button] in
            button?.highlight(false)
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
        stopTracking()
        barChanges.stop()
        drawer.close()
        visibility.restore()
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
        guard phase != .exiting, phase != .unsupported else { return }
        if AXIsProcessTrusted() {
            if phase == .permission { start() }
        } else if phase != .permission {
            setUpAccess()
        }
    }

    private func start() {
        guard phase != .exiting else { return }
        drawer.close()
        visibility.restore()
        guard mode != .unavailable, status.button != nil, mode == .hosted || classic != nil else {
            transition(to: .unsupported)
            barChanges.stop()
            setup.present(.unsupported)
            return
        }
        guard AXIsProcessTrusted() else { setUpAccess(); return }
        setup.dismiss()
        recentOwners = currentOwners()
        if let classic {
            startClassic(classic)
            return
        }
        probes = PendingMenuProbes()
        barChanges.start()
        readBar()
    }

    private func startClassic(_ classic: ClassicBar) {
        transition(to: .starting)
        classicRow.removeAll()
        badges.stop()
        artwork.stop()
        classic.start(pins: pins)
    }

    private func readBar(attempt: Int = 0, confirming: [pid_t: Int] = [:]) {
        if attempt == 0 {
            missingPins.removeAll()
            hiddenGroups = HiddenMenuGroups()
            probes.notePins(pins)
            placeholderRecovery.begin(recentOwners)
        }
        let token = transition(to: .starting)
        let generation = appListGeneration
        // Wait for MenuBarAgent to lay out items after lifting a filter.
        let delay = [0.18, 0.28, 0.55, 0.8][attempt]
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.revision == token else { return }
            self.readReleasedBar(confirming: confirming) { [weak self] snapshot, deferred in
                guard let self, self.revision == token else { return }
                if !AXIsProcessTrusted() { self.setUpAccess(); return }
                let updates = snapshot.inventory.updating(self.activeCatalog, hidden: deferred, confirming: confirming)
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
                self.scheduleFollowUp()
            }
        }
    }

    @objc private func showOverview() {
        drawer.close()
        if phase == .opening { finishDirectPress() }
        if phase == .temporary { endTemporaryIcon() }
        if setup.isVisible { setup.bringForward(); return }
        guard AXIsProcessTrusted() else { setUpAccess(); return }
        let icons = ItemPresentation.row(chosenItems + tuckedExtras).map(\.icon)
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.surteesstudios.Bartender").isEmpty
        setup.present(.overview(icons, bartenderRunning: running, paused: phase == .paused,
                                compatibilityNote: compatibilityNote))
    }

    private var compatibilityNote: String? {
        guard let classic else { return nil }
        if mode == .mirror {
            return L("This system supports the second row only. Original icons stay in the menu bar.",
                     "当前系统仅提供第二排，原图标保留在菜单栏中。")
        }
        if classic.isAdjusting {
            return L("Command-drag the divider to the right of the icons to hide. Keep Tuckbar, pinned apps and meters to its right. Then choose Resume Hiding.",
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
        if phase == .permission, AXIsProcessTrusted() { start(); return }
        if phase == .permission || phase == .failed || phase == .unsupported { NSApp.terminate(nil) }
    }

    private func showFailure() {
        openAfterDiscovery = false
        transition(to: .failed)
        stopTracking()
        barChanges.stop()
        drawer.close()
        visibility.restore()
        setup.present(.failure(L(
            "macOS couldn't update the menu bar. All items have been released. Try again or quit Tuckbar.",
            "macOS 未能更新菜单栏，已恢复显示所有项目。请重试或退出 Tuckbar。"
        )))
    }

    // Keep native exceptions in discovery so unpinning needs no new launch.
    // Only the hidden subset participates in the drawer and badge tracking.
    private var activeCatalog: [MenuItemRef] {
        catalog.filter { item in
            guard let app = NSRunningApplication(processIdentifier: item.pid), !app.isTerminated,
                  app.bundleIdentifier == item.bundleID else { return false }
            return !BarPolicy.nativeMeter(item.bundleID)
        }
    }

    private var chosenItems: [MenuItemRef] {
        if classic != nil {
            return classicRow.filter {
                !pins.keepsVisible($0.bundleID) && $0.classic?.isCurrent(pid: $0.pid, id: $0.bundleID) == true
            }
        }
        return activeCatalog.filter { !pins.keepsVisible($0.bundleID) }
    }

    private func watchHiddenItems() {
        let items = chosenItems
        badges.watch(items)
        artwork.watch(items)
        guard badges.values.isEmpty else { return }
        if mode == .classic, items.isEmpty, let classic, classic.placement != .empty {
            status.button?.toolTip = "Tuckbar · " + placementLabel(classic)
        } else if !items.isEmpty {
            status.button?.toolTip = L("Tuckbar · Click for hidden items", "Tuckbar · 点击展开隐藏的项目")
        } else if pins.identifiers.isEmpty {
            status.button?.toolTip = L("Tuckbar · Click for overview", "Tuckbar · 点击查看概览")
        } else {
            status.button?.toolTip = L("Tuckbar · Click for options", "Tuckbar · 点击打开选项")
        }
    }

    private func stopTracking(keepDivider: Bool = false) {
        classic?.stop(keepDivider: keepDivider)
        classicRow.removeAll()
        followUp?.cancel()
        followUp = nil
        followUpDeadline = 0
        probes = PendingMenuProbes()
        missingPins.removeAll()
        siblingCheckDue = false
        hiddenSweep = MenuOwnerSweep()
        hiddenGroups = HiddenMenuGroups()
        visibleSweep = MenuOwnerSweep()
        badges.stop()
        artwork.stop()
    }

    private var concealedBundles: Set<String> {
        var ids = Set(chosenItems.map(\.bundleID))
        // An existing Bartender installation can contribute its own dividers.
        // They return automatically when this temporary filter is released.
        if !ids.isEmpty { ids.insert("com.surteesstudios.Bartender") }
        return ids
    }

    private func applySelection() {
        guard phase != .exiting else { return }
        guard AXIsProcessTrusted() else { setUpAccess(); return }
        let token = transition(to: .filtering)
        let bundles = concealedBundles
        visibility.apply(bundles, keeping: pins) { [weak self] success in
            guard let self, self.revision == token else { return }
            guard success else { self.showFailure(); return }
            self.phase = .ready
            self.watchHiddenItems()
            if self.visibility.isFiltering {
                self.installClockMonitor()
                self.tuckedExtras = self.extras
                self.refreshGeometry(token: token)
            } else {
                self.tuckedExtras = []
            }
            if self.refreshNeeded { self.scheduleRefresh() }
            self.openPendingDrawer()
        }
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
        let controls = extras
        let generation = appListGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.revision == token else { return }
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
                self.buttons = frames
                self.clocks = clockFrames
                self.tuckedExtras = controls.filter { !visible.contains($0.bundleID) }
                if !missing.isEmpty, self.appListGeneration == generation {
                    self.missingPins = self.missingSlots(missing, slots: slots, live: live)
                }
            }
        }
    }

    @objc private func statusClicked() {
        if setup.isVisible {
            guard setup.isOverview else { setup.bringForward(); return }
            setup.dismiss()
        }
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.intersection([.control, .option]).isEmpty == false {
            showOptions()
            return
        }
        if drawer.isVisible { drawer.close(); return }
        if phase == .paused { showOptions(); return }
        if phase == .temporary {
            openAfterDiscovery = true
            endTemporaryIcon()
            return
        }
        if phase == .returning {
            openAfterDiscovery = true
            showHint { $0.showReturnPending(below: $1) }
            return
        }
        if phase == .opening { finishDirectPress() }
        if phase == .clock { applySelection() }
        if phase == .permission || phase == .failed || phase == .unsupported {
            start()
            return
        }
        if phase == .starting || phase == .filtering || classic?.isDrawerSafe == false {
            openAfterDiscovery.toggle()
            return
        }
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
            if pins.identifiers.isEmpty || (mode == .classic && !catalog.isEmpty) { showOverview() }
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
        drawer.show(ItemPresentation.row(entries + tuckedExtras), below: anchor, open: { [weak self] item, secondary in
            self?.activate(item, secondary: secondary)
        }, options: { [weak self] sender in self?.showOptions(from: sender) }, reveal: reveal)
        drawer.updateBadges(badges.values)
        artwork.open(entries)
    }

    private func activate(_ item: MenuItemRef, secondary: Bool) {
        drawer.close()
        guard AXIsProcessTrusted() else { setUpAccess(); return }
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
        if result == .unsupported, mode == .hosted, !item.isSystem {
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
              visibility.hidden.contains(item.bundleID), !pins.keepsVisible(item.bundleID),
              visibility.temporaryBundle == nil, let host = menuHost, lastHost == host else { return false }
        let candidates = activeCatalog.filter { $0.bundleID == item.bundleID }
        let owners = NSRunningApplication.runningApplications(withBundleIdentifier: item.bundleID)
            .filter { !$0.isTerminated }
        return candidates.count == 1 && candidates[0].sameElement(as: item) &&
               owners.count == 1 && owners[0].processIdentifier == item.pid
    }

    private func showHint(_ show: (MenuHint, BarAnchor) -> Void) {
        guard let anchor = BarAnchor.current(button: status.button, hostFrames: buttons) else { return }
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

    private func revealOriginal(_ item: MenuItemRef) {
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
        // Keep a hard deadline even if discovery is busy. No timeout may
        // start another press or fall back to releasing the whole bar.
        let deadline = DispatchTime.now() + 4
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self, self.revision == token else { return }
            self.endTemporaryIcon(unavailable: name)
        }
        activationWatchdog = watchdog
        DispatchQueue.main.asyncAfter(deadline: deadline, execute: watchdog)
        let appID = item.bundleID
        // A second icon may have appeared since the row was populated.
        // Verify the only owner again before changing the host filter.
        MenuAccess.read({
            MenuItems.canIsolate(item)
        }) { [weak self] single in
            guard let self, self.revision == token else { return }
            guard single, DispatchTime.now() < deadline, self.canReveal(item) else {
                self.endTemporaryIcon(unavailable: name)
                return
            }
            self.visibility.revealTemporarily(appID) { [weak self] success in
                guard let self, self.revision == token else { return }
                guard success, self.visibility.temporaryBundle == appID else {
                    self.endTemporaryIcon(unavailable: name)
                    return
                }
                self.checkTemporaryIcon(item, name: name, token: token, attempt: 0)
            }
        }
    }

    private func checkTemporaryIcon(_ item: MenuItemRef, name: String, token: Int, attempt: Int) {
        let hidden = visibility.hidden
        let delay = [0.06, 0.12, 0.25, 0.4]
        DispatchQueue.main.asyncAfter(deadline: .now() + delay[attempt]) { [weak self] in
            guard let self, self.revision == token else { return }
            MenuAccess.read({
                MenuItems.temporaryFrames(for: item, keepingHidden: hidden)
            }) { [weak self] frames in
                guard let self, self.revision == token else { return }
                guard AXIsProcessTrusted() else { self.setUpAccess(); return }
                guard self.menuHost == self.lastHost, self.visibility.temporaryBundle == item.bundleID,
                      self.activeCatalog.contains(where: { item.sameElement(as: $0) }) else {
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
                    if attempt + 1 < delay.count {
                        self.checkTemporaryIcon(item, name: name, token: token, attempt: attempt + 1)
                    } else {
                        self.endTemporaryIcon(unavailable: name)
                    }
                    return
                }
                self.watchTemporaryIcon(usable, name: name, token: token)
            }
        }
    }

    private func watchTemporaryIcon(_ frames: [CGRect], name: String, token: Int) {
        temporaryFrames = frames
        scheduleTemporaryReturn(after: 12, token: token)
        guard drawer.usesInteractiveEvents else { return }
        showHint { $0.showTemporary(name: name, below: $1) }
        // Only react to clicks begun after the icon appeared. In particular,
        // the mouse-up of the initial Option-click must not dismiss it.
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown,
                                           .leftMouseUp, .rightMouseUp, .otherMouseUp]
        var pressed = Set<Int>()
        temporaryMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self, self.revision == token, let point = event.cgEvent?.location else { return }
            if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
                pressed.insert(event.buttonNumber)
                self.hint?.close()
                self.scheduleTemporaryReturn(after: 30, token: token)
            } else if pressed.remove(event.buttonNumber) != nil {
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
        let hidden = visibility.hidden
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
        let token = revision, hidden = visibility.hidden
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
        let token = transition(to: .returning)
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
        if visibility.isFiltering { installClockMonitor() }
        if refreshNeeded { scheduleRefresh() }
    }

    private var menuHost: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier
    }

    @objc private func appActivated() {
        if drawer.isVisible { drawer.close() }
    }

    private func appsChanged() {
        guard phase != .exiting else { return }
        let owners = currentOwners()
        if let classic {
            guard owners != recentOwners else { return }
            // A new extra can be created behind a wide divider before it has
            // a usable AX button. Recheck with the original slots visible.
            let addedOwner = !owners.isSubset(of: recentOwners)
            recentOwners = owners
            if addedOwner && mode == .classic && (phase == .ready || phase == .starting || phase == .opening) {
                drawer.close()
                classicRow.removeAll()
                badges.stop()
                artwork.stop()
                if phase == .ready { phase = .starting }
            }
            classic.refresh(protectNewOwner: addedOwner)
            return
        }
        guard owners != recentOwners || menuHost != lastHost else { return }
        if let item = temporaryOwner, !owners.contains(item.pid) || menuHost != lastHost ||
            NSRunningApplication.runningApplications(withBundleIdentifier: item.bundleID)
                .filter({ !$0.isTerminated }).map(\.processIdentifier) != [item.pid] {
            endTemporaryIcon()
        }
        // Any newly launched app can publish its extras after the host's
        // first update. Ask only new owners, keeping the filter in place.
        probes.retain(owners)
        placeholderRecovery.retain(owners)
        if phase != .permission, phase != .unsupported, phase != .failed, phase != .paused {
            for pid in owners.subtracting(recentOwners) {
                guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
                      let id = app.bundleIdentifier, let url = app.bundleURL else { continue }
                probes.add(pid: pid, bundleID: id, url: url)
            }
            scheduleFollowUp()
        }
        recentOwners = owners
        let prior = catalog.count
        catalog = activeCatalog
        if catalog.count != prior, phase == .ready || phase == .opening || phase == .filtering {
            watchHiddenItems()
        }
        queueRefresh()
    }

    private func currentOwners() -> Set<pid_t> {
        if classic != nil {
            return Set(NSWorkspace.shared.runningApplications.filter(ClassicBar.monitors).map(\.processIdentifier))
        }
        return Set(NSWorkspace.shared.runningApplications.compactMap { app in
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
            guard self.phase != .exiting, self.phase != .paused, self.phase != .permission else { return }
            self.queueRefresh()
        }
        followUp = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (scheduled - now), execute: work)
    }

    private func scheduleRefresh() {
        guard rescan == nil, !refreshInFlight, phase == .ready else { return }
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
        if menuHost != lastHost {
            visibility.restore()
            readBar()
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
        guard phase == .ready, visibility.isFiltering, !checkingSiblings, AXIsProcessTrusted() else { return }
        // Keep keyboard focus and click targets stable while the row is open.
        siblingCheckDue = refreshInFlight || drawer.isVisible
        guard !siblingCheckDue else { return }
        var owners: [pid_t: String] = [:]
        for item in chosenItems where visibility.hidden.contains(item.bundleID) {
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
            guard let next = self.hiddenGroups.updating(previous, complete: extras, requested: requested) else { return }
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
            return host.recheckingExtras(needed, selected: selected) { pid, id in
                MenuItems.supplementaryItems(for: [pid: id], skipping: [], budget: 0.1)
            }
        }
    }

    private func visibleOwnerCheck(_ items: [MenuItemRef], confirming: [pid_t: Int]) -> VisibleOwnerCheck {
        let previous = items.filter { $0.isSupplementary || pins.keepsVisible($0.bundleID) }
        let owners = Dictionary(previous.map { ($0.pid, $0.bundleID) }, uniquingKeysWith: { first, _ in first })
        return VisibleOwnerCheck(previous: previous, selected: visibleSweep.next(owners, confirming: Set(confirming.keys)))
    }

    private func readReleasedBar(confirming: [pid_t: Int],
                                 _ receive: @escaping @MainActor (BarSnapshot, Set<String>) -> Void) {
        let check = visibleOwnerCheck(activeCatalog, confirming: confirming)
        MenuAccess.read({
            var snapshot = MenuAccess.snapshot()
            let result = check.apply(snapshot.inventory)
            snapshot.inventory = result.inventory
            return (snapshot, result.deferred)
        }) { snapshot, deferred in receive(snapshot, deferred) }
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
                                                         budget: min(0.18, remaining), requireComplete: true)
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
        let excluded = pins.identifiers.union(visibility.hidden).union(existing.map(\.bundleID))
        let lastAttempt = scanRetries >= 2
        let visible = visibleOwnerCheck(existing.filter { pins.keepsVisible($0.bundleID) }, confirming: confirmation)
        MenuAccess.read({
            let (host, placeholders) = MenuItems.withSnapshot {
                (MenuAccess.inventory(), MenuItems.placeholderOnlyOwners())
            }
            let skip = known.union(host.items.map(\.pid))
            var checked: [PendingMenuProbes.Request] = []
            var extras: [MenuItemRef] = []
            let deadline = ProcessInfo.processInfo.systemUptime + 0.45
            for request in pending where !skip.contains(request.pid) {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0.08 else { break }
                extras += MenuItems.supplementaryItems(for: [request.pid: request.bundleID], skipping: [],
                                                       budget: min(0.18, remaining))
                checked.append(request)
            }
            let result = visible.apply(host.addingUnseenOwners(extras, excluding: known))
            let check = PlaceholderCheck(recovery, owners: placeholders, inventory: result.inventory,
                                         known: known.union(placeholders.keys.filter(launches.contains)),
                                         excluding: excluded, deadline: lastAttempt ? deadline : nil)
            return (result.inventory, result.deferred, checked, check)
        }) { [weak self] scanned, deferred, checked, check in
            guard let self else { return }
            defer { self.finishRefresh() }
            let current = !check.sample.isEmpty && self.revision == token && !self.drawer.isVisible &&
                self.appListGeneration == generation && self.lastHost != nil && self.menuHost == self.lastHost &&
                AXIsProcessTrusted()
            self.placeholderRecovery.completed(check.attempted, observing: current ? check.sample : [:])
            // Share the timer only after spending an attempt and only for
            // owners still waiting for a first turn. Failure never loops.
            if !check.attempted.isEmpty && self.placeholderRecovery.hasUntriedOwners {
                self.scheduleFollowUp()
            }
            guard self.revision == token, !self.drawer.isVisible else { return }
            // The owner may have exited or relaunched during a slow AX read.
            // Leave interrupted scans pending and consume only completed ones.
            let previous = self.activeCatalog
            var inventory = scanned
            if current, !check.resolved.isEmpty {
                let blocked = self.pins.identifiers.union(self.visibility.hidden).union(previous.map(\.bundleID))
                for (app, items) in check.resolved {
                    guard let first = items.first, !app.isTerminated, app.bundleIdentifier == first.bundleID,
                          app.processIdentifier == first.pid, !blocked.contains(first.bundleID),
                          !self.probes.contains(first.pid) else { continue }
                    inventory = inventory.addingUnseenOwners(items, excluding: Set(previous.map(\.pid)))
                }
            }
            for item in previous + inventory.items {
                self.probes.discovered(pid: item.pid, bundleID: item.bundleID)
            }
            self.probes.completed(checked)
            if let deadline = self.probes.nextDeadline { self.scheduleFollowUp(at: deadline) }
            // These handles came from an owner's extras bar. The host may
            // omit them even before filtering, especially during launch bursts.
            // Keep them until we commit this batch or the owner exits.
            let retained = Set(previous.filter { $0.isSupplementary && !self.pins.keepsVisible($0.bundleID) }
                .map(\.bundleID))
            let update = inventory.updating(previous, hidden: self.visibility.hidden.union(retained).union(deferred),
                                            confirming: self.confirmation)
            self.catalog = update.items
            self.confirmation = update.confirm
            ItemPresentation.prime(self.catalog)
            // A sibling may have appeared while this read was in flight.
            // Keep the owner exposed for another read, with a fixed budget
            // so a stream of unrelated launches cannot defer hiding forever.
            let changed = self.appListGeneration != generation
            let partial = update.unresolved || !update.confirm.isEmpty
            let retry = (partial || changed) && self.scanRetries < 2
            self.refreshNeeded = changed || retry
            if retry {
                self.scanRetries += 1
                return
            }
            self.scanRetries = 0
            if self.concealedBundles.intersection(Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))) != self.visibility.hidden {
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
        if let classic {
            guard phase == .ready || phase == .starting || phase == .opening else { return }
            drawer.close()
            startClassic(classic)
            return
        }
        missingPins.removeAll()
        hiddenGroups.interrupt()
        drawer.close()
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
        guard drawer.usesInteractiveEvents, clockMonitor == nil else { return }
        clockMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self else { return }
            self.clockClick &+= 1
            if self.phase == .clock { self.applySelection(); return }
            guard self.phase == .ready, self.visibility.isFiltering, !self.drawer.isVisible,
                  let point = event.cgEvent?.location, self.clocks.contains(where: { $0.contains(point) })
            else { return }
            let token = self.revision
            let sequence = self.clockClick
            let time = event.timestamp
            MenuAccess.read({
                guard BarPolicy.recentClick(time, now: ProcessInfo.processInfo.systemUptime) else { return false }
                return MenuItems.clockHit(at: point)
            }) { [weak self] verified in
                guard let self, verified, self.revision == token, self.clockClick == sequence,
                      self.phase == .ready, self.visibility.isFiltering, !self.drawer.isVisible,
                      BarPolicy.recentClick(time, now: ProcessInfo.processInfo.systemUptime) else { return }
                self.transition(to: .clock)
                self.visibility.restore()
                self.observeReleasedBar(self.revision)
                self.checkClockExit(self.revision, until: .now() + 3)
            }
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
    private func observeReleasedBar(_ token: Int, confirming: [pid_t: Int] = [:]) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.48) { [weak self] in
            guard let self, self.revision == token, self.phase == .clock else { return }
            self.readReleasedBar(confirming: confirming) { [weak self] snapshot, deferred in
                guard let self, self.revision == token, self.phase == .clock,
                      snapshot.inventory.live else { return }
                let update = snapshot.inventory.updating(self.activeCatalog, hidden: deferred, confirming: confirming)
                if !snapshot.inventory.items.isEmpty || self.catalog.isEmpty {
                    self.catalog = update.items
                    ItemPresentation.prime(self.catalog)
                }
                if !snapshot.clocks.isEmpty { self.extras = snapshot.system }
                if !update.confirm.isEmpty && confirming.isEmpty {
                    self.observeReleasedBar(token, confirming: update.confirm)
                }
            }
        }
    }

    private func pause(keepDivider: Bool = false) {
        openAfterDiscovery = false
        transition(to: .paused)
        stopTracking(keepDivider: keepDivider)
        visibility.restore()
        drawer.close()
        status.button?.toolTip = L("Tuckbar · All items visible", "Tuckbar · 已显示所有项目")
    }

    @objc private func togglePause() {
        if phase == .paused {
            if classic != nil { start() } else { readBar() }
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
        if mode == .classic && AXIsProcessTrusted() {
            _ = add(L("Adjust Divider…", "调整分隔线…"), #selector(adjustDivider))
            _ = add(L("Place Divider Automatically", "自动放置分隔线"), #selector(automaticDivider))
            let copy = add(L("Copy Hiding Status", "复制收起状态"), #selector(copyPlacementStatus))
            copy.toolTip = L("Copies only the Tuckbar and macOS versions, placement result and icon totals.",
                             "只复制 Tuckbar 和系统版本、收起结果及图标数量，不含应用名称或未读数。")
        }
        menu.addItem(.separator())
        _ = add(phase == .paused ? L("Resume Hiding", "恢复隐藏") : L("Show All Items", "显示所有项目"),
                #selector(togglePause))
        if #available(macOS 13, *) {
            menu.addItem(.separator())
            let login = add(L("Open at Login", "登录时打开"), #selector(toggleLogin))
            login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        }
        menu.addItem(.separator())
        _ = add(L("Quit Tuckbar", "退出 Tuckbar"), #selector(quit), "q")
        menu.popUp(positioning: nil, at: CGPoint(x: point.x - 10, y: point.y - 5), in: nil)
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
