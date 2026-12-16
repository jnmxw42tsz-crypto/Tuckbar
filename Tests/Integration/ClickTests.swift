
// Opt-in GUI test. Append this file to AppController.swift and omit main.swift.
// Pass the executable printed by Tests/Fixtures/build-click.sh. Never dispatch
// a request to a button identified only by position, label or bundle name.
// TUCKBAR_CHECK_TEMPORARY_ICON=1 also checks the original-icon gesture.
private let temporaryCheck = ProcessInfo.processInfo.environment["TUCKBAR_CHECK_TEMPORARY_ICON"]
private let checkTemporaryClick = temporaryCheck == "1" || temporaryCheck == "only"

private struct ClickFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

private func checkClick(_ ok: Bool, _ reason: String) throws {
    if !ok { throw ClickFailure(reason) }
}

private func clickWait(_ seconds: Double = 0.05) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}

@MainActor
private final class ClickHelper {
    let process = Process()
    let id: String
    private let input = Pipe()
    private let output = Pipe()
    private var data = Data()
    var pid: pid_t { process.processIdentifier }
    var events: [String] { String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init) }

    init(_ role: String, directory: URL) throws {
        id = "local.tuckbar.\(role)"
        let name = "Tuckbar\(role)"
        let app = directory.appendingPathComponent("\(name).app")
        let executable = app.appendingPathComponent("Contents/MacOS/\(name)")
        guard let bundle = Bundle(url: app), bundle.bundleIdentifier == id,
              bundle.executableURL?.standardizedFileURL == executable.standardizedFileURL,
              NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
        else { throw ClickFailure("Missing or already running \(role).") }
        process.executableURL = executable
        process.arguments = ["--managed"]
        process.standardInput = input
        process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.data.append(chunk) }
        }
    }

    func verifyOwner() throws {
        guard process.isRunning, let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated, app.bundleIdentifier == id,
              app.executableURL?.resolvingSymlinksInPath() == process.executableURL?.resolvingSymlinksInPath()
        else { throw ClickFailure("Fixture process identity changed.") }
    }

    func send(_ text: String) throws {
        try verifyOwner()
        try input.fileHandleForWriting.write(contentsOf: Data("\(text)\n".utf8))
    }

    func waitFor(_ line: String, after count: Int, seconds: Double = 3) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while process.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
            if events.dropFirst(count).contains(line) { return }
            await clickWait()
        }
        throw ClickFailure("Fixture did not report \(line).")
    }

    func arm(_ mode: String) async throws -> Int {
        let previous = events.count
        try send(mode)
        try await waitFor("armed \(mode)", after: previous)
        return previous + 1
    }

    func stop() {
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
    }
}

@MainActor
private final class ClickRun {
    let target: ClickHelper
    let sentinel: ClickHelper
    let controller: AppController
    let suite = "local.tuckbar.ClickQA.\(UUID().uuidString)"
    private let defaults: UserDefaults
    private var finishing = false

    init(path: String) throws {
        let executable = URL(fileURLWithPath: path).standardizedFileURL
        var directory = executable
        for _ in 0..<4 { directory.deleteLastPathComponent() }
        target = try ClickHelper("ClickFixture", directory: directory)
        sentinel = try ClickHelper("ClickSentinel", directory: directory)
        try checkClick(target.process.executableURL?.standardizedFileURL == executable, "Unexpected executable path.")
        guard let isolated = UserDefaults(suiteName: suite) else { throw ClickFailure("No isolated defaults suite.") }
        defaults = isolated
        if checkTemporaryClick {
            isolated.set([suite + ".UnrelatedPin"], forKey: MenuBarPins.key)
        }
        controller = AppController(defaults: isolated)
    }

    func execute() async throws {
        try sentinel.process.run()
        try target.process.run()
        try await sentinel.waitFor("ready", after: 0, seconds: 5)
        try await target.waitFor("ready", after: 0, seconds: 5)
        try target.verifyOwner()
        try sentinel.verifyOwner()
        try await controller.checkDirectClicks(target: target, sentinel: sentinel, suite: suite)
        try checkClick(sentinel.events == ["ready"], "Sentinel received an action.")
    }

    func finish(_ code: Int32) async {
        guard !finishing else { return }
        finishing = true
        controller.closeClickTest()
        target.stop()
        sentinel.stop()
        await clickWait(0.35)
        for helper in [target, sentinel] where helper.process.isRunning { helper.process.terminate() }
        defaults.removePersistentDomain(forName: suite)
        fflush(stdout)
        exit(code)
    }
}

