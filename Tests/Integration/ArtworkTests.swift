import AppKit
import ApplicationServices

// Opt-in, interactive QA. Pass the status fixture executable and optionally
// the separately built delayed variant. Inspect only our own drawer images.
// TUCKBAR_ARTWORK_DIAGNOSTICS=1 adds one production discovery scan before
// filtering. Only fixture-specific, redacted identity checks are reported.
// TUCKBAR_CHECK_SCALAR_IMAGE=1 also tests a custom scalar image provider.
private struct ArtworkFailure: Error, CustomStringConvertible {
    let description: String
    init(_ reason: String) { description = reason }
}

private func checkArtwork(_ ok: Bool, _ reason: String) throws {
    if !ok { throw ArtworkFailure(reason) }
}

private func artworkLog(_ message: String) {
    print(message)
    fflush(stdout)
}

@MainActor
private func waitForArtwork(_ label: String, timeout: TimeInterval = 6,
                            until condition: () async throws -> Bool) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    repeat {
        if try await condition() { return }
        try await Task.sleep(nanoseconds: 100 * 1_000_000)
    } while ProcessInfo.processInfo.systemUptime < deadline
    throw ArtworkFailure("Timed out waiting for \(label).")
}

@MainActor
private final class ArtworkFixture {
    static let primary = "local.tuckbar.StatusFixture"
    static let late = primary + ".delayed"
    let id: String
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var data = Data()
    var pid: pid_t { process.processIdentifier }
    private var lines: [String] {
        Array(String(decoding: data, as: UTF8.self).components(separatedBy: "\n").dropLast())
    }

    init(_ path: String, id: String) throws {
        self.id = id
        let exe = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let url = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let bundle = Bundle(url: url), bundle.bundleIdentifier == id,
              bundle.executableURL?.resolvingSymlinksInPath() == exe,
              NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else {
            throw ArtworkFailure("Expected a fresh, unused status fixture.")
        }
        process.executableURL = exe
        process.arguments = id == Self.late ? ["--defer"] : ["--visible-baseline"]
        process.standardInput = input
        process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.data.append(chunk) }
        }
        try process.run()
    }

    func verify() throws {
        guard process.isRunning, let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated, app.bundleIdentifier == id,
              app.executableURL?.resolvingSymlinksInPath() == process.executableURL else {
            throw ArtworkFailure("Lost the child fixture's process identity.")
        }
    }

    func ready() async throws {
        try await waitForArtwork("fixture startup") { self.lines.contains("ready \(self.pid)") }
        try verify()
    }

    func send(_ command: String) async throws {
        try verify()
        let start = lines.count
        try input.fileHandleForWriting.write(contentsOf: Data("\(command)\n".utf8))
        try await waitForArtwork("fixture acknowledgement of \(command)") {
            self.lines.dropFirst(start).contains("ok \(command)")
        }
    }

    func stop() {
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
    }
}

private enum ArtworkState: String {
    case fallback, clear, blue, red
}

// Verify the remote transport independently of the reader under test. A
// bridge that publishes an array cannot establish scalar support.
private enum ScalarEvidence {
    case png(Data), skip(String), failure(String)

    static func read(_ item: MenuItemRef) -> Self {
        var children: CFTypeRef?
        guard item.bundleID == "local.tuckbar.StatusFixture",
              let button = MenuItems.artworkButton(item),
              AXUIElementCopyAttributeValue(button, kAXChildrenAttribute as CFString, &children) == .success,
              let list = children as? [AXUIElement], list.count == 1 else {
            return .failure("Missing the synthetic scalar child.")
        }
        let child = list[0], key = "AXImageData" as CFString
        var pid: pid_t = 0, fields: CFArray?
        guard AXUIElementGetPid(child, &pid) == .success, pid == item.pid,
              AXUIElementSetMessagingTimeout(child, 0.25) == .success,
              AXUIElementCopyMultipleAttributeValues(child, [kAXRoleAttribute, kAXIdentifierAttribute] as CFArray,
                                                     [], &fields) == .success,
              let values = fields as? [AnyObject], values.count == 2,
              values[0] as? String == kAXImageRole, values[1] as? String == "TuckbarStatusFixture.scalar"
        else { return .failure("Unable to verify the fixture's scalar image identity.") }
        var count = 0, raw: CFTypeRef?
        let indexed = AXUIElementGetAttributeValueCount(child, key, &count)
        let scalar = AXUIElementCopyAttributeValue(child, key, &raw)
        if indexed == .success && count > 0 { return .skip("AppKit exported an indexed array.") }
        if scalar == .noValue || scalar == .attributeUnsupported || scalar == .illegalArgument {
            return .skip("AppKit did not export scalar data (\(scalar.rawValue)).")
        }
        guard scalar == .success, let bytes = raw as? Data, !bytes.isEmpty,
              indexed == .illegalArgument || (indexed == .success && count == 0)
        else { return .failure("Unexpected scalar result \(scalar.rawValue), count status \(indexed.rawValue).") }
        return .png(bytes)
    }
}

