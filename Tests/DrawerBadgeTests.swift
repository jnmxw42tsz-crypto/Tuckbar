import AppKit

// Compile together with Drawer.swift as one source to exercise its private
// content builder without showing the panel or installing event monitors.
struct MenuItemRef {
    let bundleID: String
    var isSystem: Bool { bundleID.hasPrefix("com.apple.menuextra.") }
}
struct DrawerEntry {
    let item: MenuItemRef
    let icon: NSImage
    let isApplicationIcon: Bool
    let title: String
    let ordinal: Int?
}
func L(_ english: String, _ chinese: String) -> String { english }

// An offscreen panel has no window number, so direct synthetic events
// need a destination without posting anything to the application queue.
private final class DrawerKey: NSEvent {
    weak var destination: NSWindow?
    var code: UInt16 = 0
    var flags: NSEvent.ModifierFlags = []
    var text = ""
    var time: TimeInterval = 0
    var repeated = false
    override var window: NSWindow? { destination }
    override var type: NSEvent.EventType { .keyDown }
    override var keyCode: UInt16 { code }
    override var modifierFlags: NSEvent.ModifierFlags { flags }
    override var characters: String? { text }
    override var timestamp: TimeInterval { time }
    override var isARepeat: Bool { repeated }
}

@main
enum DrawerBadgeTests {
    @MainActor static func main() {
        _ = NSApplication.shared
        let drawer = Drawer()
        drawer.checkClose()
        drawer.checkIconGeometry()
        drawer.checkBadges()
        drawer.checkStatusSequence()
        drawer.checkTemporaryReveal()
        drawer.checkKeyboard()
        drawer.checkDuplicateTitles()
        drawer.checkMovingTray()
    }
}

private extension Drawer {
    func checkMovingTray() {
        let screen = NSScreen()
        let initial = NSRect(x: 100, y: 100, width: 26, height: 26)
        var live: NSRect?
        var failures = 0
        // A mouse-down delivered to the tray also generates its own
        // mouse-up action. Dismissing early would toggle the row back on.
        func check(_ frame: NSRect?, at x: CGFloat, keepOpen: Bool, resizing: Bool = false) {
            panel.contentView = makeContent([], widthLimit: 220, open: { _, _ in preconditionFailure() },
                                            options: { _ in preconditionFailure() })
            anchor = BarAnchor(frame: initial, screen: screen)
            live = initial
            anchor?.liveTrayFrame = { live }
            let dismiss = outsideClickHandler()
            if resizing { statusImageWidthChanged(by: 15) }
            live = frame
            dismiss(NSPoint(x: x, y: 101))
            if (anchor != nil) != keepOpen {
                print("FAIL: tray moved while the row was open", x, keepOpen, resizing)
                failures += 1
            }
            close()
        }
        let moved = NSRect(x: 190, y: 103, width: 26, height: 20)
        check(moved, at: 194, keepOpen: true)
        check(moved, at: 107, keepOpen: false)
        check(moved.insetBy(dx: -11, dy: 0), at: 181, keepOpen: true, resizing: true)
        check(nil, at: 90, keepOpen: true, resizing: true)
        check(.null, at: 107, keepOpen: true)
        check(moved.offsetBy(dx: 0, dy: 900), at: 107, keepOpen: true)
        if failures != 0 { exit(1) }
        print("Moving and resized trays kept a single click target without shifting the open row.")
    }

    func checkDuplicateTitles() {
        let ids = ["test.reader", "test.helper", "test.blank", "test.other", "test.literal", "test.options"]
        let names = ["Reader", "reader", "  ", "Other", "Reader · test.reader", "Tuckbar options"]
        let entries = ids.indices.map {
            DrawerEntry(item: MenuItemRef(bundleID: ids[$0]), icon: NSImage(size: NSSize(width: 16, height: 16)),
                        isApplicationIcon: false, title: names[$0], ordinal: nil)
        }
        var opened: [String] = []
        panel.contentView = makeContent(entries, widthLimit: 250,
                                        open: { item, _ in opened.append(item.bundleID) },
                                        options: { _ in preconditionFailure() })
        defer { close() }
        for index in [0, 1, 2, 4, 5] {
            let label = buttons[index].accessibilityLabel() ?? ""
            if !label.contains(ids[index]) || label != buttons[index].toolTip {
                print("FAIL: ambiguous drawer label and tooltip", label, "for", ids[index])
                exit(1)
            }
        }
        precondition(Set(buttons.compactMap { $0.accessibilityLabel() }).count == buttons.count)
        precondition(buttons[3].accessibilityLabel() == "Other")
        precondition(buttons.last?.accessibilityLabel() == "Tuckbar options")
        let event = DrawerKey()
        event.destination = panel
        event.text = "r"
        for index in 0...1 {
            event.time += 0.1
            precondition(handleKey(event) && highlighted == index)
            buttons[index].activate()
        }
        precondition(opened == Array(ids.prefix(2)), "Disambiguating labels cannot redirect activation")
        print("Distinct drawer labels, repeated-letter selection and original targets passed.")
    }