@main
private enum ClickTests {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().elementsEqual(["--check-availability"]) {
            let supported = Bundle.main.bundleIdentifier == "local.tuckbar.ClickQA" &&
                AXIsProcessTrusted() && BarMode.current == .hosted
            print(supported ? "Hosted Click QA is available." : "Hosted Click QA unavailable. No helpers started.")
            exit(supported ? 0 : 2)
        }
        guard CommandLine.arguments.count == 2, Bundle.main.bundleIdentifier == "local.tuckbar.ClickQA",
              AXIsProcessTrusted(), BarMode.current == .hosted,
              NSRunningApplication.runningApplications(withBundleIdentifier: "local.tuckbar.MenuDrawer").isEmpty
        else {
            print("Click QA requires a hosted menu bar, its own trusted test bundle, the fixture executable and no running Tuckbar.")
            exit(2)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        do {
            let run = try ClickRun(path: CommandLine.arguments[1])
            Task { @MainActor in
                await clickWait(55)
                print("Click QA timed out.")
                await run.finish(1)
            }
            Task { @MainActor in
                do {
                    try await run.execute()
                    print("Click QA passed on macOS \(ProcessInfo.processInfo.operatingSystemVersionString).")
                    await run.finish(0)
                } catch {
                    print("Click QA failed. \(error)")
                    await run.finish(1)
                }
            }
            withExtendedLifetime(run) { app.run() }
        } catch {
            print("Click QA could not start. \(error)")
            exit(2)
        }
    }
}

private extension AppController {
    func closeClickTest() {
        transition(to: .exiting)
        drawer.close()
        visibility.restore()
        if let status { NSStatusBar.system.removeStatusItem(status) }
    }

    // Query fresh host membership on the production serial queue. A missing
    // or incomplete bar is never counted as evidence that the sentinel stayed hidden.
    func clickHost(_ target: pid_t, _ sentinel: pid_t) async -> (live: Bool, target: Int, sentinel: Int) {
        await withCheckedContinuation { continuation in
            MenuAccess.read({
                MenuItems.withSnapshot {
                    let counts = MenuItems.slotCounts()
                    return (MenuItems.hasLiveBar(), counts[target] ?? 0, counts[sentinel] ?? 0)
                }
            }) { result in continuation.resume(returning: result) }
        }
    }

    // Both verification and discovery must refer to the same layout. A host
    // slot can be a collapsed placeholder without an actionable control.
    func clickBaseline(_ target: ClickHelper, _ sentinel: ClickHelper) async -> (MenuItemRef?, String) {
        let pid = target.pid, id = target.id, other = sentinel.pid, otherID = sentinel.id
        return await withCheckedContinuation { continuation in
            MenuAccess.read({
                MenuItems.withSnapshot { () -> (MenuItemRef?, String) in
                    let slots = MenuItems.slotCounts()
                    guard MenuItems.hasLiveBar() else { return (nil, "The host did not supply a complete live layout.") }
                    guard slots[pid] == 1, slots[other] == 1 else {
                        return (nil, "Expected one native slot per fixture.")
                    }
                    let controls = MenuItems.scan()
                    let targets = controls.filter { $0.pid == pid && $0.bundleID == id }
                    let sentinels = controls.filter { $0.pid == other && $0.bundleID == otherID }
                    guard targets.count == 1, let target = targets.first, sentinels.count == 1,
                          let sibling = sentinels.first, !target.frame.isEmpty, !sibling.frame.isEmpty,
                          !target.frame.intersects(sibling.frame) else {
                        return (nil, "The host registered both fixtures without two distinct usable controls. Check menu bar space.")
                    }
                    guard target.identifier == "ClickTarget", sibling.identifier == "ClickSentinel" else {
                        return (nil, "Unexpected fixture identifier.")
                    }
                    return (target, "")
                }
            }) { continuation.resume(returning: $0) }
        }
    }

