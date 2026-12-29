
// Compile this file after AppController.swift in the same compilation unit.
// The executable uses a disposable preferences suite and owns its fixtures.
// It never sends a click to any other app or moves the pointer.
private struct ControllerFailure: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

private struct ControllerSkip: Error {
    let reason: String
}

private func requireController(_ condition: Bool, _ message: String) throws {
    if !condition { throw ControllerFailure(message) }
}

private func controllerLog(_ text: String) {
    print(text)
    fflush(stdout)
}

/// Keep replies in memory. The only data read here comes from the child
/// executable's stdout. It publishes its own button actions and no user data.
private final class FixtureOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ part: Data) {
        lock.lock()
        defer { lock.unlock() }
        data.append(part)
    }

    var lines: [String] {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self).components(separatedBy: "\n").dropLast().map { $0 }
    }
}

@MainActor
private final class ControllerFixture {
    static let primary = "local.tuckbar.StatusFixture"
    static let late = primary + ".delayed"
    let id: String
    let executable: URL
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let replies = FixtureOutput()
    var pid: pid_t { process.processIdentifier }
    var running: Bool { process.isRunning }
    var ready: Bool { replies.lines.contains("ready \(pid)") }
    var clicks: [String] { replies.lines.filter { $0 == "clicked" || $0 == "clickedSecond" } }
    var samples: [String] { replies.lines.filter { $0.hasPrefix("status ") } }

    init(_ url: URL, id: String, deferred: Bool = false) throws {
        executable = url.resolvingSymlinksInPath()
        self.id = id
        let root = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let bundle = Bundle(url: root), bundle.bundleIdentifier == id,
              bundle.executableURL?.resolvingSymlinksInPath() == executable,
              NSRunningApplication.runningApplications(withBundleIdentifier: id).allSatisfy(\.isTerminated)
        else { throw ControllerFailure("Expected an unused status fixture bundle") }
        process.executableURL = executable
        process.arguments = deferred || id == Self.late ? ["--defer"] : []
        process.standardInput = input
        process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { [replies] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            else { replies.append(data) }
        }
        try process.run()
    }

    func send(_ command: String) throws {
        try requireController(running, "Fixture exited early")
        try input.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
    }

    func stop() {
        if running { process.terminate() }
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
    }
}

@MainActor
private final class ControllerTrial {
    let controller: AppController
    let suite: UserDefaults
    let domain = "local.tuckbar.ControllerQA." + UUID().uuidString
    private var fixtures: [ControllerFixture] = []

    init() throws {
        guard let defaults = UserDefaults(suiteName: domain) else { throw ControllerFailure("No private test suite") }
        suite = defaults
        controller = AppController(defaults: defaults)
    }

    func launch(_ url: URL, id: String, deferred: Bool = false) throws -> ControllerFixture {
        let child = try ControllerFixture(url, id: id, deferred: deferred)
        fixtures.append(child)
        return child
    }

    func finish(_ result: Int32, _ message: String) -> Never {
        controller.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        fixtures.forEach { $0.stop() }
        suite.removePersistentDomain(forName: domain)
        controllerLog(message)
        exit(result)
    }
}

private extension AppController {
    func awaitController(_ label: String, seconds: Double = 12, until ready: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !ready() {
            guard AXIsProcessTrusted(), phase != .failed, phase != .unsupported, phase != .permission,
                  ProcessInfo.processInfo.systemUptime < deadline else {
                throw ControllerFailure("\(label) failed in phase \(phase)")
            }
            try await Task.sleep(nanoseconds: 120 * 1_000_000)
        }
    }

    func fixtureItems(_ fixture: ControllerFixture) -> [MenuItemRef] {
        chosenItems.filter { $0.bundleID == fixture.id && $0.pid == fixture.pid }
    }

    func fixtureHidden(_ fixture: ControllerFixture, count: Int) -> Bool {
        phase == .ready && fixture.running && visibility.hidden.contains(fixture.id) &&
            fixtureItems(fixture).count == count && chosenItems.filter { $0.bundleID == fixture.id }.count == count
    }

    func fixturePin(_ fixture: ControllerFixture, checked: Bool, toggle: Bool = false) throws {
        let menu = pinMenu()
        let matches = menu.items.indices.filter { menu.items[$0].representedObject as? String == fixture.id }
        guard matches.count == 1, let index = matches.first,
              menu.items[index].state == (checked ? .on : .off), menu.items[index].isEnabled
        else { throw ControllerFailure("Expected a single usable pin for the fixture") }
        if toggle { menu.performActionForItem(at: index) }
    }