// Convert NSImage assets directly, without a display or window capture. The
// fixture draws a gray disk with a square hole and a small colored corner.
@MainActor
private func artworkPixels(_ image: NSImage) -> [UInt8]? {
    guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
          let context = CGContext(data: nil, width: 36, height: 36, bitsPerComponent: 8, bytesPerRow: 144,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                              CGBitmapInfo.byteOrder32Big.rawValue),
          let raw = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
    context.draw(source, in: CGRect(x: 0, y: 0, width: 36, height: 36))
    return withExtendedLifetime(context) {
        Array(UnsafeBufferPointer(start: raw, count: 36 * 144))
    }
}

private func artworkState(_ pixels: [UInt8]) -> ArtworkState? {
    var blue = 0, red = 0, gray = 0
    for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] > 204 {
        let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
        if abs(r - 128) < 12 && abs(g - 128) < 12 && abs(b - 128) < 12 { gray += 1 }
        if (i / 4) % 36 >= 24 && g < 85 {
            if b > 204 && r < 35 { blue += 1 }
            if r > 204 && b < 35 { red += 1 }
        }
    }
    guard (320...520).contains(gray) else { return nil }
    if (48...88).contains(blue) && red == 0 { return .blue }
    if (48...88).contains(red) && blue == 0 { return .red }
    return blue + red == 0 ? .clear : nil
}

@MainActor
private struct ArtworkControl {
    let button: NSButton
    let view: NSImageView
    let target: AnyObject
    let action: Selector
    let fallback: NSImage
    let frame: CGRect

    init(_ button: NSButton, fallback: NSImage) throws {
        let images = button.subviews.compactMap { $0 as? NSImageView }
        guard images.count == 1, let view = images.first, let target = button.target, let action = button.action else {
            throw ArtworkFailure("Missing a drawer image or action target.")
        }
        self.button = button
        self.view = view
        self.target = target
        self.action = action
        self.fallback = fallback
        frame = button.frame
    }

    func matches(_ current: NSButton, _ state: ArtworkState) throws -> Bool {
        try checkArtwork(current === button && view.superview === button && button.frame == frame &&
                         button.target === target && button.action == action && !view.isHiddenOrHasHiddenAncestor,
                         "A live update replaced a button, image view, frame or click target.")
        guard let icon = button.image, let visible = view.image else { return false }
        if state == .fallback && icon === fallback && visible === fallback { return true }
        guard let pixels = artworkPixels(icon), pixels == artworkPixels(visible) else { return false }
        if state == .fallback { return pixels == artworkPixels(fallback) }
        if state == .blue || state == .red {
            guard !icon.isTemplate && !visible.isTemplate && view.contentTintColor == nil else { return false }
        }
        return artworkState(pixels) == state
    }
}

@MainActor
private final class ArtworkRun {
    private let domain = "local.tuckbar.ArtworkQA." + UUID().uuidString
    private let defaults: UserDefaults
    private let visibility = Visibility()
    private let drawer = Drawer()
    private lazy var center = LiveArtworkCenter(drawer: drawer, defaults: defaults)
    private var anchor: NSStatusItem?
    private var fixtures: [ArtworkFixture] = []
    private var hidden = Set<String>()
    private var hostSamples = 0
    private var monitor: Task<Void, Never>?
    private var hostFailure: ArtworkFailure?
    private var controls: [ArtworkControl] = []
    private var selected: [MenuItemRef] = []
    private var finished = false