    func checkDirectClicks(target: ClickHelper, sentinel: ClickHelper, suite: String) async throws {
        // Do not start the usual application delegate, discovery monitors or
        // preferences. The test catalog contains exactly one verified button.
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = TuckbarMark.menuImage()
        drawer.prepareForTesting()
        artwork.enabled = false
        let pid = target.pid, id = target.id
        let until = ProcessInfo.processInfo.systemUptime + 7
        var failure = "Fixture controls were unavailable."
        repeat {
            let (button, reason) = await clickBaseline(target, sentinel)
            if let button { catalog = [button]; break }
            failure = reason
            await clickWait(0.15)
        } while ProcessInfo.processInfo.systemUptime < until
        guard catalog.count == 1, let selected = catalog.first else {
            throw ClickFailure(failure)
        }
        try target.verifyOwner()
        try sentinel.verifyOwner()
        print("Both native controls resolved in separate positions.")
        var baseline: [String: [String]] = [:]
        for kind in ["menu", "popover"] where temporaryCheck != "only" {
            let start = try await target.arm(kind)
            try target.send("native")
            try await target.waitFor("closed \(kind)", after: start)
            await clickWait(0.25)
            let events = Array(target.events.dropFirst(start))
            try checkClick(events == ["primary", "opened \(kind)", "closed \(kind)"], "Native \(kind) events \(events)")
            baseline[kind] = events
            print("Native \(kind) opened once.")
        }

        let hidden: Set<String> = [id, sentinel.id]
        let applied = await withCheckedContinuation { continuation in
            visibility.apply(hidden, keeping: pins) { continuation.resume(returning: $0) }
        }
        try checkClick(applied && visibility.hidden == hidden, "Could not isolate the two fixture bundles.")
        let settling = ProcessInfo.processInfo.systemUptime + 4
        var emptyReads = 0
        repeat {
            let host = await clickHost(pid, sentinel.pid)
            emptyReads = host.live && host.target == 0 && host.sentinel == 0 ? emptyReads + 1 : 0
            if emptyReads >= 3 { break }
            await clickWait()
        } while ProcessInfo.processInfo.systemUptime < settling
        try checkClick(emptyReads >= 3, "Fixture buttons did not leave the host after filtering.")
        phase = .ready
        for kind in ["menu", "popover", "secondary", "long"] where temporaryCheck != "only" {
            let start = try await target.arm(kind)
            try target.verifyOwner()
            try sentinel.verifyOwner()
            try checkClick(phase == .ready && chosenItems.count == 1 && chosenItems[0].sameElement(as: selected),
                           "Fixture identity changed before \(kind).")
            let before = await clickHost(pid, sentinel.pid)
            try checkClick(before.target == 0 && before.sentinel == 0, "Fixture visible before \(kind).")
            showDrawer()
            try checkClick(drawer.isVisible, "No drawer for \(kind).")
            try clickDrawerButton(selected, secondary: kind == "secondary")
            try checkClick(!drawer.isVisible, "The drawer did not close after \(kind).")
            let startTime = ProcessInfo.processInfo.systemUptime
            var reads = 0, incomplete = 0, during = 0
            var hints = Set<ObjectIdentifier>()
            var closed: TimeInterval?
            repeat {
                let host = await clickHost(pid, sentinel.pid)
                try checkClick(visibility.isFiltering && visibility.hidden == hidden &&
                               host.sentinel == 0 && host.target == 0, "Host revealed an item during \(kind).")
                if host.live { reads += 1 } else { incomplete += 1 }
                let visibleHints = NSApp.windows.filter { $0.isVisible && $0.level == .floating && $0.ignoresMouseEvents }
                hints.formUnion(visibleHints.map(ObjectIdentifier.init))
                let events = target.events.dropFirst(start)
                let open = events.contains { $0.hasPrefix("opened ") } && !events.contains { $0.hasPrefix("closed ") }
                if host.live && (open || !visibleHints.isEmpty) { during += 1 }
                let now = ProcessInfo.processInfo.systemUptime
                if events.contains(where: { $0.hasPrefix("closed ") }) {
                    closed = closed ?? now
                }
                // Watch past the click deadline for a delayed primary action.
                let settled = kind != "secondary" || now - startTime > MenuAccess.pressTimeout + 0.35
                if let closed, now - closed > 0.35, phase == .ready, settled { break }
                if now - startTime > 5.5 { break }
                await clickWait(0.035)
            } while true
            let events = Array(target.events.dropFirst(start))
            print("Drawer \(kind) events \(events), host samples \(reads), during \(during), incomplete \(incomplete), hints \(hints.count).")
            fflush(stdout)
            try checkClick(closed != nil && phase == .ready && reads >= 2 && during > 0, "Incomplete \(kind) observation.")
            try checkClick(hint == nil && hints.isEmpty, "Unexpected \(kind) hint.")
            if kind == "long" {
                guard let line = events.first(where: { $0.hasPrefix("duration ") }),
                      let duration = Int(line.dropFirst(9)), duration > Int(MenuAccess.pressTimeout * 1000)
                else { throw ClickFailure("Menu closed before the press deadline.") }
                try checkClick(events == ["primary", "opened menu", line, "closed menu"], "Long menu opened twice.")
            } else if kind == "secondary" {
                try checkClick(events == ["secondary", "opened secondary", "closed secondary"],
                               "Right-click must open the secondary menu once without a primary action.")
            } else {
                try checkClick(events == baseline[kind], "Unexpected dispatch for \(kind).")
            }
        }
        // Two visible baselines and three primary drawer actions, including the slow menu.
        try checkClick(target.events.filter { $0 == "primary" }.count == (temporaryCheck == "only" ? 0 : 5) &&
                       target.events.filter { $0 == "secondary" }.count == (temporaryCheck == "only" ? 0 : 1),
                       "Unexpected extra action between click checks.")
        if checkTemporaryClick {
            try await checkTemporaryClicks(selected, target: target, sentinel: sentinel, suite: suite)
        }
        // A positive reading on both sides of the test distinguishes a hidden
        // sentinel from one that disappeared because its host went away.
        transition(to: .exiting)
        visibility.restore()
        let restoredBy = ProcessInfo.processInfo.systemUptime + 4
        repeat {
            try target.verifyOwner()
            try sentinel.verifyOwner()
            if await clickBaseline(target, sentinel).0 != nil {
                print("Both synthetic items returned after the test filter was removed.")
                return
            }
            await clickWait(0.1)
        } while ProcessInfo.processInfo.systemUptime < restoredBy
        throw ClickFailure("Could not confirm restoration of the synthetic items.")
    }

