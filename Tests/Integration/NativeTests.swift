
// Native-only compilation unit follows AppController, MenuItems, LiveArtwork
// and Drawer. No accessibility actions are sent to the observed applications.
// TUCKBAR_CHECK_ISTAT_UPDATES=1 compares three native meters for seven seconds.
private struct NativeFailure: Error {
    let reason: String
    init(_ reason: String) { self.reason = reason }
}

private func nativeCheck(_ condition: Bool, _ reason: String) throws {
    if !condition { throw NativeFailure(reason) }
}

private func nativeLog(_ line: String) {
    print(line)
    fflush(stdout)
}

private struct NativeOwner {
    let app: NSRunningApplication
    let id: String
    let pid: pid_t
    var meter: Bool { BarPolicy.nativeMeter(id) }
    var current: Bool {
        !app.isTerminated && app.bundleIdentifier == id &&
            app.isEqual(NSRunningApplication(processIdentifier: pid))
    }

    static func running() -> [NativeOwner] {
        let owners = NSWorkspace.shared.runningApplications.compactMap { app -> NativeOwner? in
            guard !app.isTerminated, let id = app.bundleIdentifier,
                  MenuBarPins.liveApps.contains(id) || BarPolicy.nativeMeter(id) else { return nil }
            return NativeOwner(app: app, id: id, pid: app.processIdentifier)
        }.sorted { $0.id < $1.id }
        for owner in owners {
            let bundle = owner.app.bundleURL.flatMap(Bundle.init(url:))
            let raw = bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            let version = raw.flatMap { text in
                text.count <= 40 && text.allSatisfy { $0.isNumber || $0 == "." } ? text : nil
            } ?? "unknown"
            nativeLog("INFO \(owner.id) version \(version)")
        }
        if !owners.contains(where: { $0.id.hasPrefix("com.openai.") }) { nativeLog("SKIP ChatGPT unavailable") }
        if !owners.contains(where: { $0.id == BadgeState.weChat }) { nativeLog("SKIP WeChat unavailable") }
        if !owners.contains(where: { $0.meter }) { nativeLog("SKIP iStat unavailable") }
        return owners
    }
}

private struct NativeBar {
    var live: Bool
    var slots: [pid_t: Int]
    var visible: [pid_t: Int]
    var checked: [pid_t: Int] = [:]
    var actions: [pid_t: Int] = [:]
    var items: [MenuItemRef] = []

    func report(_ owner: NativeOwner) -> String {
        let pid = owner.pid
        let action = actions[pid] != nil ? "available" : checked[pid] != nil ? "not-advertised" : "unverified"
        return "\(owner.id) slots=\(slots[pid, default: 0]) laid-out=\(visible[pid, default: 0]) action=\(action)"
    }
}

private struct NativeSignal {
    let frame: ArtworkReader.Frame?
    let action: String
    var category: String {
        let image = frame?.bitmap != nil
        switch frame?.mark {
        case .blueDot: return image ? "image/blue-status" : "blue-status"
        case .redDot: return image ? "image/red-status" : "red-status"
        case .embeddedCount: return "image/embedded-badge"
        case nil: return image ? "image" : "no-verified-artwork"
        }
    }
}

// Keep neither meter readings nor a reusable fingerprint. A changing value
// type, an identity change or a gap in observations cannot establish an update.
private struct MeterToken: Hashable {
    let numeric: Bool
    let digest: Int

    init?(_ value: AnyObject, salt: UInt64) {
        var transient = Hasher()
        transient.combine(salt)
        if let text = (value as? String) ?? (value as? NSAttributedString)?.string,
           text.utf16.count <= 512, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            numeric = false
            transient.combine(text)
        } else if CFGetTypeID(value) == CFNumberGetTypeID(), let number = value as? NSNumber,
                  number.doubleValue.isFinite {
            numeric = true
            transient.combine(number.doubleValue)
        } else { return nil }
        digest = transient.finalize()
    }
}

