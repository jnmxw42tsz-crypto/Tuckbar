import AppKit

@MainActor
private final class MenuRowPanel: NSPanel {
    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }
    var handleKey: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if isKeyWindow, event.type == .keyDown, handleKey?(event) == true { return }
        super.sendEvent(event)
    }
}

/// A narrow position indicator in the margin below the buttons.
private final class RowScrollIndicator: NSView {
    weak var scrollView: NSScrollView?

    override func draw(_ dirtyRect: NSRect) {
        guard let scrollView, let document = scrollView.documentView else { return }
        let visible = scrollView.documentVisibleRect
        let travel = document.bounds.width - visible.width
        guard travel > 0 else { return }
        let fraction = min(1, max(0, visible.minX / travel))
        let width = max(12, bounds.width * min(0.9, visible.width / document.bounds.width))
        let thumb = NSRect(x: (bounds.width - width) * fraction, y: 0, width: width, height: bounds.height)
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 1, yRadius: 1).fill()
        NSColor.labelColor.withAlphaComponent(0.32).setFill()
        NSBezierPath(roundedRect: thumb, xRadius: 1, yRadius: 1).fill()
    }
}

/// Accepts horizontal gestures and vertical mouse wheels on the same row.
private final class IconScrollView: NSScrollView {
    weak var indicator: RowScrollIndicator?

    override func reflectScrolledClipView(_ cView: NSClipView) {
        super.reflectScrolledClipView(cView)
        indicator?.needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        guard let documentView, documentView.frame.width > contentSize.width else { return }
        let x = event.scrollingDeltaX, y = event.scrollingDeltaY
        let delta = abs(x) >= abs(y) ? x : y
        guard delta != 0 else { return }
        let step = event.hasPreciseScrollingDeltas ? delta : delta * 24
        let destination = min(documentView.frame.width - contentSize.width,
                              max(0, contentView.bounds.minX - step))
        contentView.scroll(to: NSPoint(x: destination, y: 0))
        reflectScrolledClipView(contentView)
    }
}

/// The top corner stays separate from the ordinal on duplicate menu items.
private final class UnreadBadge: NSView {
    private(set) var value = ""

    static func count(_ value: String?, for owner: String) -> String? {
        guard let value, BadgeTotal.eligible(owner) else { return nil }
        let digits = value.hasSuffix("+") ? value.dropLast() : value[...]
        guard let count = Int(digits), count > 0, String(count) == digits else { return nil }
        return count > 99 ? "99+" : value
    }