    func checkNativeExclusions() throws {
        try requireController(!visibility.hidden.contains(where: BarPolicy.nativeMeter) &&
                              !activeCatalog.contains { BarPolicy.nativeMeter($0.bundleID) },
                              "iStat was included in grouping")
        try requireController(visibility.hidden.isDisjoint(with: pins.identifiers) &&
                              chosenItems.allSatisfy { !pins.keepsVisible($0.bundleID) } &&
                              pins.identifiers.isDisjoint(with: badges.values.keys),
                              "A pinned owner leaked into the hidden group or total")
    }

    func rowButtons(_ view: NSView) -> [NSButton] {
        if let scroll = view as? NSScrollView {
            return scroll.documentView?.subviews.compactMap { $0 as? NSButton } ?? []
        }
        return view.subviews.flatMap(rowButtons)
    }

    // Sample only the synthetic NSImages already assigned to our two controls.
    // The fixture's gray disk has a transparent center and a colored corner.
    func fixtureColor(_ button: NSButton) -> String? {
        guard let view = button.subviews.compactMap({ $0 as? NSImageView }).first,
              let image = view.image,
              let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              source.width == 36, source.height == 36 else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: source)
        func pixel(_ x: Int, _ y: Int) -> NSColor? { bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) }
        guard let disk = pixel(5, 17), disk.alphaComponent > 0.9,
              abs(disk.redComponent - 0.5) < 0.08, abs(disk.blueComponent - 0.5) < 0.08,
              let center = pixel(16, 17), center.alphaComponent < 0.1 else { return nil }
        for y in [5, 30] {
            guard let corner = pixel(30, y), corner.alphaComponent > 0.9 else { continue }
            if corner.blueComponent > 0.8 && corner.redComponent < 0.2 { return "blue" }
            if corner.redComponent > 0.8 && corner.blueComponent < 0.2 { return "red" }
            return nil
        }
        return "clear"
    }

    func checkHiddenSiblingRemoval(_ child: ControllerFixture, afterUnpin: Bool = false) async throws {
        try await awaitController("Stable hidden fixture pair") {
            self.fixtureHidden(child, count: 2) && !self.refreshInFlight && !self.checkingSiblings
        }
        let pair = fixtureItems(child)
        if afterUnpin {
            guard pair.allSatisfy({ !$0.isSupplementary }) else {
                controllerLog("SKIP unpin verification requires two native fixture references")
                return
            }
            let pid = child.pid, id = child.id
            let owner: [MenuItemRef] = await withCheckedContinuation { continuation in
                MenuAccess.read({
                    MenuItems.supplementaryItems(for: [pid: id], skipping: [], requireComplete: true)
                }) { continuation.resume(returning: $0) }
            }
            try requireController(owner.count == 2, "Expected the fixture's complete extras bar after unpinning")
            guard pair.allSatisfy({ old in owner.contains {
                $0.sameElement(as: old) && $0.identifier == old.identifier
            } }) else {
                controllerLog("SKIP host and owner published different fixture identities after unpinning")
                return
            }
        } else if !pair.allSatisfy(\.isSupplementary) {
            controllerLog("SKIP hidden removal requires both original handles from the owner's extras bar")
            return
        }

        // Exercise normal polling first. During the second pass only, ask
        // for a bounded number of immediate checks of this fixture alone.
        // Restore the full catalog before the asynchronous read completes.
        func awaitSweep(_ label: String, seconds: Double, until ready: () -> Bool) async throws {
            var requested = 0
            try await awaitController(label, seconds: afterUnpin ? 6 : seconds) {
                if ready() { return true }
                if afterUnpin, requested < 5, self.phase == .ready, !self.refreshInFlight, !self.checkingSiblings {
                    let saved = self.catalog
                    defer { self.catalog = saved }
                    self.catalog = self.fixtureItems(child)
                    self.checkHiddenSiblings()
                    requested += 1
                }
                return false
            }
        }
        try await awaitSweep("Verify the full hidden fixture group", seconds: 24) {
            self.hiddenGroups.isVerified(pair)
        }
        try requireController(fixtureItems(child).elementsEqual(pair, by: {
            $0.sameElement(as: $1) && $0.identifier == $1.identifier && $0.isSupplementary == $1.isSupplementary
        }), "Verification changed the order or source of a fixture control")
        guard let primary = pair.first(where: { $0.identifier == "TuckbarStatusFixture.primary" }) else {
            throw ControllerFailure("No verified primary fixture control")
        }
        try child.send("removeSecond")
        try await awaitSweep("First hidden removal sample", seconds: 28) {
            self.hiddenGroups.confirming.contains(child.pid)
        }
        try requireController(fixtureHidden(child, count: 2), "The first sample prematurely removed a sibling")
        try await awaitSweep("Confirm hidden sibling removal", seconds: 15) {
            self.fixtureHidden(child, count: 1)
        }
        let survivor = fixtureItems(child).first
        try requireController(survivor?.identifier == primary.identifier && survivor?.sameElement(as: primary) == true &&
                              survivor?.isSupplementary == primary.isSupplementary,
                              "The original primary handle must survive removal of its sibling")
        try child.send("addSecond")
        try await awaitSweep("Rediscover the hidden second button", seconds: 28) {
            self.fixtureHidden(child, count: 2)
        }
        let restored = fixtureItems(child)
        try requireController(restored.count == 2 && restored[0].sameElement(as: primary) &&
            restored[1].identifier == "TuckbarStatusFixture.secondary" && !restored[1].sameElement(as: primary),
            "The returned fixture button must appear exactly once alongside its original sibling")
        controllerLog(afterUnpin ? "PASS unpinned native pair revalidated, reduced and restored with exact handles" :
                      "PASS hidden sibling removed after confirmation and restored once with the filter active")
    }

    func checkControllerArtwork(_ child: ControllerFixture) async throws {
        try await awaitController("Stable pair for live icons") {
            self.fixtureHidden(child, count: 2) && !self.refreshInFlight
        }
        let wasEnabled = artwork.enabled
        try requireController(wasEnabled && !drawer.isVisible, "Live icons should default on in the fresh QA profile")
        defer {
            drawer.close()
            if artwork.enabled != wasEnabled { toggleLiveIcons() }
            watchHiddenItems()
        }
        // Scope the normal entry point to the verified fixture. Restore the
        // catalog synchronously before processing any other workspace event.
        do {
            let saved = catalog, system = tuckedExtras
            defer { catalog = saved; tuckedExtras = system }
            catalog = fixtureItems(child)
            tuckedExtras = []
            watchHiddenItems()
            toggleLiveIcons()
            try requireController(!artwork.enabled, "The live icon opt-out must take effect")
            toggleLiveIcons()
            showDrawer()
        }
        guard artwork.enabled, drawer.isVisible,
              let content = NSApp.windows.first(where: {
                  $0.isVisible && $0.identifier?.rawValue == "TuckbarDrawer"
              })?.contentView else { throw ControllerFailure("Controller did not open the fixture row") }
        let controls = rowButtons(content)
        try requireController(controls.count == 2, "Expected only the two synthetic controls")
        for state in ["clear", "blue", "clear"] {
            try child.send(state)
            do {
                try await awaitController("Controller artwork \(state)", seconds: 5) {
                    child.running && self.drawer.isVisible &&
                        controls.compactMap(self.fixtureColor).sorted() == [state, "red"].sorted()
                }
            } catch {
                let items = fixtureItems(child)
                let extra = items.filter(\.isSupplementary).count
                let named = items.filter { $0.identifier.hasPrefix("TuckbarStatusFixture.") }.count
                let colors = controls.map { fixtureColor($0) ?? "unresolved" }
                controllerLog("Fixture images \(colors), identified \(named), supplementary \(extra)")
                throw error
            }
        }
        try checkNativeExclusions()
        controllerLog("PASS controller live icon preference, color change and reset with a stable second button")
    }

    func checkFixtureRow(_ child: ControllerFixture) async throws {
        let screens = Array(NSScreen.screens.prefix(2))
        guard let main = screens.first else { throw ControllerFailure("No active display") }
        let frames = buttons.map { BarLayout.appKitRect($0, primaryTop: main.frame.maxY) }
        for (index, screen) in screens.enumerated() {
            let frame = screen.frame
            let top = frame.maxY - screen.visibleFrame.maxY
            let height = (20...56).contains(top) ? top : max(30, screen.safeAreaInsets.top)
            let native = frames.first { frame.contains(CGPoint(x: $0.midX, y: $0.midY)) }
            let point = CGPoint(x: native?.midX ?? frame.maxX - 120, y: native?.midY ?? frame.maxY - height / 2)
            let bar = BarLayout.barAnchor(pointer: point, frames: frames, screen: frame, barHeight: height)
            let anchor = BarAnchor(frame: bar, screen: screen)
            let initialClicks = child.clicks.count
            for buttonIndex in 0..<2 {
                try await awaitController("Await fixture pair") { self.fixtureHidden(child, count: 2) }
                let pair = fixtureItems(child)
                try requireController(!pair[0].sameElement(as: pair[1]), "Duplicate fixture button")
                // Construct only the two disposable controls. Even a mistaken
                // index cannot dispatch an action to a personal application.
                drawer.show(ItemPresentation.row(pair), below: anchor, open: { [weak self] item, secondary in
                    guard !secondary, child.running, item.pid == child.pid, item.bundleID == child.id else { return }
                    self?.activate(item, secondary: false)
                }, options: { _ in })
                guard let panel = NSApp.windows.first(where: { $0.identifier?.rawValue == "TuckbarDrawer" }),
                      panel.isVisible, frame.contains(panel.frame), panel.frame.maxY <= bar.minY,
                      let content = panel.contentView else { throw ControllerFailure("Drawer outside display bounds") }
                let controls = rowButtons(content)
                try requireController(controls.count == 2, "Expected exactly two drawer controls")
                controls[buttonIndex].performClick(nil)
                try await awaitController("Fixture action", seconds: 4) {
                    self.phase == .ready && child.clicks.count >= initialClicks + buttonIndex + 1
                }
                let actions = ["TuckbarStatusFixture.primary": "clicked", "TuckbarStatusFixture.secondary": "clickedSecond"]
                if let expected = actions[pair[buttonIndex].identifier] {
                    try requireController(child.clicks[initialClicks + buttonIndex] == expected, "Wrong fixture action")
                }
                try requireController(visibility.hidden.contains(child.id), "Click lifted the filter")
            }
            let clicks = Array(child.clicks.dropFirst(initialClicks))
            try requireController(clicks.sorted() == ["clicked", "clickedSecond"], "Fixture actions did not map one-to-one")
            controllerLog("PASS display \(index + 1) drawer bounds and two distinct actions (\(native == nil ? "fallback" : "host") anchor)")
        }
        if screens.count < 2 { controllerLog("SKIP second display unavailable") }
    }

    func checkPinnedFixture(_ child: ControllerFixture, delayed: ControllerFixture?) async throws {
        let pid = child.pid, other = delayed?.pid, id = child.id
        var native: [MenuItemRef] = []
        var last = ""
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        for _ in 0..<12 {
            let sample: (Int, Int, [MenuItemRef]) = await withCheckedContinuation { continuation in
                MenuAccess.read({
                    MenuItems.withSnapshot {
                        let slots = MenuItems.slotCounts()
                        let hosted = MenuItems.scan().filter {
                            $0.pid == pid && $0.bundleID == id && !$0.isSupplementary && !$0.frame.isEmpty
                        }
                        return (slots[pid] ?? 0, other.flatMap { slots[$0] } ?? 0, hosted)
                    }
                }) { continuation.resume(returning: $0) }
            }
            let summary = "Pinned fixture host slots \(sample.0), delayed slots \(sample.1), live controls \(sample.2.count)"
            if summary != last { controllerLog(summary); last = summary }
            if sample.0 == 2, sample.1 == 0, sample.2.count == 2,
               !sample.2[0].sameElement(as: sample.2[1]) {
                native = sample.2
                break
            }
            if ProcessInfo.processInfo.systemUptime >= deadline { break }
            try await Task.sleep(nanoseconds: 250 * 1_000_000)
        }
        try requireController(native.count == 2, "Expected two distinct native fixture buttons and no delayed slots")
        if let delayed {
            try requireController(delayed.running && visibility.hidden.contains(delayed.id),
                                  "The unpinned delayed fixture must remain hidden")
        }
        for state in ["blue", "clear"] {
            let old = child.samples.count
            try child.send(state)
            try child.send("status")
            try await awaitController("Pinned image update", seconds: 3) { child.samples.count > old }
            let sample = child.samples[old]
            try requireController(sample.hasPrefix("status 36x36 blue=") &&
                                  sample.contains("blue=0 ") == (state == "clear"),
                                  "Original fixture image did not change and reset")
        }
        let initial = child.clicks.count
        for (index, button) in native.enumerated() {
            try await awaitController("Pinned owner is ready") { self.phase == .ready }
            try requireController(child.running && pins.keepsVisible(id), "Pinned fixture control disappeared")
            activate(button, secondary: false)
            try await awaitController("Native fixture action", seconds: 4) {
                self.phase == .ready && child.clicks.count == initial + index + 1
            }
        }
        try requireController(child.clicks.dropFirst(initial).sorted() == ["clicked", "clickedSecond"],
                              "The two native fixture buttons must trigger distinct actions")
        try checkNativeExclusions()
        controllerLog("PASS native fixture slots, two distinct button actions and image change/reset")
    }

    func checkPins(_ trial: ControllerTrial, _ fixture: ControllerFixture, delayed: ControllerFixture?) async throws {
        try fixturePin(fixture, checked: false, toggle: true)
        try await awaitController("Pin both fixture buttons") {
            self.phase == .ready && self.pins.keepsVisible(fixture.id) &&
                self.fixtureItems(fixture).isEmpty && !self.visibility.hidden.contains(fixture.id)
        }
        try fixturePin(fixture, checked: true)
        try await checkPinnedFixture(fixture, delayed: delayed)
        let original = pins.identifiers
        let saved = AppController(defaults: trial.suite)
        try requireController(saved.pins.identifiers == original, "New controller did not restore the fixture exception")
        for enabled in [true, false] {
            let menu = pinMenu()
            guard let index = menu.items.firstIndex(where: { $0.action == #selector(toggleLiveApps) }) else {
                throw ControllerFailure("Missing native chat shortcut")
            }
            menu.performActionForItem(at: index)
            let expected = enabled ? original.union(MenuBarPins.liveApps) : original
            try await awaitController("Toggle chat exceptions") {
                self.phase == .ready && self.pins.identifiers == expected
            }
            try checkNativeExclusions()
        }
        controllerLog("PASS bundle pinning, saved preferences and independent chat shortcut")
        togglePause()
        try requireController(phase == .paused && !visibility.isFiltering && visibility.hidden.isEmpty &&
                              badges.values.isEmpty && pins.identifiers == original, "Pause lost pins or retained filtering")
        togglePause()
        try await awaitController("Resume with fixture pinned") {
            self.phase == .ready && self.activeCatalog.filter { $0.pid == fixture.pid }.count == 2
        }
        try fixturePin(fixture, checked: true)
        try checkNativeExclusions()
        controllerLog("PASS pause and resume with native exceptions")
        try fixturePin(fixture, checked: true, toggle: true)
        try await checkHiddenSiblingRemoval(fixture, afterUnpin: true)
        try fixturePin(fixture, checked: false, toggle: true)
        try await awaitController("Restore the pin before fixture relaunch") {
            self.phase == .ready && self.pins.identifiers == original && !self.visibility.hidden.contains(fixture.id)
        }
        try fixture.send("quit")
        try await awaitController("Retire exited fixture") {
            !fixture.running && self.phase == .ready && !self.catalog.contains { $0.pid == fixture.pid } &&
                !self.probes.contains(fixture.pid) &&
                NSRunningApplication.runningApplications(withBundleIdentifier: fixture.id).isEmpty
        }
        try fixturePin(fixture, checked: true)
        let replacement = try trial.launch(fixture.executable, id: fixture.id)
        try await awaitController("Pinned relaunch") {
            self.phase == .ready && replacement.ready && self.activeCatalog.filter { $0.pid == replacement.pid }.count == 1
        }
        try checkNativeExclusions()
        try fixturePin(replacement, checked: true, toggle: true)
        try await awaitController("Unpin after relaunch") { self.fixtureHidden(replacement, count: 1) }
        controllerLog("PASS closed owner, pinned relaunch and automatic unpinning")

        let before = pins
        pins = MenuBarPins(saved: activeCatalog.map(\.bundleID))
        savePins()
        try await awaitController("Release last hidden owner") {
            self.phase == .ready && self.chosenItems.isEmpty && !self.visibility.isFiltering
        }
        try requireController(status.button?.toolTip == L("Tuckbar · Click for options", "Tuckbar · 点击打开选项"),
                              "The last pin must point users to Options")
        try fixturePin(replacement, checked: true, toggle: true)
        try await awaitController("Unpin from an empty drawer") { self.fixtureHidden(replacement, count: 1) }
        try checkNativeExclusions()
        pins = before
        savePins()
        try await awaitController("Restore automatic grouping") { self.fixtureHidden(replacement, count: 1) }
        controllerLog("PASS all-pinned state and unpinning from the options menu")
    }

    func requireFilteredBar(_ child: ControllerFixture) throws {
        let others = chosenItems.filter { $0.bundleID != child.id }
        guard !others.isEmpty else {
            throw ControllerSkip(reason: "No other app is available to keep automatic hiding active")
        }
        try requireController(visibility.isFiltering && others.contains { visibility.hidden.contains($0.bundleID) },
                              "Expected at least one other app to stay hidden")
        try requireController(!visibility.hidden.contains(child.id),
                              "The fixture must still be allowed during native slot verification")
    }

    // A temporary helper can have a native slot while paused, then disappear
    // when filtering resumes. Count only samples taken under an active filter.
    func unhostedFixture(_ child: ControllerFixture) async throws -> Bool {
        try requireFilteredBar(child)
        let pid = child.pid, id = child.id
        let sample: (Int, Bool, Bool) = await withCheckedContinuation { continuation in
            MenuAccess.read({
                MenuItems.withSnapshot {
                    let slots = MenuItems.slotCounts()[pid] ?? 0
                    let extras = MenuItems.supplementaryItems(for: [pid: id], skipping: [])
                    let verified = extras.count == 1 && extras[0].isSupplementary &&
                        extras[0].pid == pid && extras[0].bundleID == id
                    return (slots, MenuItems.hasLiveBar(), verified)
                }
            }) { continuation.resume(returning: $0) }
        }
        try requireController(child.running && AXIsProcessTrusted(), "Lost the missing-pin fixture or access")
        try requireFilteredBar(child)
        if sample.0 > 0 {
            throw ControllerSkip(reason: "macOS supplied a native fixture slot while filtering was active")
        }
        return sample.1 && sample.2
    }

    func relaunchWhilePaused(_ trial: ControllerTrial, _ child: ControllerFixture) async throws -> ControllerFixture {
        togglePause()
        try requireController(phase == .paused && !visibility.isFiltering && missingPins.isEmpty &&
                              pins.keepsVisible(child.id), "Pause did not invalidate the slot warning")
        try child.send("quit")
        try await awaitController("Forget the previous fixture launch") {
            !child.running && !self.recentOwners.contains(child.pid) &&
                !self.catalog.contains { $0.bundleID == child.id } &&
                NSRunningApplication.runningApplications(withBundleIdentifier: child.id).isEmpty
        }
        let next = try trial.launch(child.executable, id: child.id, deferred: true)
        try await awaitController("Wait for the replacement while paused") {
            next.ready && self.recentOwners.contains(next.pid)
        }
        try requireController(!catalog.contains { $0.bundleID == next.id } && !probes.contains(next.pid),
                              "Recovery needs a running fixture with no cached handle or launch probe")
        try next.send("status")
        try await awaitController("Deferred fixture startup") { !next.samples.isEmpty }
        try requireController(next.samples == ["status absent"], "The fixture published a button before resume")
        return next
    }

    func publishAfterResume(_ child: ControllerFixture) async throws {
        togglePause()
        try await awaitController("Resume automatic hiding") { self.phase == .ready }
        try requireFilteredBar(child)
        // The initial scan must see no control. Publish just after the empty
        // probe so both checks precede the retry that can hide an unpinned owner.
        try await awaitController("Arm recovery for the deferred fixture") {
            self.phase == .ready && !self.refreshInFlight && self.probes.contains(child.pid)
        }
        try requireFilteredBar(child)
        try requireController(!catalog.contains { $0.bundleID == child.id },
                              "The initial scan unexpectedly found the deferred button")
        try child.send("addFirst")
        try child.send("status")
        try await awaitController("Publish the first button under the active filter", seconds: 3) {
            child.samples.last?.hasPrefix("status 36x36 ") == true
        }
        var consecutive = 0
        for _ in 0..<10 {
            consecutive = try await unhostedFixture(child) ? consecutive + 1 : 0
            if consecutive == 2 {
                controllerLog("PASS two complete filtered readings with one verified extra and no native slot")
                return
            }
            try await Task.sleep(nanoseconds: 150 * 1_000_000)
        }
        throw ControllerFailure("Could not verify a live filtered host and the fixture’s own extra")
    }

    func checkMissingPin(_ trial: ControllerTrial, fixture: ControllerFixture) async throws {
        try fixturePin(fixture, checked: false, toggle: true)
        try await awaitController("Release the fixture to the system bar") {
            self.phase == .ready && self.pins.keepsVisible(fixture.id) && !self.visibility.hidden.contains(fixture.id)
        }
        try requireFilteredBar(fixture)
        let pinned = try await relaunchWhilePaused(trial, fixture)
        try await publishAfterResume(pinned)
        let note = L("No menu bar button detected", "未检测到顶栏按钮")
        let help = L("Uncheck to use this app in Tuckbar’s drawer.", "取消勾选后可在第二排使用此应用。")
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        var verified = false
        while ProcessInfo.processInfo.systemUptime < deadline {
            let missing = try await unhostedFixture(pinned)
            if missing, phase == .ready, missingPins[pinned.pid] == pinned.id,
               activeCatalog.filter({ $0.pid == pinned.pid && $0.isSupplementary }).count == 1 {
                verified = true
                break
            }
            try await Task.sleep(nanoseconds: 300 * 1_000_000)
        }
        try requireController(verified && fixtureItems(pinned).isEmpty && !visibility.hidden.contains(pinned.id),
                              "Resume did not recover a saved pin with a verified missing slot")
        try checkNativeExclusions()
        try fixturePin(pinned, checked: true)
        guard let option = pinMenu().items.first(where: { $0.representedObject as? String == pinned.id }),
              option.title.hasSuffix(note), option.toolTip == help,
              option.accessibilityLabel()?.contains(note) == true, option.accessibilityHelp() == help else {
            throw ControllerFailure("Missing localized pin warning, recovery help or accessible text")
        }
        controllerLog("PASS saved pin recovered after a paused relaunch with a localized missing-button warning")

        let returned = try await relaunchWhilePaused(trial, pinned)
        try fixturePin(returned, checked: true, toggle: true)
        try requireController(phase == .paused && probes.pendingPins.contains(returned.id) &&
                              !pins.keepsVisible(returned.id), "Paused unpin did not schedule recovery")
        try await publishAfterResume(returned)
        try await awaitController("Recover the unpinned fixture", seconds: 25) {
            self.fixtureHidden(returned, count: 1) && !self.refreshInFlight
        }
        try fixturePin(returned, checked: false)
        guard let restoredOption = pinMenu().items.first(where: { $0.representedObject as? String == returned.id }),
              !restoredOption.title.contains(note), restoredOption.toolTip == returned.id,
              missingPins[returned.pid] == nil, fixtureItems(returned).first?.isSupplementary == true else {
            throw ControllerFailure("Unpin did not clear the warning and return the original extra")
        }
        try await checkRecoveredAction(returned)
        controllerLog("PASS paused unpin restored one drawer control and exactly one fixture action")
    }

    func checkRecoveredAction(_ returned: ControllerFixture) async throws {
        // Exercise the ordinary drawer with only the verified child, even if
        // another application launched while the recovery was in flight.
        do {
            let saved = catalog, system = tuckedExtras
            defer { catalog = saved; tuckedExtras = system }
            catalog = fixtureItems(returned)
            tuckedExtras = []
            showDrawer()
        }
        guard let panel = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue == "TuckbarDrawer" }),
              panel.ignoresMouseEvents, panel.alphaValue == 0, let content = panel.contentView,
              rowButtons(content).count == 1, let button = rowButtons(content).first,
              returned.running && returned.clicks.isEmpty else {
            throw ControllerFailure("Expected one quiet drawer button for the recovered fixture")
        }
        button.performClick(nil)
        try await awaitController("Activate the recovered button", seconds: 4) {
            self.phase == .ready && !self.drawer.isVisible && !returned.clicks.isEmpty
        }
        try await Task.sleep(nanoseconds: 350 * 1_000_000)
        try requireController(returned.clicks == ["clicked"] && visibility.hidden.contains(returned.id),
                              "The recovered item must dispatch exactly one action without revealing the bar")
        try checkNativeExclusions()
    }

    // A separate opt-in run. Keep already known apps in their native slots
    // in this process's private profile so that a full bar stays crowded.
    func checkCrowdedBar(_ trial: ControllerTrial, url: URL) async throws {
        togglePause()
        try requireController(phase == .paused && !visibility.isFiltering, "Expected an unfiltered bar")
        pins = MenuBarPins(saved: activeCatalog.map(\.bundleID))
        let fixture = try trial.launch(url, id: ControllerFixture.primary)
        let pid = fixture.pid, id = fixture.id
        try await awaitController("Fixture registration while paused") {
            fixture.ready && self.recentOwners.contains(pid) && !self.refreshInFlight &&
                !self.probes.contains(pid) && !self.probes.pendingPins.contains(id) &&
                !self.catalog.contains { $0.pid == pid }
        }
        var first: MenuItemRef?
        var observations = 0
        var previousGeneration = appListGeneration
        for _ in 0..<16 {
            let generation = appListGeneration
            let candidate: MenuItemRef? = await withCheckedContinuation { continuation in
                MenuAccess.read({
                    MenuItems.withSnapshot { () -> MenuItemRef? in
                        guard MenuItems.placeholderOnlyOwners()[pid] == id, MenuItems.slotCounts()[pid] == 1,
                              !MenuItems.scan().contains(where: { $0.pid == pid }) else { return nil }
                        let extras = MenuItems.supplementaryItems(for: [pid: id], skipping: [], requireComplete: true)
                        return extras.count == 1 ? extras.first : nil
                    }
                }) { continuation.resume(returning: $0) }
            }
            try requireController(phase == .paused && fixture.running && AXIsProcessTrusted(),
                                  "Crowded bar setup was interrupted")
            if let candidate, candidate.identifier == "TuckbarStatusFixture.primary",
               previousGeneration == generation, generation == appListGeneration {
                observations = first?.sameElement(as: candidate) == true ? observations + 1 : 1
                first = candidate
            } else {
                observations = 0
                first = nil
            }
            previousGeneration = appListGeneration
            if observations >= 2 { break }
            try await Task.sleep(nanoseconds: 200 * 1_000_000)
        }
        guard observations >= 2, let first else {
            throw ControllerSkip(reason: "The fixture did not supply a collapsed slot and a verified owner control")
        }
        controllerLog("PASS two collapsed host observations with one verified owner control")
        togglePause()
        try await awaitController("Recovery of an already-running app on a crowded bar", seconds: 30) {
            self.fixtureHidden(fixture, count: 1) && !self.refreshInFlight
        }
        guard let item = fixtureItems(fixture).first, item.isSupplementary else {
            throw ControllerSkip(reason: "Native discovery resolved the fixture before overflow recovery")
        }
        try requireController(first.sameElement(as: item) && first.identifier == item.identifier &&
                              !probes.contains(pid) && !pins.keepsVisible(id),
                              "Missing or unexpected fixture identity after overflow recovery")
        try await checkRecoveredAction(fixture)
        controllerLog("PASS recovered one exact collapsed button and opened its action once")
    }

    func runControllerChecks(_ trial: ControllerTrial, urls: [URL]) async throws {
        try await awaitController("Initial discovery") { self.phase == .ready }
        // A passive drawer ignores both clicks and shortcuts. Leave the
        // installed action intact so button repair won't re-enable it.
        drawer.prepareForTesting()
        NSWorkspace.shared.notificationCenter.removeObserver(
            self, name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
        try requireController(pins.saved.isEmpty, "Expected a fresh preferences suite")
        try checkNativeExclusions()
        if ProcessInfo.processInfo.environment["TUCKBAR_CHECK_CROWDED_BAR"] == "1" {
            try await checkCrowdedBar(trial, url: urls[0])
            return
        }
        let missingPin = ProcessInfo.processInfo.environment["TUCKBAR_CHECK_MISSING_PIN"] == "1"
        if missingPin && chosenItems.isEmpty {
            throw ControllerSkip(reason: "No other app is available to keep automatic hiding active")
        }
        let first = try trial.launch(urls[0], id: ControllerFixture.primary)
        try await awaitController("Automatic first item") {
            first.ready && self.fixtureHidden(first, count: 1)
        }
        if missingPin {
            try await checkMissingPin(trial, fixture: first)
            trial.finish(0, "PASS missing-pin recovery QA")
        }
        let late = urls.count == 2 ? try trial.launch(urls[1], id: ControllerFixture.late) : nil
        try first.send("addSecond")
        if let late {
            try await awaitController("Schedule delayed owner") { late.ready && self.probes.contains(late.pid) }
            try await Task.sleep(nanoseconds: 12_100 * 1_000_000)
            try requireController(fixtureItems(late).isEmpty && probes.contains(late.pid),
                                  "Delayed owner was added early or ran out of retries")
            try late.send("addFirst")
        }
        try await awaitController("Delayed sibling discovery", seconds: 36) {
            self.fixtureHidden(first, count: 2) && (late.map { self.fixtureHidden($0, count: 1) } ?? true)
        }
        controllerLog("PASS hidden owner gained a distinct second button")
        controllerLog(late == nil ? "SKIP independent delayed fixture omitted" : "PASS first button after a 12-second delay")
        try await checkHiddenSiblingRemoval(first)
        try await checkControllerArtwork(first)
        try await checkFixtureRow(first)
        try await checkPins(trial, first, delayed: late)
        try checkNativeExclusions()
        let hasMeter = NSWorkspace.shared.runningApplications.contains { BarPolicy.nativeMeter($0.bundleIdentifier ?? "") }
        controllerLog(hasMeter ? "PASS iStat excluded from catalog and filter" : "SKIP iStat unavailable")
    }
}