    func checkClose() {
        var calls = 0
        didClose = { calls += 1 }
        defer { didClose = nil }
        close()
        close()
        precondition(calls == 0, "Closing an uninstalled row cannot schedule work")
        for expected in 1...2 {
            let entry = DrawerEntry(item: MenuItemRef(bundleID: "example.test"), icon: NSImage(),
                                    isApplicationIcon: false, title: "Example", ordinal: nil)
            panel.contentView = makeContent([entry], widthLimit: 200, open: { _, _ in preconditionFailure() },
                                            options: { _ in preconditionFailure() })
            close()
            close()
            precondition(calls == expected, "An installed row sends one close callback")
            precondition(buttons.isEmpty && panel.contentView == nil && !isVisible)
        }
        print("Drawer repeated close passed.")
    }

    func checkKeyboard() {
        let names = ["Alpha", "Beta", "Gamma", "Delta", "WARP", "WeChat", "Cockpit Tools",
                     "Coffee", "Café", "微信", "Delta 2 · SecretDetail", "System"]
        let entries = names.enumerated().map { index, name in
            let owner = index == 5 ? BadgeState.weChat : index == 11 ? "com.apple.menuextra.test" : "test.\(index)"
            return DrawerEntry(item: MenuItemRef(bundleID: owner), icon: NSImage(size: NSSize(width: 18, height: 18)),
                               isApplicationIcon: false, title: name, ordinal: index == 10 ? 2 : nil)
        }
        var opened = [String](), revealed = [String](), settings = 0, checks = 0
        func check(_ condition: Bool, _ message: String) {
            precondition(condition, message)
            checks += 1
        }
        @MainActor func build() {
            panel.contentView = makeContent(entries, widthLimit: 180, open: { item, _ in opened.append(item.bundleID) },
                                            options: { _ in settings += 1 }, reveal: { revealed.append($0.bundleID) })
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        var time: TimeInterval = 1
        let other = NSPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        @MainActor @discardableResult func key(_ code: UInt16, _ text: String = "", flags: NSEvent.ModifierFlags = [],
                                               repeated: Bool = false, elsewhere: Bool = false) -> Bool {
            let event = DrawerKey()
            event.destination = elsewhere ? other : panel
            event.code = code
            event.text = text
            event.flags = flags
            event.repeated = repeated
            event.time = time
            time += 0.05
            return panel.handleKey?(event) == true
        }

        build()
        let scroll = buttons[0].enclosingScrollView!
        for _ in 0..<7 { key(124) }
        check(scroll.documentVisibleRect.minX > 0 && highlighted == 6, "Arrows scrolled to Cockpit Tools")
        let hover = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
        buttons[5].mouseEntered(with: hover)
        check(highlighted == 6 && buttons[6].keyboardSelection && panel.firstResponder === buttons[6],
              "A stationary pointer over a newly scrolled button cannot erase the keyboard target")
        key(36)
        check(opened == ["test.6"], "Return must open Cockpit Tools, never the first icon")
        buttons.last!.mouseEntered(with: hover)
        key(49, flags: .option)
        check(revealed == ["test.6"], "Options hover cannot redirect a reveal")
        // Full Keyboard Access can change the first responder independently
        // of the arrow-key selection. Both actions must follow actual focus.
        check(panel.makeFirstResponder(buttons[5]), "Move native keyboard focus")
        key(36)
        key(49, flags: .option)
        check(opened.last == BadgeState.weChat && revealed.last == BadgeState.weChat,
              "An old highlight cannot redirect activation or reveal from the focused button")
        check(panel.makeFirstResponder(buttons.last!), "Focus the options button")
        key(49, flags: .option)
        key(36)
        check(settings == 1 && opened.count == 2 && revealed.count == 2,
              "Focused options only opens settings on an ordinary activation")
        settings = 0
        highlight(6)
        opened.removeAll()
        revealed.removeAll()
        check(!key(36, elsewhere: true) && !key(53, elsewhere: true), "No handling keys outside the row")
        let detached = DrawerKey()
        detached.code = 36
        check(!handleKey(detached) && !key(13, "w", elsewhere: true), "Reject detached and foreign events")
        check(highlighted == 6 && opened.isEmpty, "Foreign keys cannot affect the drawer")

        check(key(115) && highlighted == 0 && scroll.documentVisibleRect.minX == 0, "Home shows the first item")
        check(key(119) && highlighted == 11 && scroll.documentVisibleRect.contains(buttons[11].frame),
              "End shows the last icon")
        check(key(48) && highlighted == 12, "Tab reaches options")
        check(key(48, flags: .shift) && highlighted == 11, "Shift-Tab returns to the final icon")
        check(key(124) && key(124) && highlighted == 0, "Arrow wraparound through settings")
        check(key(123) && highlighted == 12, "Reverse arrow reaches settings")

        check(key(13, "W", flags: .shift) && highlighted == 4, "Case-insensitive name lookup")
        check(key(13, "w") && highlighted == 5, "Repeat a letter to cycle matching names")
        check(key(13, "w") && highlighted == 4, "Repeated-letter lookup wraps")
        check(key(14, "e") && highlighted == 5, "Additional letters refine the prefix")
        updateBadges([BadgeState.weChat: "8"])
        check(buttons[5].searchName == "wechat" && buttons[10].searchName == "delta",
              "Search excludes the live count, numbered suffix and status detail")
        time += 1
        check(key(8, "c") && highlighted == 6, "A pause starts a new prefix")
        check(key(31, "o") && key(3, "f") && highlighted == 7, "A longer prefix moves to Coffee")
        time += 1
        check(key(8, "ＣＡＦＥ") && highlighted == 8, "Width and accents do not block name lookup")
        time += 1
        check(key(49, "微信") && highlighted == 9, "Committed CJK text takes precedence over the physical key")
        check(key(49, "微信。") && key(36, "Cockpit Tools") && key(76, "A+B") &&
              opened.isEmpty && revealed.isEmpty && settings == 0,
              "Committing text with punctuation or spaces cannot open the previously selected app")
        check(key(49, "微信", flags: .option) && key(36, "A+B", flags: .option) &&
              opened.isEmpty && revealed.isEmpty,
              "Committing text with Option cannot reveal the previous icon")
        check(key(49, " ") && key(36, "\r") && key(76, "\u{3}") && key(49, "\u{A0}", flags: .option) &&
              opened == Array(repeating: "test.9", count: 3) && revealed == ["test.9"],
              "Space, Return, keypad Enter and Option-Space still act on the selection")
        opened.removeAll()
        revealed.removeAll()
        time += 1
        key(0, "SecretDetail")
        key(0, "8")
        key(0, "System")
        key(0, "Tuckbar")
        check(highlighted == 9, "No search matches on details, badges, system labels or options")
        for flags: NSEvent.ModifierFlags in [.command, .option, .control, [.command, .shift]] {
            key(13, "w", flags: flags)
        }
        key(13, "w", repeated: true)
        key(36, flags: .shift)
        key(49, flags: [.shift, .option])
        key(36, repeated: true)
        key(49, flags: .option, repeated: true)
        check(highlighted == 9 && opened.isEmpty && revealed.isEmpty && settings == 0,
              "Typing, modifiers and repeats never activate anything")
        key(36, flags: .option)
        check(revealed == ["test.9"], "Explicit Option+Return reveals the selected app")
        key(36)
        check(opened == ["test.9"], "Explicit Return opens the selected app")
        key(115)
        key(8, "c")
        let oldButton = buttons[2], oldOptions = buttons.last!
        let oldPrimary = oldButton.activate, oldSecondary = oldButton.context, oldReveal = oldButton.reveal
        let oldSettings = oldOptions.activate
        key(53)
        check(buttons.isEmpty && highlighted == nil && typeAhead == nil && !isVisible,
              "Escape closes the drawer and clears the selection")
        build()
        oldPrimary()
        oldSecondary?()
        oldReveal?()
        oldSettings()
        oldButton.activate()
        oldOptions.activate()
        check(opened == ["test.9"] && revealed == ["test.9"] && settings == 0,
              "Callbacks retained across close and reopen must be inert")
        key(31, "o")
        check(highlighted == nil, "Reopening does not inherit the previous prefix")
        check(globalMonitor == nil && localMonitor == nil && !isVisible, "The keyboard test stayed offscreen")
        close()
        print("Drawer keyboard passed \(checks) checks.")
    }

    func checkTemporaryReveal() {
        let ids = ["example.first", BadgeState.weChat, "com.apple.menuextra.clock", "example.first"]
        let entries = ids.enumerated().map { index, id in
            DrawerEntry(item: MenuItemRef(bundleID: id), icon: NSImage(size: NSSize(width: 18, height: 18)),
                        isApplicationIcon: false, title: "Item \(index)", ordinal: id == ids[0] ? (index == 0 ? 1 : 2) : nil)
        }
        // Dispatch only to this offscreen row. No event enters the application queue.
        @MainActor func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = .option) -> Bool {
            let event = DrawerKey()
            event.destination = panel
            event.code = code
            event.flags = flags
            return handleKey(event)
        }
        func mouse(_ flags: NSEvent.ModifierFlags, type: NSEvent.EventType = .leftMouseDown) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                               windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        var opened = [String](), secondary = [String](), revealed = [String]()
        var settings = 0, systemRequests = 0
        panel.contentView = makeContent(entries, widthLimit: 500, open: { item, context in
            if context { secondary.append(item.bundleID) } else { opened.append(item.bundleID) }
        }, options: { _ in settings += 1 }, reveal: { item in
            if item.isSystem { systemRequests += 1 } else { revealed.append(item.bundleID) }
        })
        let target = buttons[1]
        let help = target.accessibilityHelp() ?? ""
        precondition(help.contains("Option") && help.contains("Return") && help.contains("Space"))
        let hover = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
        target.mouseEntered(with: hover)
        updateBadges([ids[1]: "4"])
        let title = "Item 1 · 4 unread messages"
        precondition(target.toolTip == title + "\n" + help && target.accessibilityLabel() == title)
        target.mouseExited(with: hover)
        precondition(target.toolTip == title && target.accessibilityHelp() == help)
        target.mouseDown(with: mouse(.option))
        target.mouseDown(with: mouse([.control, .option]))
        target.rightMouseDown(with: mouse(.option, type: .rightMouseDown))
        precondition(revealed == [ids[1]] && opened.isEmpty && secondary == [ids[1], ids[1]])
        highlight(1)
        precondition(key(36) && key(49) && key(76))
        precondition(!key(36, [.command, .option]) && !key(49, [.control, .option]) && !key(124))
        precondition(highlighted == 1 && key(36, []) && opened == [ids[1]])
        highlight(2)
        let system = buttons[2]
        precondition(system.accessibilityHelp() != help && systemRequests == 0)
        precondition(key(36) && key(49) && key(76) && systemRequests == 3)
        precondition(!system.revealIfRequested(mouse([])) && !system.revealIfRequested(mouse([.shift, .option])))
        system.mouseDown(with: mouse(.option))
        precondition(systemRequests == 4 && opened == [ids[1]] && secondary == [ids[1], ids[1]])
        highlight(3)
        precondition(revealed == Array(repeating: ids[1], count: 4))
        precondition(key(49) && revealed.last == ids[3] && opened.count == 1)
        buttons[3].mouseEntered(with: hover)
        precondition(buttons[3].toolTip == "Item 3" && buttons[3].accessibilityHelp() != help)
        highlight(4)
        precondition(key(49) && buttons[4].reveal == nil && settings == 0 && key(36, []) && settings == 1)
        system.performClick(nil)
        system.mouseDown(with: mouse([.control, .option]))
        system.rightMouseDown(with: mouse(.option, type: .rightMouseDown))
        precondition(opened == [ids[1], ids[2]] && secondary == [ids[1], ids[1], ids[2], ids[2]])
        close()
        panel.contentView = makeContent(entries, widthLimit: 500, open: { item, _ in opened.append(item.bundleID) },
                                        options: { _ in preconditionFailure() })
        precondition(key(36) && opened == [ids[1], ids[2]] && !buttons[0].revealIfRequested(mouse(.option)))
        precondition(buttons[2].revealIfRequested(mouse(.option)) && systemRequests == 4)
        precondition(key(49, []) && opened == [ids[1], ids[2], ids[0]])
        precondition(!isVisible && globalMonitor == nil && localMonitor == nil)
        close()
        print("Drawer temporary reveal gestures passed.")
    }