private struct MeterVisit {
    static let attributes = [kAXTitleAttribute, kAXValueAttribute, kAXValueDescriptionAttribute]
    let poll: Int
    let time: TimeInterval
    let tokens: [String: MeterToken]

    static func changed(_ key: String, in visits: [MeterVisit]) -> Bool? {
        let usable = visits.filter { $0.tokens[key] != nil }
        guard usable.count >= 3, usable.last!.time - usable[0].time >= 2,
              Set(usable.map { $0.tokens[kAXRoleAttribute] }).count == 1,
              Set(usable.map { $0.tokens[kAXIdentifierAttribute] }).count == 1,
              Set(usable.map { $0.tokens[key]?.numeric }).count == 1 else { return nil }
        var result: Bool?
        for (a, b) in zip(usable, usable.dropFirst()) where b.poll == a.poll + 1 {
            if a.tokens[key] != b.tokens[key] { return true }
            result = false
        }
        return result
    }
}

private struct MeterSample {
    let slots: Int
    let laidOut: Int
    let chatAbsent: Bool
    let direct: Set<AXUIElement>
    var otherRole = 0, hiddenFlag = 0, disabledFlag = 0, missingRole = 0
    var controls = Set<AXUIElement>()
    var tokens = [AXUIElement: [String: MeterToken]]()
}

private extension MenuItems {
    // Normal checks inspect only slot membership and supported actions.
    static func nativeAction(_ element: AXUIElement, owner: pid_t) -> Bool? {
        var pid: pid_t = 0
        var raw: CFArray?
        guard AXUIElementGetPid(element, &pid) == .success, pid == owner,
              AXUIElementSetMessagingTimeout(element, 0.075) == .success,
              AXUIElementCopyActionNames(element, &raw) == .success,
              let names = raw as? [String] else { return nil }
        return names.contains(kAXPressAction) || names.contains(kAXShowMenuAction)
    }

    // The opt-in comparison uses one live copy of the bar and never reads a
    // value from a placeholder, an unrelated owner or a positional guess.
    static func meterSample(_ owner: NativeOwner, hidden: Set<pid_t>, salt: UInt64,
                            locked: Set<AXUIElement>?) -> MeterSample? {
        guard owner.id == "com.bjango.istatmenus.status", owner.current else { return nil }
        let windows = bars()
        guard !windows.isEmpty, windows.allSatisfy(\.complete), windows.contains(where: { $0.liveCount > 0 })
        else { return nil }
        let copies = windows.sorted { $0.liveCount > $1.liveCount }.map { $0.buttons.filter { $0.pid == owner.pid } }
        let laidOut = copies.map { $0.filter { !$0.frame.isEmpty } }
        let direct = laidOut.map { $0.filter { !$0.placeholder } }.max { $0.count < $1.count } ?? []
        let absent = windows.allSatisfy { !$0.buttons.contains { hidden.contains($0.pid) } }
        var sample = MeterSample(slots: copies.map(\.count).max() ?? 0, laidOut: laidOut.map(\.count).max() ?? 0,
                                 chatAbsent: absent, direct: Set(direct.map(\.element)))
        guard absent, sample.slots == 3, sample.laidOut == 3,
              locked != nil || sample.direct.count == 3 else { return sample }
        for button in sample.direct where locked?.contains(button) != false {
            guard nativeAction(button, owner: owner.pid) == true else { continue }
            sample.controls.insert(button)
            // AXHidden describes an application. The nonempty native host
            // frame establishes layout. Report advertised actions separately
            // from the optional flags, without inferring whether a click works.
            guard let fields = read(button, [kAXRoleAttribute, kAXHiddenAttribute, kAXEnabledAttribute], timeout: 0.075),
                  let role = fields[0] as? String else { sample.missingRole += 1; continue }
            if role != kAXButtonRole && role != kAXMenuBarItemRole { sample.otherRole += 1 }
            if fields[1] as? Bool == true { sample.hiddenFlag += 1 }
            if fields[2] as? Bool == false { sample.disabledFlag += 1 }
            guard role == kAXButtonRole || role == kAXMenuBarItemRole, owner.current else { continue }
            sample.tokens[button] = autoreleasepool { () -> [String: MeterToken]? in
                let keys = [kAXRoleAttribute, kAXIdentifierAttribute] + MeterVisit.attributes
                guard let values = read(button, keys, timeout: 0.075), values[0] as? String == role,
                      owner.current else { return nil }
                return Dictionary(uniqueKeysWithValues: zip(keys, values)).compactMapValues { MeterToken($0, salt: salt) }
            }
        }
        return sample
    }