    func show(_ value: String) {
        self.value = value
        let width: CGFloat = max(12, 4 + CGFloat(value.count) * 6)
        frame = CGRect(x: 33 - width, y: 3, width: width, height: 12)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        (NSColor.systemRed.blended(withFraction: 0.12, of: .black) ?? .systemRed).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        let text = NSAttributedString(string: value, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .bold),
            .foregroundColor: NSColor.white
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

private final class StatusDot: NSView {
    var color: NSColor = .systemRed { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}

@MainActor
private final class RowButton: NSButton {
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { acceptsFirstResponder && !isHiddenOrHasHiddenAncestor }
    var activate: () -> Void = {}
    var context: (() -> Void)?
    var isSystemItem = false
    private(set) var reveal: (() -> Void)?
    private var revealHelp: String?
    let searchName: String
    var keyboardSelection = false { didSet { needsDisplay = true } }
    private var hovering = false {
        didSet {
            needsDisplay = true
            if revealHelp != nil, let title = accessibilityLabel() { updateToolTip(title) }
        }
    }
    private var tracking: NSTrackingArea?
    private let originalTitle: String
    private let icon = NSImageView(frame: .zero)
    private var unread: UnreadBadge?
    private var statusDot: StatusDot?
    private let originalImage: NSImage
    private let originalSize: NSSize
    // A colored frame and the corresponding template share the same fit.
    // Wide marks get a little more room without enlarging square symbols.
    private static let statusSize = NSSize(width: 22, height: 20)

    init(image: NSImage, title: String, ordinal: Int? = nil, isApplicationIcon: Bool = false, options: Bool = false) {
        originalTitle = title
        originalImage = image
        if options {
            searchName = ""
        } else {
            // ItemPresentation appends the ordinal and any status detail.
            // Never search live accessibility labels, tooltips or counts.
            var name = title.components(separatedBy: " · ").first ?? title
            if let ordinal, name.hasSuffix(" \(ordinal)") { name.removeLast(" \(ordinal)".count) }
            searchName = Self.fold(name)
        }
        if options {
            originalSize = NSSize(width: 16, height: 16)
        } else if isApplicationIcon {
            originalSize = NSSize(width: 26, height: 26)
        } else {
            originalSize = Self.statusSize
        }
        super.init(frame: CGRect(x: 0, y: 0, width: 36, height: 36))
        isBordered = false
        focusRingType = .none
        setButtonType(.momentaryChange)
        bezelStyle = .regularSquare
        self.image = image
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        toolTip = title
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        target = self
        action = #selector(trigger)
        placeIcon(originalSize)
        icon.image = image
        icon.contentTintColor = image.isTemplate ? .labelColor : nil
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        addSubview(icon)
        if let ordinal {
            let label = NSTextField(labelWithString: "\(ordinal)")
            label.font = .monospacedDigitSystemFont(ofSize: 9, weight: .bold)
            label.alignment = .center
            label.textColor = .white
            label.wantsLayer = true
            label.layer?.cornerRadius = 6.5
            label.layer?.backgroundColor = NSColor(calibratedRed: 0.02, green: 0.38, blue: 0.42, alpha: 1).cgColor
            label.frame = CGRect(x: ordinal >= 10 ? 17 : 21, y: 20, width: ordinal >= 10 ? 18 : 14, height: 13)
            label.setAccessibilityElement(false)
            addSubview(label)
        }
    }

    required init?(coder: NSCoder) { nil }

    static func fold(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    private func placeIcon(_ size: NSSize) {
        let x = bounds.midX - size.width / 2 + (unread == nil ? 0 : -2)
        let y = bounds.midY - size.height / 2 + (unread == nil ? 0 : 3)
        icon.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    func update(_ artwork: StatusArtwork?, count: String?) {
        let embedded = count != nil && artwork?.image != nil && artwork?.mark == count.map(ArtworkMark.embeddedCount)
        let visible = count == nil || embedded ? artwork : nil
        let picture = visible?.image ?? originalImage
        let mark = visible?.mark
        if picture !== icon.image {
            image = picture
            icon.image = picture
            icon.contentTintColor = picture.isTemplate ? .labelColor : nil
        }
        var title = originalTitle
        if let count {
            if !embedded {
                let badge = unread ?? UnreadBadge(frame: .zero)
                if unread == nil {
                    badge.setAccessibilityElement(false)
                    addSubview(badge)
                    unread = badge
                }
                badge.show(count)
            }
            if count.hasSuffix("+") {
                let number = count.dropLast()
                title += " · " + L("More than \(number) unread messages", "超过 \(number) 条未读消息")
            } else {
                title += " · " + L(count == "1" ? "1 unread message" : "\(count) unread messages", "\(count) 条未读消息")
            }
        } else if mark == .blueDot {
            title += " · " + L("Blue status dot", "蓝色状态点")
        } else if mark == .redDot {
            title += " · " + L("Red status dot", "红色状态点")
        }
        if count == nil || embedded {
            unread?.removeFromSuperview()
            unread = nil
        }
        if visible?.needsDot == true {
            let dot = statusDot ?? StatusDot(frame: CGRect(x: 26, y: 3, width: 7, height: 7))
            if statusDot == nil {
                dot.setAccessibilityElement(false)
                addSubview(dot)
                statusDot = dot
            }
            dot.color = mark == .blueDot ? .systemBlue : .systemRed
        } else {
            statusDot?.removeFromSuperview()
            statusDot = nil
        }
        placeIcon(visible?.image == nil ? originalSize : Self.statusSize)
        if accessibilityLabel() != title { setAccessibilityLabel(title) }
        updateToolTip(title)
    }

    private func updateToolTip(_ title: String) {
        var text = title
        if hovering, let revealHelp { text += "\n" + revealHelp }
        if toolTip != text { toolTip = text }
    }

    override func isAccessibilityFocused() -> Bool {
        // The nonactivating panel can own keyboard focus while another app is active.
        if keyboardSelection, let window, window.isKeyWindow, window.firstResponder === self { return true }
        return super.isAccessibilityFocused()
    }

    @objc private func trigger() { activate() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let region = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                    owner: self)
        addTrackingArea(region)
        tracking = region
    }

    // Scrolling the selection into view can move another button under a
    // stationary pointer. Hover affects only drawing and tooltip text.
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func rightMouseDown(with event: NSEvent) { (context ?? activate)() }

    func enableReveal(showHelp: Bool, action: @escaping () -> Void) {
        reveal = action
        // A numbered button still routes Option-click to the controller's
        // ambiguity check, without advertising a single-button shortcut.
        guard showHelp else { return }
        revealHelp = L("Option-click or press Option+Return or Option+Space to show this app briefly in the menu bar.",
                       "按住 Option 键，再点按图标、按回车键或空格键，可在顶栏临时显示此应用的原图标。")
        setAccessibilityHelp(revealHelp)
    }

    func revealIfRequested(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]) == .option else { return false }
        // Do not let a gesture intended to reveal a system icon toggle a setting.
        guard let reveal else { return isSystemItem }
        reveal()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            (context ?? activate)()
        } else if !revealIfRequested(event) {
            super.mouseDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // Images and number badges are separate views so their sizes do not
        // change when an app supplies a larger icon or a longer status title.
        guard keyboardSelection || hovering || isHighlighted else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 11, yRadius: 11)
        NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.22 : 0.11).setFill()
        path.fill()
        if keyboardSelection {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            path.lineWidth = 2
            path.stroke()
        }
    }
}