    init() throws {
        guard let suite = UserDefaults(suiteName: domain) else { throw ArtworkFailure("Missing temporary defaults.") }
        defaults = suite
        drawer.prepareForTesting()
        drawer.didClose = { [weak self] in self?.center.close() }
    }

    private func launch(_ path: String, id: String) async throws -> ArtworkFixture {
        let child = try ArtworkFixture(path, id: id)
        fixtures.append(child)
        try await child.ready()
        return child
    }

    // Only the fixture's initial button is eligible for host resolution.
    // While filtering, sample host membership alone, without reading labels.
    private func host(resolving primary: MenuItemRef? = nil) async -> (live: Bool, count: Int, alias: MenuItemRef?) {
        let owners = fixtures.filter { $0.process.isRunning }.map(\.pid)
        return await withCheckedContinuation { continuation in
            MenuAccess.read({
                MenuItems.withSnapshot {
                    let counts = MenuItems.slotCounts()
                    let alias = primary.flatMap { MenuItems.replacement(for: $0, shouldProceed: { true }) }
                    return (MenuItems.hasLiveBar(), owners.reduce(0) { $0 + (counts[$1] ?? 0) }, alias)
                }
            }) { continuation.resume(returning: $0) }
        }
    }

    private func diagnoseHost(_ primary: MenuItemRef) async -> MenuItemRef? {
        let result: (MenuItemRef?, String) = await withCheckedContinuation { continuation in
            MenuAccess.read({
                MenuItems.withSnapshot { () -> (MenuItemRef?, String) in
                    let found = MenuItems.scan().filter { $0.pid == primary.pid && $0.bundleID == primary.bundleID }
                    func role(_ item: MenuItemRef) -> String {
                        var raw: CFArray?
                        let keys = [kAXRoleAttribute, kAXSubroleAttribute] as CFArray
                        guard let button = MenuItems.artworkButton(item),
                              AXUIElementCopyMultipleAttributeValues(button, keys, [], &raw) == .success,
                              let fields = raw as? [AnyObject], fields.count == 2,
                              let type = fields[0] as? String else { return "unavailable" }
                        let name = type == kAXButtonRole ? "AXButton" : type == kAXMenuBarItemRole ? "AXMenuBarItem" : "other"
                        return fields[1] as? String == "AXMenuExtra" ? name + "/AXMenuExtra" : name
                    }
                    let summary = "fixture host items=\(found.count) extra=\(role(primary))"
                    guard found.count == 1, let item = found.first, MenuItems.hasLiveBar(),
                          MenuItems.slotCounts()[primary.pid] == 1 else {
                        return (nil, summary + " unique live host slot unavailable")
                    }
                    let same = item.sameElement(as: primary)
                    let matches = !item.identifier.isEmpty && item.identifier == primary.identifier
                    let identifier = item.identifier.isEmpty ? "missing" : matches ? "match" : "different"
                    let detail = " host=\(role(item)) element=\(same ? "same" : "distinct") identifier=\(identifier)"
                    return (same || matches ? item : nil, summary + detail)
                }
            }) { continuation.resume(returning: $0) }
        }
        artworkLog("DIAG " + result.1)
        return result.0
    }