    // The hidden sentinel deliberately has no catalog entry. Rebuilding the
    // filter from chosenItems would expose it on reveal or on restoration.
    func checkTemporaryClicks(_ selected: MenuItemRef, target: ClickHelper, sentinel: ClickHelper,
                              suite: String) async throws {
        guard let host = menuHost, let saved = defaults.persistentDomain(forName: suite),
              pins.saved == [suite + ".UnrelatedPin"], saved[MenuBarPins.key] as? [String] == pins.saved
        else { throw ClickFailure("Missing host or isolated pin baseline.") }
        lastHost = host
        let baseline: Set<String> = [target.id, sentinel.id]
        var start = try await target.arm("watch")
        let isolated = await withCheckedContinuation { continuation in
            MenuAccess.read({ MenuItems.canIsolate(selected) }) { continuation.resume(returning: $0) }
        }
        try checkClick(isolated, "The hidden fixture did not provide one unique extra in two owner reads.")

        func verifyIsolation() throws {
            try target.verifyOwner()
            try sentinel.verifyOwner()
            try checkClick(menuHost == host && visibility.isFiltering && visibility.hidden.contains(sentinel.id) &&
                           catalog.count == 1 && catalog[0].sameElement(as: selected) &&
                           selected.pid == target.pid && selected.bundleID == target.id,
                           "The fixture catalog, host or hidden sentinel changed.")
            try checkClick(target.events.count == start && sentinel.events == ["ready"],
                           "Revealing an original must not dispatch any action.")
            try checkClick(pins.saved == [suite + ".UnrelatedPin"] &&
                           NSDictionary(dictionary: saved).isEqual(to: defaults.persistentDomain(forName: suite) ?? [:]),
                           "Temporary display changed the running or saved preferences.")
            try checkClick(clockMonitor == nil && temporaryMonitor == nil && hint == nil,
                           "Transparent checks must not monitor real clicks or present temporary hints.")
        }

        func expectHost(visible: Bool, timeout: Double = 4.5) async throws {
            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            var stable = 0
            repeat {
                let observed = await clickHost(target.pid, sentinel.pid)
                try verifyIsolation()
                try checkClick(observed.sentinel == 0 && observed.target <= 1,
                               "Host exposed a sentinel or duplicate fixture control.")
                let verified = visible
                    ? phase == .temporary && visibility.temporaryBundle == target.id &&
                        visibility.hidden == [sentinel.id] && temporaryOwner?.sameElement(as: selected) == true &&
                        !temporaryFrames.isEmpty && temporaryFrames.allSatisfy { !$0.isEmpty }
                    : phase == .ready && visibility.temporaryBundle == nil && visibility.hidden == baseline &&
                        temporaryOwner == nil && temporaryFrames.isEmpty && activationWatchdog == nil
                stable = observed.live && observed.target == (visible ? 1 : 0) && verified ? stable + 1 : 0
                if stable >= 3 {
                    print("Verified three live readings with target=\(observed.target) sentinel=\(observed.sentinel).")
                    return
                }
                await clickWait(timeout > 5 ? 0.25 : 0.07)
            } while ProcessInfo.processInfo.systemUptime < deadline
            throw ClickFailure(visible ? "The selected native button was not verified." :
                                   "The original fixture filter did not return.")
        }

        func optionClick() throws {
            try checkClick(phase == .ready && canReveal(selected) && visibility.hidden == baseline,
                           "Temporary reveal requires the verified starting filter.")
            showDrawer()
            try checkClick(drawer.isVisible, "No drawer for the Option-click check.")
            try clickDrawerButton(selected, secondary: false, option: true)
            try verifyIsolation()
            try checkClick(!drawer.isVisible && phase == .temporary && temporaryOwner?.sameElement(as: selected) == true &&
                           temporaryFrames.isEmpty && visibility.temporaryBundle == nil &&
                           visibility.hidden == baseline && activationTicket == nil,
                           "Option-click must verify only the selected app before exposing it.")
        }

        // No suspension before cancellation. The owner check is still in flight.
        try optionClick()
        endTemporaryIcon()
        try checkClick(phase == .ready && visibility.temporaryBundle == nil && visibility.hidden == baseline,
                       "Cancelling a pending request did not preserve the previous filter.")
        try await expectHost(visible: false)
        print("Pending Option-click cancelled with the original filter intact.")

        let requested = ProcessInfo.processInfo.systemUptime
        try optionClick()
        try await expectHost(visible: true)
        try await expectHost(visible: false, timeout: 16)
        try checkClick(ProcessInfo.processInfo.systemUptime - requested >= 12,
                       "The temporary button disappeared before its idle timer.")
        print("Option-click revealed only the selected fixture and restored the baseline on idle.")

        // AppKit can report success for an ignored request. Inject the final
        // status at the controller boundary so this test never presses a real app.
        let stale = transition(to: .opening)
        finishDirectPress()
        let current = transition(to: .opening)
        directPressCompleted(.unsupported, item: selected, secondary: false, token: stale)
        try checkClick(phase == .opening && revision == current && visibility.temporaryBundle == nil,
                       "A late refusal started a new reveal.")
        directPressCompleted(.unsupported, item: selected, secondary: false, token: current)
        try await expectHost(visible: true)
        endTemporaryIcon()
        try await expectHost(visible: false)
        print("A current primary refusal revealed just the fixture. A stale refusal was ignored.")

        // This time read the real fixture's authoritative list of actions.
        // It supports a primary press but explicitly omits AXShowMenu.
        start = try await target.arm("refuse")
        try verifyIsolation()
        try checkClick(canReveal(selected) && visibility.hidden == baseline, "No baseline for the real refusal.")
        showDrawer()
        try checkClick(drawer.isVisible, "No drawer for the refused secondary action.")
        try clickDrawerButton(selected, secondary: true)
        try checkClick(!drawer.isVisible && phase == .opening, "The refused action bypassed the direct press path.")
        try await expectHost(visible: true)
        endTemporaryIcon()
        try await expectHost(visible: false)
        try target.send("checkpoint")
        try await target.waitFor("checkpoint", after: start)
        try checkClick(Array(target.events.dropFirst(start)) == ["checkpoint"],
                       "A fixture action was queued during temporary display.")
        print("The fixture refused its secondary action. Only its original returned, with no extra action.")
    }