@MainActor
final class Drawer {
    private let panel = MenuRowPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
    private var buttons: [RowButton] = []
    private var rowVersion = 0
    private var badgeTargets: [String: RowButton] = [:]
    private var owners: [String] = []
    private var groupIndices: [String: [Int]] = [:]
    private var artwork: [Int: StatusArtwork] = [:]
    private var counts: [String: String] = [:]
    private var highlighted: Int?
    // Reconstruct the prefix from the selected app. Never store typed text.
    private var typeAhead: (length: Int, time: TimeInterval)?
    private var monitorsOutsideClicks = true
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private(set) var anchor: BarAnchor?
    var didClose: (() -> Void)?
    var didClearCount: ((String) -> Void)?
    var isVisible: Bool { panel.isVisible }
    var usesInteractiveEvents: Bool { monitorsOutsideClicks }

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.animationBehavior = .none
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.setAccessibilityLabel(L("Tuckbar menu bar", "Tuckbar 菜单栏"))
        panel.identifier = NSUserInterfaceItemIdentifier("TuckbarDrawer")
        panel.title = "Tuckbar"
        panel.handleKey = { [weak self] event in self?.handleKey(event) == true }
    }

    func show(_ entries: [DrawerEntry], below anchor: BarAnchor,
              open: @escaping (MenuItemRef, Bool) -> Void,
              options: @escaping (NSButton) -> Void,
              reveal: ((MenuItemRef) -> Void)? = nil) {
        close()
        self.anchor = anchor
        let content = makeContent(entries, widthLimit: anchor.screen.frame.width - 16,
                                  open: open, options: options, reveal: reveal)
        let rect = BarLayout.frame(for: content.frame.size, below: anchor.frame, on: anchor.screen.frame)
        panel.setFrame(rect, display: false)
        panel.contentView = content
        panel.invalidateShadow()
        if panel.canBecomeKey {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
        if monitorsOutsideClicks { installMonitors() }
    }

    func updateBadges(_ badges: [String: String]) {
        for owner in badgeTargets.keys {
            let count = UnreadBadge.count(badges[owner], for: owner)
            guard counts[owner] != count else { continue }
            if count == nil {
                // A fresh frame, never one cached under an old count, must
                // establish the next colored status.
                for index in groupIndices[owner] ?? [] { artwork[index] = nil }
            }
            counts[owner] = count
            render(owner)
            if count == nil { didClearCount?(owner) }
        }
    }

    func updateArtwork(_ value: StatusArtwork?, at index: Int) {
        guard owners.indices.contains(index) else { return }
        artwork[index] = value
        render(owners[index])
    }

    private func render(_ owner: String) {
        let count = counts[owner]
        var showedDot = false
        for index in groupIndices[owner] ?? [] {
            let button = buttons[index]
            let first = button === badgeTargets[owner]
            var frame = artwork[index]
            if let count {
                // Prefer exactly one legible number. Secondary buttons must
                // not reintroduce a dot or an independent embedded count.
                if !first || frame?.mark != .embeddedCount(count) { frame = nil }
            } else if case .embeddedCount = frame?.mark {
                frame = nil
            } else if frame?.mark == .blueDot || frame?.mark == .redDot {
                if showedDot { frame = nil }
                showedDot = true
            }
            button.update(frame, count: first ? count : nil)
        }
    }

    func statusImageWidthChanged(by delta: CGFloat) {
        guard let anchor, delta.isFinite, delta != 0 else { return }
        let width = anchor.frame.width + delta
        guard width.isFinite, width > 0 else { return }
        // Only adjust the area excluded from outside clicks. Keep the open row still.
        var frame = anchor.frame
        frame.origin.x = frame.maxX - width
        frame.size.width = width
        self.anchor?.frame = frame
    }

    func close() {
        // Every installed row has at least the options button. The panel
        // itself can have a default content view even before the first show.
        guard !buttons.isEmpty else { return }
        rowVersion &+= 1
        if let monitor = globalMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localMonitor { NSEvent.removeMonitor(monitor) }
        globalMonitor = nil
        localMonitor = nil
        panel.orderOut(nil)
        panel.contentView = nil
        buttons.removeAll()
        badgeTargets.removeAll()
        owners.removeAll()
        groupIndices.removeAll()
        artwork.removeAll()
        counts.removeAll()
        highlighted = nil
        typeAhead = nil
        anchor = nil
        didClose?()
    }

    private func makeContent(_ entries: [DrawerEntry], widthLimit: CGFloat,
                             open: @escaping (MenuItemRef, Bool) -> Void,
                             options: @escaping (NSButton) -> Void,
                             reveal: ((MenuItemRef) -> Void)? = nil) -> NSView {
        // AppKit can retain a button and its actions after the drawer closes.
        let isCurrent = { [weak self, rowVersion] in self?.rowVersion == rowVersion }
        let gap: CGFloat = 2
        let pitch: CGFloat = 38
        let itemWidth = pitch * CGFloat(entries.count) - gap
        let height: CGFloat = 46
        // The last visible icon has no trailing gap. Use the same insets
        // for capacity and panel sizing so an exact fit doesn't scroll.
        let fixedWidth: CGFloat = 7 + 49
        let maxVisible = max(1, Int((widthLimit - fixedWidth + gap) / pitch))
        let scrollable = entries.count > maxVisible
        let clipWidth = scrollable ? CGFloat(maxVisible) * pitch - gap : max(0, itemWidth)
        let size = CGSize(width: fixedWidth + clipWidth, height: height)
        let canvas = NSView(frame: NSRect(origin: .zero, size: size))
        let scroll = IconScrollView(frame: CGRect(x: 7, y: 5, width: clipWidth, height: 36))
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.horizontalScrollElasticity = .none
        let icons = NSView(frame: CGRect(x: 0, y: 0, width: max(0, itemWidth), height: 36))
        // Different app bundles can share a display name and even the same
        // icon. Give those controls distinct tooltips and accessible names.
        var titles = entries.map { entry in
            let value = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? entry.item.bundleID : value
        }
        let optionsTitle = L("Tuckbar options", "Tuckbar 选项")
        var counts = Dictionary(titles.map { (RowButton.fold($0), 1) }, uniquingKeysWith: +)
        counts[RowButton.fold(optionsTitle), default: 0] += 1
        // Shorter titles go first so expanded labels are also reserved.
        for index in titles.indices.sorted(by: { titles[$0].utf8.count < titles[$1].utf8.count }) {
            if counts[RowButton.fold(titles[index])] != 1 {
                titles[index] += " · " + entries[index].item.bundleID
                counts[RowButton.fold(titles[index]), default: 0] += 1
            }
        }
        for (index, entry) in entries.enumerated() {
            let button = RowButton(image: entry.icon, title: titles[index], ordinal: entry.ordinal,
                                   isApplicationIcon: entry.isApplicationIcon)
            owners.append(entry.item.bundleID)
            groupIndices[entry.item.bundleID, default: []].append(index)
            if badgeTargets[entry.item.bundleID] == nil { badgeTargets[entry.item.bundleID] = button }
            button.setFrameOrigin(NSPoint(x: CGFloat(index) * pitch, y: 0))
            button.activate = { if isCurrent() { open(entry.item, false) } }
            button.context = { if isCurrent() { open(entry.item, true) } }
            button.isSystemItem = entry.item.isSystem
            if let reveal {
                // System items use the same gesture for an explanation only.
                button.enableReveal(showHelp: !button.isSystemItem && entry.ordinal == nil) {
                    if isCurrent() { reveal(entry.item) }
                }
            }
            icons.addSubview(button)
            buttons.append(button)
        }
        scroll.documentView = icons
        canvas.addSubview(scroll)
        if scrollable {
            let inset = min(14, clipWidth / 6)
            let indicator = RowScrollIndicator(frame: NSRect(x: 7 + inset, y: 2,
                                                              width: clipWidth - 2 * inset, height: 2))
            indicator.scrollView = scroll
            scroll.indicator = indicator
            canvas.addSubview(indicator)
        }

        let divider = NSBox(frame: NSRect(x: clipWidth + 12, y: 13, width: 1, height: 20))
        divider.boxType = .separator
        canvas.addSubview(divider)
        let settings = RowButton(image: NSImage(systemSymbolName: "slider.horizontal.3",
                                               accessibilityDescription: nil) ?? NSImage(),
                                 title: optionsTitle, options: true)
        settings.setFrameOrigin(NSPoint(x: size.width - 41, y: 5))
        settings.activate = { [weak settings] in
            if let settings, isCurrent() { options(settings) }
        }
        buttons.append(settings)
        canvas.addSubview(settings)
        #if canImport(AppKit, _version: 2685)
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: canvas.frame)
            glass.cornerRadius = height / 2
            glass.contentView = canvas
            return glass
        }
        #endif
        let effect = NSVisualEffectView(frame: canvas.frame)
        effect.material = .popover
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.layer?.cornerRadius = height / 2
        effect.layer?.masksToBounds = true
        effect.addSubview(canvas)
        return effect
    }

    private func highlight(_ index: Int) {
        typeAhead = nil
        if let previous = highlighted { buttons[previous].keyboardSelection = false }
        highlighted = index
        let button = buttons[index]
        button.keyboardSelection = true
        button.scrollToVisible(button.bounds)
        // Our custom arrow and Tab handling bypasses AppKit's key-view loop.
        if panel.firstResponder !== button, panel.makeFirstResponder(button),
           panel.firstResponder === button, panel.isKeyWindow {
            NSAccessibility.post(element: button, notification: .focusedUIElementChanged)
        }
    }

    private func selectByName(_ event: NSEvent) -> Bool {
        guard let text = event.characters, !text.isEmpty,
              text.allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }
        guard !event.isARepeat else { return true }
        let fragment = RowButton.fold(text)
        guard !fragment.isEmpty else { return false }
        var prefix = ""
        if let typeAhead, let highlighted, (0..<0.8).contains(event.timestamp - typeAhead.time) {
            prefix = String(buttons[highlighted].searchName.prefix(typeAhead.length))
        }
        // Repeat a single letter to cycle matches. More letters narrow the
        // existing selection first, then continue around the row.
        if prefix == fragment, fragment.count == 1 { prefix = "" }
        let query = prefix + fragment
        let start = highlighted.map { prefix.isEmpty ? $0 + 1 : $0 } ?? 0
        typeAhead = nil
        for offset in buttons.indices {
            let index = (start + offset) % buttons.count
            let button = buttons[index]
            guard !button.isSystemItem, button.searchName.hasPrefix(query) else { continue }
            highlight(index)
            typeAhead = (query.count, event.timestamp)
            break
        }
        return true
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.window === panel, !buttons.isEmpty else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers.isDisjoint(with: [.command, .control]) else { return false }
        // AppKit can move focus without our arrow or Tab handler. Honor
        // only a responder belonging to this row, never the hovered button.
        if let focused = panel.firstResponder as? RowButton,
           let index = buttons.firstIndex(where: { $0 === focused }), highlighted != index {
            highlight(index)
        }
        if !modifiers.contains(.option), selectByName(event) { return true }
        let activationKey = [36, 49, 76].contains(event.keyCode)
        if activationKey, let text = event.characters, !text.isEmpty {
            // Input methods can commit a phrase on Space or Return. Even
            // unsearchable text must not open or reveal the previous item.
            let gesture = event.keyCode == 49
                ? text == " " || text == "\u{A0}"  // Space or Option-Space
                : ["\r", "\n", "\u{3}"].contains(text)
            guard gesture else { return true }
        }
        if modifiers.contains(.option) {
            guard activationKey else { return false }
            // Consume an unavailable reveal too. Passing Option+Space on
            // to a focused NSButton could turn it into a normal click.
            if !event.isARepeat { _ = buttons[highlighted ?? 0].revealIfRequested(event) }
            return true
        }
        switch event.keyCode {
        case 53:
            close()
        case 115, 119:
            highlight(event.keyCode == 115 ? 0 : max(0, owners.count - 1))
        case 123, 124, 48:
            let reverse = event.keyCode == 123 || (event.keyCode == 48 && event.modifierFlags.contains(.shift))
            let count = buttons.count
            let initial = highlighted ?? (reverse ? 0 : -1)
            highlight((initial + (reverse ? -1 : 1) + count) % count)
        case 36, 49, 76:
            if modifiers.isEmpty && !event.isARepeat { buttons[highlighted ?? 0].activate() }
        default:
            return false
        }
        return true
    }

    private func outsideClick(at point: NSPoint) {
        // The status button's own action will toggle the row.
        guard let anchor, !anchor.clickFrame.insetBy(dx: -2, dy: -2).contains(point) else { return }
        close()
    }

    private func outsideClickHandler() -> (NSPoint) -> Void {
        // A queued monitor callback belongs only to the row that installed it.
        { [weak self, rowVersion] point in
            guard let self, self.rowVersion == rowVersion else { return }
            self.outsideClick(at: point)
        }
    }

    private func installMonitors() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let dismiss = outsideClickHandler()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { _ in
            dismiss(NSEvent.mouseLocation)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            guard let self else { return event }
            if event.window !== self.panel {
                dismiss(event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation)
            }
            return event
        }
    }
}