    static func nativeBar(_ owners: [NativeOwner]) -> NativeBar {
        withSnapshot {
            let selected = Dictionary(uniqueKeysWithValues: owners.filter(\.current).map { ($0.pid, $0) })
            let windows = bars().map { bar -> Bar in
                let entries = bar.buttons.filter { selected[$0.pid] != nil }
                return Bar(buttons: entries, liveCount: bar.liveCount, complete: bar.complete)
            }
            let counts = hostCounts(in: windows)
            // A slot can have a frame but only a placeholder application link.
            // Never attribute an action to that link or infer one by position.
            let laidOut = hostCounts(in: windows.map { bar in
                Bar(buttons: bar.buttons.filter { !$0.frame.isEmpty })
            })
            // Without a QA status button, the meters can be the only live
            // host links left after hiding the two chat applications.
            let live = hasLiveBar() || (windows.allSatisfy(\.complete) && windows.contains { $0.liveCount > 0 })
            var result = NativeBar(live: live, slots: counts, visible: laidOut)
            let entries = discover(in: windows, counts: counts)
            let handles = Dictionary(grouping: entries, by: \.pid).mapValues { Set($0.map(\.element)) }
            for entry in entries.sorted(by: { $0.frame.minX < $1.frame.minX }) {
                guard let owner = selected[entry.pid], !entry.frame.isEmpty else { continue }
                if let action = nativeAction(entry.element, owner: owner.pid) {
                    result.checked[owner.pid, default: 0] += 1
                    if action { result.actions[owner.pid, default: 0] += 1 }
                }
                guard !owner.meter,
                      let fields = read(entry.element, [kAXRoleAttribute, kAXIdentifierAttribute]),
                      let role = fields[0] as? String, role == kAXButtonRole || role == kAXMenuBarItemRole,
                      ClassicMenu.optionalField(fields[1], as: String.self), owner.current
                else { continue }
                let identifier = (fields[1] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let item = MenuItemRef(bundleID: owner.id, pid: owner.pid, name: owner.id, detail: "",
                                       slot: result.items.count, frame: entry.frame, button: entry.element,
                                       identifier: identifier, fromHit: entry.placeholder,
                                       originalOwner: owner.app, knownButtons: handles[entry.pid] ?? [])
                if artworkButton(item) != nil { result.items.append(item) }
            }
            return result
        }
    }

    static func nativeSignals(_ items: [MenuItemRef]) -> [NativeSignal] {
        var extras = [pid_t: [MenuItemRef]]()
        let ticket = Progress(totalUnitCount: 1)
        return items.map { item in
            let unique = !item.identifier.isEmpty && items.filter { item.matches($0) }.count == 1
            let action = artworkButton(item).flatMap { nativeAction($0, owner: item.pid) }
            let frame = ArtworkReader.read(item, previous: nil, deadline: .now() + 0.42,
                                           ticket: ticket, allowAlias: unique, extras: &extras)
            return NativeSignal(frame: frame, action: action.map { $0 ? "available" : "not-advertised" } ?? "unverified")
        }
    }
}

private extension Drawer {
    // Called synchronously after showDrawer, before the event loop resumes.
    // No keyboard, pointer or accessibility action can reach a native owner.
    func makeNativeInspectionOnly() {
        panel.ignoresMouseEvents = true
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        for button in buttons {
            button.activate = {}
            button.context = {}
            button.isEnabled = false
        }
    }