    func checkIconGeometry() {
        func image(_ width: Int, _ height: Int, template: Bool = false) -> NSImage {
            let size = NSSize(width: width, height: height)
            let image = NSImage(size: size, flipped: false) { rect in
                NSColor.systemBlue.setFill()
                rect.fill()
                return true
            }
            image.isTemplate = template
            return image
        }
        let mask = image(18, 18, template: true), color = image(36, 36)
        let marks = [mask, color, image(44, 22), image(22, 44), image(256, 256)]
        let entries = marks.enumerated().map { i, mark in
            DrawerEntry(item: MenuItemRef(bundleID: i == 4 ? BadgeState.weChat : "example.\(i)"),
                        icon: mark, isApplicationIcon: i == 4, title: "Mark \(i)", ordinal: nil)
        }
        let content = makeContent(entries, widthLimit: 500, open: { _, _ in preconditionFailure() },
                                  options: { _ in preconditionFailure() })
        let fullWidth = content.frame.width
        panel.contentView = content
        let views = buttons.map { $0.subviews.compactMap { $0 as? NSImageView }.first! }
        let symbol = CGRect(x: 7, y: 8, width: 22, height: 20)
        let tile = CGRect(x: 5, y: 5, width: 26, height: 26)
        precondition(views.prefix(4).allSatisfy { $0.frame == symbol })
        precondition(views[4].frame == tile && views[5].frame == CGRect(x: 10, y: 10, width: 16, height: 16))
        precondition(buttons.allSatisfy { $0.bounds.size == NSSize(width: 36, height: 36) })
        precondition(views.allSatisfy { $0.imageScaling == .scaleProportionallyUpOrDown })

        // Draw the actual image cells into memory. Full-bleed test targets
        // reveal clipping, stretching, or enlargement at either backing scale.
        @MainActor func verifyInk(_ index: Int, width: Int, height: Int) {
            let view = views[index]
            for scale in 1...2 {
                let side = 36 * scale
                let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                bitmap.size = buttons[index].bounds.size
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
                NSGraphicsContext.current?.cgContext.clear(buttons[index].bounds)
                view.cell?.draw(withFrame: view.frame, in: buttons[index])
                NSGraphicsContext.restoreGraphicsState()
                var ink = CGRect.null
                for y in 0..<side {
                    for x in 0..<side where bitmap.colorAt(x: x, y: y)!.alphaComponent > 0.5 {
                        ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
                precondition(abs(ink.width - CGFloat(width * scale)) <= 1 &&
                             abs(ink.height - CGFloat(height * scale)) <= 1, "Unexpected mark \(index) at \(scale)×: \(ink)")
                precondition(ink.minX > 0 && ink.minY > 0 && ink.maxX < CGFloat(side) && ink.maxY < CGFloat(side))
            }
        }
        verifyInk(0, width: 20, height: 20)
        verifyInk(1, width: 20, height: 20)
        verifyInk(2, width: 22, height: 11)
        verifyInk(3, width: 10, height: 20)
        verifyInk(4, width: 26, height: 26)
        updateArtwork(.init(image: color, mark: .blueDot), at: 0)
        precondition(views[0].frame == symbol && views[0].contentTintColor == nil)
        updateArtwork(nil, at: 0)
        precondition(views[0].frame == symbol && views[0].contentTintColor == .labelColor)
        updateArtwork(.init(image: color, mark: nil), at: 4)
        precondition(views[4].frame == symbol)
        updateBadges([BadgeState.weChat: "99+"])
        precondition(views[4].frame == tile.offsetBy(dx: -2, dy: 3))
        verifyInk(4, width: 26, height: 26)
        updateBadges([:])
        precondition(views[4].frame == tile && !isVisible && globalMonitor == nil && localMonitor == nil)
        close()
        for limit in [fullWidth, fullWidth - 1] {
            let row = makeContent(entries, widthLimit: limit, open: { _, _ in preconditionFailure() },
                                  options: { _ in preconditionFailure() })
            precondition(row.frame.width <= limit)
            panel.contentView = row
            panel.contentView?.layoutSubtreeIfNeeded()
            let last = buttons[entries.count - 1]
            let scroll = last.enclosingScrollView as! IconScrollView
            precondition(scroll.documentVisibleRect.contains(last.frame) == (limit == fullWidth),
                         "An exact fit must not push the last icon into overflow")
            precondition((scroll.indicator == nil) == (limit == fullWidth))
            highlight(entries.count - 1)
            precondition(scroll.documentVisibleRect.contains(last.frame), "End still reaches the final icon")
            close()
        }
        print("Drawer icon geometry passed at 1× and 2×.")
    }

    func checkStatusSequence() {
        let chat = "com.openai.codex", weChat = BadgeState.weChat
        let entries = [chat, chat, weChat, weChat].enumerated().map { index, id in
            DrawerEntry(item: MenuItemRef(bundleID: id), icon: NSImage(size: NSSize(width: 18, height: 18)),
                        isApplicationIcon: false, title: "Button \(index)", ordinal: index % 2 + 1)
        }
        var state = LaunchBadgeState<Int>()
        var delivered = [Int: NSImage]()
        var history = [Int: EmbeddedBadgeHistory]()
        var steps = 0

        func glyph(_ color: CGColor? = nil, digit: Int? = nil) -> Data {
            let context = CGContext(data: nil, width: 36, height: 36, bitsPerComponent: 8, bytesPerRow: 144,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setShouldAntialias(false)
            context.setFillColor(gray: 0.5, alpha: 1)
            context.fill(CGRect(x: 8, y: 8, width: 14, height: 20))
            if let color {
                context.setFillColor(color)
                // Fixed scanlines avoid platform-dependent ellipse rounding at 8 px.
                for (row, width) in [4, 6, 8, 8, 8, 8, 6, 4].enumerated() {
                    context.fill(CGRect(x: 30 - width / 2, y: 24 + row, width: width, height: 1))
                }
            }
            if let digit {
                context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
                context.fill(CGRect(x: 22, y: 20, width: 10, height: 14))
                context.setFillColor(gray: 1, alpha: 1)
                let rows = digit == 2 ? [7, 1, 7, 4, 7] : [7, 1, 7, 1, 7]
                for (row, bits) in rows.enumerated() {
                    for x in 0..<3 where bits & (4 >> x) != 0 {
                        context.fill(CGRect(x: 24 + x * 2, y: 30 - row * 2, width: 2, height: 2))
                    }
                }
            }
            return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        }
        @MainActor func build(pinned: Bool = false) {
            close()
            delivered.removeAll()
            history.removeAll()
            state.watch(pinned ? [:] : [weChat: 17], weChatLaunch: pinned ? nil : 1)
            panel.contentView = makeContent(Array(entries.prefix(pinned ? 2 : 4)), widthLimit: 500,
                                            open: { _, _ in preconditionFailure() }, options: { _ in preconditionFailure() })
        }
        @MainActor func publish(_ data: Data?, at index: Int, labels: [String] = []) {
            let frame = ArtworkFrame(owner: entries[index].item.bundleID, data: data, imageLabels: labels)
            let picture = history[index, default: EmbeddedBadgeHistory()].verified(frame)?.presentation()
            delivered[index] = picture?.image
            updateArtwork(picture, at: index)
        }
        @MainActor func verify(_ step: String, live: Set<Int> = [], status: [Int: String] = [:],
                               count: String? = nil, embedded: Bool = false) {
            updateBadges(state.values)
            let badges = buttons.flatMap { $0.subviews.compactMap { $0 as? UnreadBadge } }
            precondition(!isVisible && globalMonitor == nil && localMonitor == nil, step)
            let expected = state.owners[weChat] == nil ? [chat, chat] : [chat, chat, weChat, weChat]
            precondition(owners == expected && buttons.count == expected.count + 1, step)
            precondition(BadgeTotal.display(state.values) == count && counts == state.values, step)
            precondition(badges.map(\.value) == (embedded ? [] : count.map { [$0] } ?? []), step)
            precondition(badges.isEmpty || badges[0].superview === buttons[2], step)
            precondition(buttons.allSatisfy { !$0.subviews.contains { $0 is StatusDot } }, step)
            for index in owners.indices {
                let button = buttons[index]
                let image = live.contains(index) ? delivered[index] : entries[index].icon
                let view = button.subviews.compactMap { $0 as? NSImageView }.first
                precondition(image != nil && button.image === image && view?.image === image, step)
                let label = entries[index].title + (status[index].map { " · " + $0 } ?? "")
                precondition(button.accessibilityLabel() == label && button.toolTip == label,
                             "\(step) expected the accessible label \(label)")
            }
            steps += 1
        }

        let clear = glyph(), blue = glyph(CGColor(red: 0, green: 0.4, blue: 1, alpha: 1))
        let red = glyph(CGColor(red: 1, green: 0.15, blue: 0.15, alpha: 1))
        build()
        publish(clear, at: 0)
        verify("ChatGPT clear", live: [0])
        publish(blue, at: 0)
        publish(blue, at: 1)
        verify("Duplicate blue frames", live: [0], status: [0: "Blue status dot"])
        publish(nil, at: 1)
        publish(clear, at: 0)
        verify("ChatGPT cleared", live: [0])
        publish(nil, at: 0)
        publish(clear, at: 2)
        verify("WeChat clear", live: [2])
        publish(red, at: 2, labels: ["badge 3"])
        publish(red, at: 3)
        verify("Disk contradicts count label", live: [2], status: [2: "Red status dot"])
        state.receiveDock([weChat: "3", chat: "8"], from: state.owners)
        verify("Disk cannot swallow the confirmed number", status: [2: "3 unread messages"], count: "3")
        state.receiveDock([:], from: state.owners)
        verify("No stale disk after Dock clear")
        publish(red, at: 3)
        verify("Fresh red frame on second button", live: [3], status: [3: "Red status dot"])
        let two = glyph(digit: 2), three = glyph(digit: 3)
        state.receiveDock([weChat: "2"], from: state.owners)
        publish(two, at: 2, labels: ["badge 2"])
        verify("One embedded number", live: [2], status: [2: "2 unread messages"], count: "2", embedded: true)
        state.receiveDock([weChat: "3"], from: state.owners)
        for _ in 0..<2 {
            publish(two, at: 2, labels: ["badge 3"])
            verify("Metadata changed before pixels", status: [2: "3 unread messages"], count: "3")
        }
        publish(three, at: 2, labels: ["badge 3"])
        verify("Pixels caught up", live: [2], status: [2: "3 unread messages"], count: "3", embedded: true)
        state.receiveDock([:], from: state.owners)
        verify("Dock cleared an embedded number")
        publish(nil, at: 2)
        publish(three, at: 2)
        verify("A stale unlabeled stamp stays hidden")
        publish(clear, at: 2)
        verify("A fresh unmarked glyph returns", live: [2])
        build(pinned: true)
        state.receiveMenu("3", from: 17)
        verify("Pin removes WeChat")
        build()
        state.receiveMenu("3", from: 17)
        verify("Unpin cannot revive the old menu count")
        publish(clear, at: 2)
        verify("Reopened with current frame", live: [2])
        publish(nil, at: 2)
        verify("Missing frame returns to static icon")
        close()
        print("Drawer status sequence passed \(steps) transitions.")
    }
}

private extension Drawer {
    func checkBadges() {
        let weChat = "com.tencent.xinWeChat", codex = "com.openai.codex", chat = "com.openai.chat"
        let entries = [codex, weChat, chat, weChat].enumerated().map { index, id in
            DrawerEntry(item: MenuItemRef(bundleID: id), icon: NSImage(size: NSSize(width: 18, height: 18)),
                        isApplicationIcon: false, title: "Item \(index)", ordinal: id == weChat ? (index == 1 ? 1 : 2) : nil)
        }
        panel.contentView = makeContent(entries, widthLimit: 500, open: { _, _ in preconditionFailure() },
                                        options: { _ in preconditionFailure() })
        precondition(!isVisible && globalMonitor == nil && localMonitor == nil)
        let original = buttons
        let titles = buttons.map { $0.toolTip }
        let frames = buttons.map(\.frame)
        var checks = 0

        @MainActor func update(_ value: String?, expecting expected: String? = nil) {
            var input = [codex: "12", chat: "99+"]
            input[weChat] = value
            updateBadges(input)
            let badges = buttons.flatMap { $0.subviews.compactMap { $0 as? UnreadBadge } }
            precondition(buttons.elementsEqual(original, by: { $0 === $1 }) && buttons.map(\.frame) == frames)
            if let expected {
                precondition(badges.count == 1 && badges[0].superview === original[1] && badges[0].value == expected,
                             "Only the first WeChat button should show \(expected)")
            } else {
                precondition(badges.isEmpty, "Unexpected badge for \(String(describing: value))")
                precondition(buttons.map { $0.toolTip } == titles && buttons.map { $0.accessibilityLabel() } == titles)
            }
            checks += 1
        }

        for count in ["1", "4+", "27", "27", "99+"] { update(count, expecting: count) }
        update("100", expecting: "99+")
        for invalid in ["•", "●", "", "0", "0+", "-1", "1.5", "new", "4++", nil] {
            update("6", expecting: "6")
            update(invalid)
        }
        // An embedded frame suppresses a duplicate badge. A standalone dot
        // has an accessible color description and contributes no unread count.
        var liveChecks = 0
        @MainActor func check(_ condition: Bool, _ reason: String) {
            precondition(condition, reason)
            liveChecks += 1
        }
        @MainActor func dots() -> [StatusDot] {
            buttons.flatMap { $0.subviews.compactMap { $0 as? StatusDot } }
        }
        @MainActor func badges() -> [UnreadBadge] {
            buttons.flatMap { $0.subviews.compactMap { $0 as? UnreadBadge } }
        }
        let picture = NSImage(size: NSSize(width: 24, height: 24))
        let template = NSImage(size: NSSize(width: 18, height: 18))
        template.isTemplate = true
        let marked = StatusArtwork(image: picture, mark: .redDot)
        let separate = StatusArtwork(image: nil, mark: .redDot)
        updateArtwork(.init(image: nil, mark: .blueDot), at: 0)
        check(dots().count == 1 && dots()[0].color == .systemBlue, "Draw only a blue dot for ChatGPT")
        check(buttons[0].accessibilityLabel() == "Item 0 · Blue status dot", "Announce color without a count")
        updateBadges([codex: "9", chat: "54"])
        check(dots().count == 1 && badges().isEmpty && counts.isEmpty, "Ignore ChatGPT numbers")
        updateArtwork(.init(image: picture, mark: .blueDot), at: 0)
        check(dots().isEmpty && buttons[0].image === picture, "Preserve blue pixels once")
        updateArtwork(.init(image: template, mark: .blueDot), at: 0)
        check(dots().count == 1 && buttons[0].image === template, "Keep an explicitly marked live template")
        updateArtwork(nil, at: 0)
        check(dots().isEmpty && buttons[0].image === entries[0].icon &&
              buttons[0].accessibilityLabel() == titles[0], "Loss of source clears mark and returns the static glyph")
        updateArtwork(separate, at: 3)
        check(dots().count == 1 && dots()[0].superview === buttons[3], "Use the exact button reporting red")
        updateArtwork(separate, at: 1)
        check(dots().count == 1 && dots()[0].superview === buttons[1], "Only one dot per app")
        check(buttons[1].accessibilityLabel() == "Item 1 · Red status dot" &&
              buttons[3].accessibilityLabel() == titles[3], "Only one accessible red status")
        updateArtwork(marked, at: 1)
        check(dots().isEmpty && buttons[1].image === picture && counts.isEmpty, "Keep the actual red pixels")
        var cleared: [String] = []
        didClearCount = { cleared.append($0) }
        updateBadges([weChat: "3"])
        check(dots().isEmpty && badges().count == 1 && badges()[0].value == "3", "Count supersedes active dot")
        check(buttons[1].image === entries[1].icon && buttons[3].image === entries[3].icon,
              "Hide old drawing while showing one exact count")
        updateArtwork(.init(image: picture, mark: .embeddedCount("2")), at: 1)
        check(badges().count == 1 && badges()[0].value == "3" && buttons[1].image === entries[1].icon,
              "Known stale embedded count cannot override current count")
        updateArtwork(.init(image: nil, mark: .embeddedCount("3")), at: 1)
        check(badges().count == 1 && badges()[0].value == "3" && buttons[1].image === entries[1].icon,
              "A count label with no image cannot hide a confirmed number")
        updateArtwork(.init(image: picture, mark: .embeddedCount("3")), at: 1)
        check(badges().isEmpty && buttons[1].image === picture && buttons[1].toolTip == "Item 1 · 3 unread messages",
              "No duplicate overlay when app drawing already carries the right count")
        check(counts[weChat] == "3" && BadgeTotal.display(counts) == "3", "Embedded count does not change totals")
        updateBadges([weChat: "123"])
        check(badges().count == 1 && badges()[0].value == "99+", "Preserve the numeric cap")
        updateArtwork(.init(image: picture, mark: .embeddedCount("99+")), at: 1)
        check(badges().isEmpty && buttons[1].image === picture, "Accept matching app-drawn cap")
        updateBadges([:])
        check(cleared == [weChat] && buttons[1].image === entries[1].icon && dots().isEmpty && badges().isEmpty,
              "Discard cached pictures when numbers clear, request a new frame")
        updateArtwork(.init(image: picture, mark: .embeddedCount("99+")), at: 1)
        check(buttons[1].image === entries[1].icon, "An old embedded positive cannot revive a cleared count")
        updateArtwork(marked, at: 1)
        check(buttons[1].image === picture && buttons[1].accessibilityLabel() == "Item 1 · Red status dot",
              "A fresh red-only reading works after a clear")
        updateBadges([weChat: "3"])
        updateBadges([:])
        updateArtwork(marked, at: 1)
        check(cleared == [weChat, weChat] && buttons[1].image === picture, "Refresh an identical frame after clearing")
        updateArtwork(nil, at: 1)
        updateArtwork(marked, at: buttons.count - 1)
        updateArtwork(marked, at: -1)
        check(buttons.map { $0.toolTip } == titles && artwork.isEmpty, "Ignore unknown slots and options")
        check(buttons.elementsEqual(original, by: { $0 === $1 }) && buttons.map(\.frame) == frames,
              "The row stays in place across all artwork and numeric updates")
        close()
        didClearCount = nil
        let tall = entries + (0..<14).map {
            DrawerEntry(item: MenuItemRef(bundleID: "example.\($0)"), icon: picture,
                        isApplicationIcon: false, title: "Test \($0)", ordinal: nil)
        }
        var opened: [(String, Bool)] = []
        panel.contentView = makeContent(tall, widthLimit: 220, open: { opened.append(($0.bundleID, $1)) },
                                        options: { _ in preconditionFailure() })
        panel.contentView?.layoutSubtreeIfNeeded()
        updateBadges(["example.8": "9"])
        check(badges().isEmpty && counts.isEmpty, "An unrelated app can never gain a synthetic number")
        highlight(12)
        let focusButton = buttons[12]
        let scroll = focusButton.enclosingScrollView!
        let before = scroll.documentVisibleRect
        check(before.minX > 0 && highlighted == 12 && focusButton.keyboardSelection, "Focused button scrolled into view")
        let receiver = panel.firstResponder
        let originalTarget = focusButton.target
        let action = focusButton.action
        for _ in 0..<16 {
            updateArtwork(marked, at: 1)
            updateArtwork(.init(image: template, mark: nil), at: 12)
            updateBadges([weChat: "3"])
            updateBadges([:])
            updateArtwork(nil, at: 12)
        }
        check(scroll.documentVisibleRect == before && buttons[12] === focusButton &&
              highlighted == 12 && focusButton.keyboardSelection && panel.firstResponder === receiver,
              "Status redraws retain scroll offset and keyboard focus")
        check(focusButton.target === originalTarget && focusButton.action == action, "Retain original target")
        focusButton.performClick(nil)
        check(opened.count == 1 && opened[0].0 == "example.8" && !opened[0].1, "Dispatch only the original action")
        do {
            // The exclusion logic only carries the screen reference. No
            // desktop or attached display is needed to exercise these clicks.
            let screen = NSScreen()
            let frame = NSRect(x: 100, y: 100, width: 25, height: 26)
            anchor = BarAnchor(frame: frame, screen: screen)
            let dismiss = outsideClickHandler()
            dismiss(NSPoint(x: 103, y: 103))
            check(anchor != nil, "The tray's own click is handled by its action")
            statusImageWidthChanged(by: 15)
            dismiss(NSPoint(x: 90, y: 103))
            check(anchor != nil, "Resizing the tray exclusion area preserves the open drawer")
            dismiss(NSPoint(x: 50, y: 103))
            check(anchor == nil && buttons.isEmpty, "Outside click dismisses the normal row")
            panel.contentView = makeContent(entries, widthLimit: 220, open: { _, _ in preconditionFailure() },
                                            options: { _ in preconditionFailure() })
            anchor = BarAnchor(frame: frame, screen: screen)
            dismiss(NSPoint(x: 50, y: 103))
            check(anchor != nil && !buttons.isEmpty, "A delayed monitor callback cannot close a newer row")
            outsideClickHandler()(NSPoint(x: 50, y: 103))
            check(anchor == nil && buttons.isEmpty, "The new row still responds to its own outside click")
        }
        print("Drawer artwork passed \(liveChecks) checks.")
        close()
        updateBadges([weChat: "5"])
        precondition(buttons.isEmpty && badgeTargets.isEmpty && !isVisible)
        print("Drawer badges passed \(checks) updates.")
    }
}