    private func monitorHost() {
        // Continue sampling across drawer changes, source removal and relaunch.
        monitor = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                let sample = await self.host()
                guard !Task.isCancelled else { return }
                guard AXIsProcessTrusted(), self.visibility.isFiltering, self.visibility.hidden == self.hidden,
                      sample.count == 0 else {
                    self.hostFailure = ArtworkFailure("The filter was lost or a fixture returned to the host.")
                    return
                }
                if sample.live { self.hostSamples += 1 }
                try? await Task.sleep(nanoseconds: 150 * 1_000_000)
            }
        }
    }

    private func buttons(of child: ArtworkFixture, count: Int) async throws -> [MenuItemRef] {
        let owners = [child.pid: child.id]
        var found: [MenuItemRef] = []
        try await waitForArtwork("verified fixture items") {
            try child.verify()
            found = await withCheckedContinuation { continuation in
                MenuAccess.read({ MenuItems.supplementaryItems(for: owners, skipping: []) }) {
                    continuation.resume(returning: $0)
                }
            }
            return found.count == count
        }
        let names = ["primary", "secondary"].prefix(count).map { "TuckbarStatusFixture." + $0 }
        return try names.map { name in
            guard let item = found.first(where: { $0.identifier == name && $0.pid == child.pid && $0.bundleID == child.id })
            else { throw ArtworkFailure("Unexpected button identity for \(name).") }
            return item
        }
    }

    private func rowButtons() throws -> [NSButton] {
        func find(_ view: NSView) -> [NSButton] {
            if let scroll = view as? NSScrollView {
                return scroll.documentView?.subviews.compactMap { $0 as? NSButton } ?? []
            }
            return view.subviews.flatMap(find)
        }
        guard let panel = NSApp.windows.first(where: { $0.identifier?.rawValue == "TuckbarDrawer" && $0.isVisible }),
              let content = panel.contentView else { throw ArtworkFailure("The fixture drawer closed.") }
        return find(content).sorted { $0.frame.minX < $1.frame.minX }
    }

    private func show(_ items: [MenuItemRef]) throws {
        let window = anchor?.button?.window
        guard let screen = window?.screen ?? NSScreen.screens.first else {
            throw ArtworkFailure("An active display is required.")
        }
        let frame = screen.frame
        let bar = window?.frame ?? CGRect(x: frame.maxX - 190, y: frame.maxY - 38, width: 30, height: 38)
        let entries = ItemPresentation.row(items)
        center.watch(items)
        drawer.show(entries, below: BarAnchor(frame: bar, screen: screen), open: { [weak self] item, _ in
            self?.selected.append(item)
        }, options: { _ in })
        let buttons = try rowButtons()
        try checkArtwork(buttons.count == items.count, "Unexpected drawer item count.")
        controls = try zip(buttons, entries).map { try ArtworkControl($0, fallback: $1.icon) }
        center.open(items)
    }

    private func expect(_ states: [ArtworkState], _ label: String, stable: Double = 0.25,
                        fresh: Bool = false) async throws {
        let initialSamples = hostSamples
        var since: TimeInterval?
        try await waitForArtwork(label, timeout: 9) {
            if let failure = self.hostFailure { throw failure }
            let buttons = try self.rowButtons()
            try checkArtwork(buttons.count == states.count && self.controls.count == states.count, "Drawer changed size.")
            var allMatch = true
            for index in buttons.indices {
                let control = self.controls[index]
                if try !control.matches(buttons[index], states[index]) {
                    if fresh && index == 0 {
                        try checkArtwork(try control.matches(buttons[index], .fallback),
                                         "Previous artwork appeared in a fresh row during \(label).")
                    }
                    allMatch = false
                }
            }
            guard allMatch else {
                try checkArtwork(since == nil, "The correct frame was overwritten during \(label).")
                return false
            }
            let now = ProcessInfo.processInfo.systemUptime
            since = since ?? now
            return self.hostSamples > initialSamples && now - (since ?? now) >= stable
        }
        artworkLog("PASS \(label) [\(states.map(\.rawValue).joined(separator: ", "))]")
    }

    // Exercise the ordinary host-discovered handle while its slot is gone.
    // The drawer must keep that exact click target even when a different AX
    // representation of the same identifiable item supplies the pixels.
    private func checkHostButton(_ item: MenuItemRef, child: ArtworkFixture) async throws {
        center.enabled = true
        try show([item])
        try await expect([.clear], "hidden host button initial artwork", fresh: true)
        for state in [ArtworkState.blue, .red, .clear] {
            try await child.send(state.rawValue)
            try await expect([state], "hidden host button \(state.rawValue)")
        }
        controls[0].button.performClick(nil)
        try checkArtwork(selected.count == 1 && selected[0].sameElement(as: item),
                         "An artwork source replaced the host button's click target.")
        selected.removeAll()
        drawer.close()
        center.enabled = false
    }

    private func checkScalar(_ child: ArtworkFixture, item: MenuItemRef, siblings: [ArtworkState]) async throws {
        try await child.send("noImage")
        try await expect([.fallback] + siblings, "array removed before scalar", stable: 1)
        try await child.send("blue")
        try await child.send("scalarImage")
        let evidence: ScalarEvidence = await withCheckedContinuation { resume in
            MenuAccess.read({ ScalarEvidence.read(item) }) { resume.resume(returning: $0) }
        }
        switch evidence {
        case .failure(let reason): throw ArtworkFailure(reason)
        case .skip(let reason): artworkLog("SKIP scalar AXImageData. " + reason)
        case .png(let data):
            guard let image = NSImage(data: data), let pixels = artworkPixels(image), artworkState(pixels) == .blue
            else { throw ArtworkFailure("Remote scalar data did not contain the synthetic blue image.") }
            try await expect([.blue] + siblings, "scalar AXImageData blue")
            try await child.send("red")
            try await expect([.red] + siblings, "scalar AXImageData red")
            try await child.send("noImage")
            try await expect([.fallback] + siblings, "scalar AXImageData removed", stable: 1)
        }
        try await child.send("clear")
        try await child.send("restoreImage")
        try await expect([.clear] + siblings, "original array restored")
    }

    func exercise(_ paths: [String]) async throws {
        try checkArtwork(center.enabled, "A new profile should prefer original artwork.")
        center.enabled = false
        let optedOut = LiveArtworkCenter(drawer: Drawer(), defaults: defaults)
        try checkArtwork(!optedOut.enabled, "An explicit opt-out must survive reopening.")
        // Keep our own visible host reference even on a clean system with no
        // third-party status items other than the fixtures being hidden.
        anchor = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        anchor?.button?.title = "QA"
        let first = try await launch(paths[0], id: ArtworkFixture.primary)
        let late = paths.count == 2 ? try await launch(paths[1], id: ArtworkFixture.late) : nil
        let primary = try await buttons(of: first, count: 1)[0]
        var hosted: MenuItemRef?
        var observed = false
        for _ in 0..<15 {
            let sample = await host(resolving: primary)
            if sample.live && sample.count == 1 {
                observed = true
                if let alias = sample.alias {
                    try checkArtwork(alias.pid == primary.pid && alias.bundleID == primary.bundleID &&
                                     !alias.identifier.isEmpty && alias.identifier == primary.identifier &&
                                     !alias.isSupplementary && !alias.sameElement(as: primary),
                                     "Wrong host identity for the fixture's primary item.")
                    hosted = alias
                    break
                }
            }
            try await Task.sleep(nanoseconds: 150 * 1_000_000)
        }
        artworkLog(observed ? "PASS initial fixture slot registered" : "SKIP initial native slot unavailable on this host")
        if observed, ProcessInfo.processInfo.environment["TUCKBAR_ARTWORK_DIAGNOSTICS"] == "1" {
            try first.verify()
            if let discovered = await diagnoseHost(primary) { hosted = discovered }
        }
        hidden = Set(fixtures.map(\.id))
        let applied = await withCheckedContinuation { continuation in
            visibility.apply(hidden, keeping: MenuBarPins()) { continuation.resume(returning: $0) }
        }
        try checkArtwork(applied && visibility.hidden == hidden, "Could not isolate the fixture filter.")
        try await waitForArtwork("fixture removal from the host") {
            let sample = await self.host()
            return sample.live && sample.count == 0
        }
        monitorHost()
        if let hosted {
            try await checkHostButton(hosted, child: first)
        } else {
            artworkLog("SKIP host path requires the same element or a distinct button with the same unique identifier")
        }
        try await first.send("addSecond")
        var items = try await buttons(of: first, count: 2)
        var siblings: [ArtworkState] = [.red]
        if let late {
            try await late.send("addFirst")
            try await late.send("blue")
            items += try await buttons(of: late, count: 1)
            siblings.append(.blue)
        }
        try show(items)
        let fallbacks = Array(repeating: ArtworkState.fallback, count: items.count)
        try await expect(fallbacks, "disabled preference", stable: 1)
        drawer.close()
        center.enabled = true
        let persisted = LiveArtworkCenter(drawer: Drawer(), defaults: defaults)
        try checkArtwork(persisted.enabled, "Preference was lost.")
        try show(items)
        try await expect([.clear] + siblings, "initial live frame")
        for (command, state) in [("blue", ArtworkState.blue), ("red", .red), ("clear", .clear),
                                 ("blue", .blue), ("noImage", .fallback), ("red", .fallback),
                                 ("restoreImage", .red), ("duplicateImage", .fallback),
                                 ("clear", .fallback), ("restoreImage", .clear)] {
            try await first.send(command)
            try await expect([state] + siblings, command, stable: state == .fallback ? 1 : 0.25)
        }
        if ProcessInfo.processInfo.environment["TUCKBAR_CHECK_SCALAR_IMAGE"] == "1" {
            try await checkScalar(first, item: items[0], siblings: siblings)
        }
        center.enabled = false
        try await expect(fallbacks, "disable while open", stable: 1)
        center.enabled = true
        try await expect([.clear] + siblings, "enable while open")
        for control in controls { control.button.performClick(nil) }
        try checkArtwork(selected.count == items.count && zip(selected, items).allSatisfy { $0.sameElement(as: $1) },
                         "A button changed its click destination during image refresh.")
        try await first.send("blue")
        drawer.close()
        try await first.send("red")
        try show(items)
        try await expect([.red] + siblings, "latest frame after reopening", stable: 1, fresh: true)

        let remaining = items.filter { $0.pid != first.pid }
        let rest: [ArtworkState] = late == nil ? [] : [.blue]
        center.watch(remaining)
        try await expect([.fallback, .fallback] + rest, "removed owner cannot repaint", stable: 1)
        drawer.close()
        try await first.send("quit")
        try await waitForArtwork("old owner exit") {
            !first.process.isRunning && NSRunningApplication.runningApplications(withBundleIdentifier: first.id).isEmpty
        }
        let relaunched = try await launch(paths[0], id: first.id)
        var replacement = try await buttons(of: relaunched, count: 1)
        try checkArtwork(!replacement[0].sameElement(as: items[0]), "An exited owner's button was reused.")
        replacement += remaining
        try show(replacement)
        try await expect([.clear] + rest, "new process starts clear", stable: 1, fresh: true)
        try await relaunched.send("blue")
        try await expect([.blue] + rest, "relaunch receives fresh artwork")
        try await relaunched.send("clear")
        try await expect([.clear] + rest, "relaunch clears artwork", stable: 1)
        artworkLog("PASS \(hostSamples) live host samples with zero fixture slots")
    }

    func finish(_ code: Int32, _ reason: String) async {
        guard !finished else { return }
        finished = true
        monitor?.cancel()
        drawer.close()
        center.stop()
        fixtures.forEach { $0.stop() }
        try? await Task.sleep(nanoseconds: 350 * 1_000_000)
        for child in fixtures where child.process.isRunning { child.process.terminate() }
        visibility.restore()
        if let anchor { NSStatusBar.system.removeStatusItem(anchor) }
        defaults.removePersistentDomain(forName: domain)
        artworkLog(reason)
        exit(code)
    }
}

@main @MainActor
private enum ArtworkTests {
    static func main() {
        let paths = Array(CommandLine.arguments.dropFirst())
        guard (1...2).contains(paths.count), Bundle.main.bundleIdentifier == "local.tuckbar.ArtworkQA",
              AXIsProcessTrusted(), BarMode.current == .hosted,
              NSRunningApplication.runningApplications(withBundleIdentifier: "local.tuckbar.MenuDrawer").isEmpty
        else {
            artworkLog("BLOCKED artwork QA requires a hosted menu bar, its own trusted app, status fixtures and no running Tuckbar.")
            exit(2)
        }
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        guard let run = try? ArtworkRun() else { artworkLog("BLOCKED no disposable suite"); exit(2) }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120 * 1_000_000_000)
            await run.finish(1, "FAIL artwork QA timed out.")
        }
        Task { @MainActor in
            do {
                try await run.exercise(paths)
                await run.finish(0, "PASS artwork QA")
            } catch let failure as ArtworkFailure {
                await run.finish(1, "FAIL \(failure)")
            } catch {
                await run.finish(1, "FAIL artwork QA scheduling or fixture error.")
            }
        }
        withExtendedLifetime(run) { app.run() }
    }
}
