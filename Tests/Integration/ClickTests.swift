
// Opt-in GUI test. Append this file to AppController.swift and omit main.swift.
// Pass the executable printed by Tests/Fixtures/build-click.sh. Never dispatch
// a request to a button identified only by position, label or bundle name.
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
        controller = AppController(defaults: isolated)
    }

    func execute() async throws {
        try sentinel.process.run()
        try target.process.run()
        try await sentinel.waitFor("ready", after: 0, seconds: 5)
        try await target.waitFor("ready", after: 0, seconds: 5)
        try target.verifyOwner()
        try sentinel.verifyOwner()
        try await controller.checkDirectClicks(target: target, sentinel: sentinel)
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

    func checkDirectClicks(target: ClickHelper, sentinel: ClickHelper) async throws {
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
        for kind in ["menu", "popover"] {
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
        for kind in ["menu", "popover", "secondary", "long", "refuse"] {
            let start = try await target.arm(kind)
            try target.verifyOwner()
            try sentinel.verifyOwner()
            try checkClick(phase == .ready && chosenItems.count == 1 && chosenItems[0].sameElement(as: selected),
                           "Fixture identity changed before \(kind).")
            let before = await clickHost(pid, sentinel.pid)
            try checkClick(before.target == 0 && before.sentinel == 0, "Fixture visible before \(kind).")
            showDrawer()
            try checkClick(drawer.isVisible, "No drawer for \(kind).")
            try clickDrawerButton(selected, secondary: kind == "secondary" || kind == "refuse")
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
                if kind == "refuse" {
                    if !hints.isEmpty && visibleHints.isEmpty { closed = closed ?? now }
                } else if events.contains(where: { $0.hasPrefix("closed ") }) {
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
            if kind == "refuse" {
                try checkClick(hint != nil && hints.count == 1 && events.isEmpty, "Expected one brief refusal hint.")
            } else {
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
        }
        // Two visible baselines and three primary drawer actions, including the slow menu.
        try checkClick(target.events.filter { $0 == "primary" }.count == 5 &&
                       target.events.filter { $0 == "secondary" }.count == 1,
                       "Unexpected extra action between click checks.")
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

    func clickDrawerButton(_ item: MenuItemRef, secondary: Bool) throws {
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
        guard secondary else { button.performClick(nil); return }
        // Call the rendered row button directly. Nothing enters the system or
        // application event queue, and the pointer stays where the user left it.
        let point = NSPoint(x: button.visibleRect.midX, y: button.visibleRect.midY)
        guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: button.convert(point, to: nil),
                                             modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: 1)
        else { throw ClickFailure("Could not construct a local secondary event.") }
        button.rightMouseDown(with: event)
    }
}