    func nativeRendering(_ items: [MenuItemRef], readings: [NativeSignal]) -> [String]? {
        // The row's final button opens settings and has no artwork source.
        guard isVisible, buttons.count == items.count + 1, readings.count == items.count,
              owners == items.map(\.bundleID) else { return nil }
        let staticIcons = ItemPresentation.row(items).map(\.icon)
        var results = [String]()
        var dots = Set<String>()
        for index in items.indices {
            let owner = items[index].bundleID
            let button = buttons[index]
            let observed = readings[index].frame
            let frame = artwork[index]
            let number = counts[owner]
            let first = button === badgeTargets[owner]
            guard let icon = button.image,
                  let view = button.subviews.compactMap({ $0 as? NSImageView }).first,
                  view.image === icon, !view.isHiddenOrHasHiddenAncestor,
                  (observed?.bitmap != nil) == (frame?.image != nil), observed?.mark == frame?.mark
            else { return nil }
            var shown = frame
            if let number {
                if !first || frame?.mark != .embeddedCount(number) { shown = nil }
            } else if case .embeddedCount = frame?.mark {
                shown = nil
            } else if frame?.mark == .blueDot || frame?.mark == .redDot {
                if !dots.insert(owner).inserted { shown = nil }
            }
            let embedded = number != nil && shown?.mark == number.map(ArtworkMark.embeddedCount)
            let shouldHaveNumber = first && number != nil && !embedded
            let badges = button.subviews.compactMap { $0 as? UnreadBadge }
            let marks = button.subviews.compactMap { $0 as? StatusDot }
            guard badges.count == (shouldHaveNumber ? 1 : 0), !shouldHaveNumber || badges[0].value == number,
                  marks.count == (shown?.needsDot == true ? 1 : 0),
                  icon === (shown?.image ?? staticIcons[index]) else { return nil }
            if let dot = marks.first, dot.color != (shown?.mark == .blueDot ? NSColor.systemBlue : .systemRed) {
                return nil
            }
            results.append(shown?.image != nil ? "live-image" : "static-fallback")
        }
        return results
    }
}

private extension LiveArtworkCenter {
    func nativeSamplingMatches(_ readings: [NativeSignal]) -> Bool {
        guard enabled, ticket != nil, next != nil, readings.count == entries.count else { return false }
        return readings.indices.allSatisfy { index in
            let expected = readings[index].frame
            return frames[index]?.data == expected?.data && frames[index]?.mark == expected?.mark
        }
    }
}

@MainActor
private func nativeRead<T>(_ body: @escaping () -> T) async -> T {
    await withCheckedContinuation { resume in
        MenuAccess.read(body) { resume.resume(returning: $0) }
    }
}

private extension AppController {
    func prepareNativeQA() {
        drawer.prepareForTesting()
        // BadgeCenter expects an NSStatusItem. Detach it synchronously before
        // the event loop starts, without installing any menu bar control.
        status = NSStatusBar.system.statusItem(withLength: 0)
        NSStatusBar.system.removeStatusItem(status)
        drawer.didClose = { [weak self] in self?.artwork.close() }
        transition(to: .paused)
    }

    func endNativeQA() {
        drawer.close()
        stopTracking()
        visibility.restore()
    }