@main @MainActor
private enum ControllerTests {
    static func main() {
        let urls = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
        guard (1...2).contains(urls.count), Bundle.main.bundleIdentifier == "local.tuckbar.ControllerQA",
              AXIsProcessTrusted(), BarMode.current == .hosted,
              NSRunningApplication.runningApplications(withBundleIdentifier: "local.tuckbar.MenuDrawer").isEmpty
        else {
            controllerLog("BLOCKED controller QA requires a hosted menu bar, the test bundle, fixtures, existing Accessibility access and no running Tuckbar")
            exit(2)
        }
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        guard let trial = try? ControllerTrial() else { controllerLog("BLOCKED temporary suite unavailable"); exit(2) }
        app.delegate = trial.controller
        DispatchQueue.main.asyncAfter(deadline: .now() + 100) { trial.finish(1, "FAIL controller QA timed out") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            Task { @MainActor in
                do {
                    try await trial.controller.runControllerChecks(trial, urls: urls)
                    trial.finish(0, "PASS controller QA")
                } catch let skip as ControllerSkip {
                    trial.finish(0, "SKIP \(skip.reason)")
                } catch let failure as ControllerFailure {
                    trial.finish(1, "FAIL \(failure.message)")
                } catch {
                    trial.finish(1, "FAIL controller QA fixture or scheduling error")
                }
            }
        }
        withExtendedLifetime(trial) { app.run() }
    }
}