    func clickDrawerButton(_ item: MenuItemRef, secondary: Bool, option: Bool = false) throws {
        func buttons(in view: NSView) -> [NSButton] {
            if let button = view as? NSButton { return [button] }
            return view.subviews.flatMap { buttons(in: $0) }
        }
        guard let panel = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue == "TuckbarDrawer" }),
              let content = panel.contentView, let title = ItemPresentation.row([item]).first?.title else {
            throw ClickFailure("Missing drawer content.")
        }
        content.layoutSubtreeIfNeeded()
        let matches = buttons(in: content).filter { $0.toolTip == title }
        guard matches.count == 1, let button = matches.first, button.window === panel,
              button.isEnabled, !button.isHiddenOrHasHiddenAncestor, !button.visibleRect.isEmpty
        else { throw ClickFailure("Could not verify a unique visible fixture button.") }
        guard secondary || option else { button.performClick(nil); return }
        // Call the rendered row button directly. Nothing enters the system or
        // application event queue, and the pointer stays where the user left it.
        let point = NSPoint(x: button.visibleRect.midX, y: button.visibleRect.midY)
        guard let event = NSEvent.mouseEvent(with: option ? .leftMouseDown : .rightMouseDown,
                                             location: button.convert(point, to: nil),
                                             modifierFlags: option ? [.option] : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: 1)
        else { throw ClickFailure("Could not construct a local drawer event.") }
        if option {
            // Without this callback NSButton would enter a normal tracking loop.
            guard let row = button as? RowButton, row.reveal != nil else {
                throw ClickFailure("No temporary reveal callback on the fixture row.")
            }
            row.mouseDown(with: event)
        } else {
            button.rightMouseDown(with: event)
        }
    }
}