    // Use the controller's menu action in its deferred state. Applying the
    // restricted selection directly avoids discovering or filtering other apps.
    func nativeSelection(toggle: Bool, pinned: Bool) async throws {
        guard AXIsProcessTrusted() else { throw NativeFailure("Accessibility access was lost") }
        transition(to: .paused)
        if toggle {
            let menu = pinMenu()
            guard let index = menu.items.firstIndex(where: { $0.action == #selector(toggleLiveApps) }),
                  menu.items[index].isEnabled, menu.items[index].state == (pinned ? .off : .on)
            else { throw NativeFailure("Combined pin action missing or inconsistent") }
            menu.performActionForItem(at: index)
            let saved = Set(defaults.stringArray(forKey: MenuBarPins.key) ?? [])
            try nativeCheck(saved == pins.identifiers, "Pin preferences did not persist in the test suite")
        }
        try nativeCheck(pins.identifiers == (pinned ? MenuBarPins.liveApps : []), "Unexpected native pin group")
        let requested = Set(chosenItems.map(\.bundleID))
        try nativeCheck(requested.isSubset(of: MenuBarPins.liveApps), "Unrelated owner in test selection")
        let ok = await withCheckedContinuation { resume in
            visibility.apply(requested, keeping: pins) { resume.resume(returning: $0) }
        }
        try nativeCheck(ok && visibility.hidden == requested && !visibility.hidden.contains(where: BarPolicy.nativeMeter),
                        "Unexpected visibility change")
        transition(to: .ready)
        watchHiddenItems()
        if pinned {
            try nativeCheck(chosenItems.isEmpty && badges.values.isEmpty && BadgeTotal.display(badges.values) == nil,
                            "Pinned owner contributed to the unread total")
        }
    }

    func nativeDrawer(_ label: String) async throws {
        let items = chosenItems
        try nativeCheck(!items.isEmpty && artwork.enabled, "Missing hidden native controls")
        showDrawer()
        drawer.makeNativeInspectionOnly()
        defer { drawer.close() }
        for _ in 0..<6 {
            let readings = await nativeRead { MenuItems.nativeSignals(items) }
            if artwork.nativeSamplingMatches(readings),
               let rendering = drawer.nativeRendering(items, readings: readings) {
                for index in items.indices {
                    let status = readings[index]
                    nativeLog("PASS \(label) \(items[index].bundleID) \(status.category) \(rendering[index]) action=\(status.action)")
                }
                try nativeCheck(badges.values.keys.allSatisfy { $0 == BadgeState.weChat },
                                "Unexpected non-messaging badge")
                return
            }
            try await Task.sleep(nanoseconds: 220 * 1_000_000)
        }
        throw NativeFailure("Native drawer and freshly sampled artwork disagree during \(label)")
    }

    func verifyNativeBar(_ owners: [NativeOwner], baseline: NativeBar, hidden: Bool, stage: String) async throws {
        var consecutive = 0
        for _ in 0..<20 {
            try nativeCheck(AXIsProcessTrusted() && owners.allSatisfy(\.current), "Native owner or access changed")
            let bar = await nativeRead { MenuItems.nativeBar(owners) }
            var matches = bar.live
            for owner in owners {
                let pid = owner.pid
                let expected = hidden && !owner.meter ? 0 : baseline.slots[pid, default: 0]
                let present = bar.slots[pid, default: 0] == expected
                let visible = bar.visible[pid, default: 0] >= baseline.visible[pid, default: 0]
                let actionable = bar.actions[pid, default: 0] >= baseline.actions[pid, default: 0]
                if bar.live && owner.meter {
                    try nativeCheck(present && visible, "An iStat meter left the native menu during \(stage)")
                }
                matches = matches && present && (expected == 0 || (visible && actionable))
            }
            consecutive = matches ? consecutive + 1 : 0
            if consecutive >= 2 {
                for owner in owners {
                    nativeLog("PASS \(stage) \(bar.report(owner))")
                }
                if stage == "pinned" {
                    try nativeCheck(badges.values.isEmpty && BadgeTotal.display(badges.values) == nil,
                                    "A pinned badge returned to the total")
                }
                return
            }
            try await Task.sleep(nanoseconds: 150 * 1_000_000)
        }
        throw NativeFailure("Native host slots or action availability did not settle during \(stage)")
    }

    func checkMeterUpdates(_ owners: [NativeOwner], baseline: NativeBar) async throws {
        let matches = owners.filter { $0.id == "com.bjango.istatmenus.status" }
        guard matches.count == 1, let meter = matches.first else {
            nativeLog("SKIP iStat updates require one verified native status process")
            return
        }
        guard baseline.slots[meter.pid] == 3 else {
            nativeLog("SKIP iStat updates require the three-meter configuration")
            return
        }
        let hidden = Set(chosenItems.map(\.pid)), salt = UInt64.random(in: .min ... .max)
        let start = ProcessInfo.processInfo.systemUptime
        var first: TimeInterval?, last: TimeInterval = 0
        // Missing a poll does not invalidate earlier observations. Keep the
        // exact control as the key, with no matching by title, index or frame.
        var locked: Set<AXUIElement>?
        var history = [AXUIElement: [MeterVisit]]()
        var samples = 0, incomplete = 0, empty = 0, direct = 0, actions = 0, missingTitle = 0
        var hiddenFlags = 0, disabledFlags = 0, otherRoles = 0, missingRoles = 0
        repeat {
            try nativeCheck(AXIsProcessTrusted() && owners.allSatisfy(\.current) && visibility.isFiltering && !hidden.isEmpty &&
                            !visibility.hidden.contains(meter.id), "Lost the filtered iStat test conditions")
            let handles = locked
            if let sample = await nativeRead({ MenuItems.meterSample(meter, hidden: hidden, salt: salt, locked: handles) }) {
                try nativeCheck(sample.chatAbsent && sample.slots == baseline.slots[meter.pid] &&
                                sample.laidOut >= baseline.visible[meter.pid, default: 0],
                                "The chat filter or iStat layout changed during sampling")
                last = ProcessInfo.processInfo.systemUptime
                first = first ?? last
                samples += 1
                if locked == nil && sample.direct.count == 3 { locked = sample.direct }
                if sample.controls.isEmpty { empty += 1 }
                direct = max(direct, sample.direct.count)
                actions = max(actions, sample.controls.count)
                hiddenFlags += sample.hiddenFlag
                disabledFlags += sample.disabledFlag
                otherRoles += sample.otherRole
                missingRoles += sample.missingRole
                for element in sample.controls {
                    let tokens = sample.tokens[element] ?? [:]
                    if tokens[kAXTitleAttribute] == nil { missingTitle += 1 }
                    history[element, default: []].append(MeterVisit(poll: samples + incomplete, time: last, tokens: tokens))
                }
            } else {
                incomplete += 1
            }
            if last - (first ?? last) >= 7 { break }
            try await Task.sleep(nanoseconds: 700 * 1_000_000)
        } while ProcessInfo.processInfo.systemUptime - start < 9
        let stable = history.values.filter { visits in
            visits.count >= max(3, (samples - empty + 1) / 2) && visits.last!.time - visits[0].time >= 3
        }
        nativeLog("INFO iStat samples=\(samples) incomplete=\(incomplete) empty=\(empty) direct-max=\(direct) " +
                  "action-max=\(actions) stable=\(stable.count) no-title=\(missingTitle) " +
                  "other-role=\(otherRoles) missing-role=\(missingRoles) AXHidden=\(hiddenFlags) AXDisabled=\(disabledFlags)")
        guard let first, last - first >= 6, !stable.isEmpty else {
            nativeLog("SKIP iStat updates require repeated action-capable handles in a six-second or longer sample")
            return
        }
        nativeLog("PASS iStat filtered slots=\(baseline.slots[meter.pid, default: 0]) stable-action-capable=\(stable.count)")
        for key in MeterVisit.attributes {
            let results = stable.compactMap { MeterVisit.changed(key, in: $0) }
            if results.isEmpty {
                nativeLog("SKIP iStat \(key) comparable=0")
            } else if results.contains(true) {
                nativeLog("PASS iStat \(key) comparable=\(results.count) changed=true while chat apps stayed filtered")
            } else {
                nativeLog("SKIP iStat \(key) comparable=\(results.count) changed=false during the sample")
            }
        }
    }

    func runNativeQA() async throws -> Bool {
        let running = NativeOwner.running()
        guard !running.isEmpty else { nativeLog("SKIP no target apps running"); return false }
        var initial = await nativeRead { MenuItems.nativeBar(running) }
        for _ in 0..<8 where !initial.live || initial.slots.isEmpty {
            try await Task.sleep(nanoseconds: 200 * 1_000_000)
            initial = await nativeRead { MenuItems.nativeBar(running) }
        }
        try nativeCheck(initial.live, "A complete native host was unavailable")
        let owners = running.filter { owner in
            let slots = initial.slots[owner.pid, default: 0]
            guard slots > 0 else { nativeLog("SKIP \(owner.id) no native slots"); return false }
            nativeLog("PASS before \(initial.report(owner))")
            if !owner.meter && initial.items.filter({ $0.pid == owner.pid }).count != slots {
                nativeLog("SKIP \(owner.id) incomplete verified controls")
                return false
            }
            return true
        }
        let retained = initial.items.filter { item in owners.contains(where: { $0.pid == item.pid }) }
        guard !retained.isEmpty else { nativeLog("SKIP no verified native chat controls"); return false }
        catalog = retained
        let before = await nativeRead { MenuItems.nativeSignals(retained) }
        for index in retained.indices {
            nativeLog("INFO before \(retained[index].bundleID) \(before[index].category) action=\(before[index].action)")
        }
        try nativeCheck(artwork.enabled, "Live icons should default on in a new suite")
        try await nativeSelection(toggle: false, pinned: false)
        try await verifyNativeBar(owners, baseline: initial, hidden: true, stage: "filtered")
        if ProcessInfo.processInfo.environment["TUCKBAR_CHECK_ISTAT_UPDATES"] == "1" {
            try await checkMeterUpdates(owners, baseline: initial)
        }
        try await nativeDrawer("open")
        try await nativeDrawer("reopen")
        try await verifyNativeBar(owners, baseline: initial, hidden: true, stage: "after drawer")
        try await nativeSelection(toggle: true, pinned: true)
        try await verifyNativeBar(owners, baseline: initial, hidden: false, stage: "pinned")
        nativeLog("PASS combined pin restored host slots and excluded pinned badges")
        try await nativeSelection(toggle: true, pinned: false)
        try await verifyNativeBar(owners, baseline: initial, hidden: true, stage: "unpinned")
        stopTracking()
        visibility.restore()
        try await verifyNativeBar(owners, baseline: initial, hidden: false, stage: "restored")
        return true
    }
}

@main @MainActor
private enum NativeTests {
    static func main() {
        guard CommandLine.arguments.count == 1, Bundle.main.bundleIdentifier == "local.tuckbar.NativeQA",
              AXIsProcessTrusted(), BarMode.current == .hosted,
              NSRunningApplication.runningApplications(withBundleIdentifier: "local.tuckbar.MenuDrawer").isEmpty
        else {
            nativeLog("BLOCKED Native QA needs a hosted menu bar, its own trusted app and no running Tuckbar")
            exit(2)
        }
        let domain = "local.tuckbar.NativeQA." + UUID().uuidString
        guard let suite = UserDefaults(suiteName: domain) else { nativeLog("BLOCKED no temporary suite"); exit(2) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let controller = AppController(defaults: suite)
        controller.prepareNativeQA()
        nativeLog("INFO \(ProcessInfo.processInfo.operatingSystemVersionString)")
        func finish(_ code: Int32, _ message: String) -> Never {
            controller.endNativeQA()
            suite.removePersistentDomain(forName: domain)
            nativeLog(message)
            exit(code)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 55) { finish(1, "FAIL native checks timed out") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            Task { @MainActor in
                do {
                    guard try await controller.runNativeQA() else {
                        finish(2, "SKIP native status QA needs at least one verified chat control")
                    }
                    finish(0, "PASS native status QA completed")
                } catch let error as NativeFailure {
                    finish(1, "FAIL \(error.reason)")
                } catch {
                    finish(1, "FAIL native checks interrupted")
                }
            }
        }
        app.run()
    }
}
