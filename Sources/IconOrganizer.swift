import AppKit

@MainActor
final class IconOrganizer: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    struct Entry {
        let id: String
        let name: String
        let icon: NSImage
        let inDrawer: Bool
        let note: String?
        let movable: Bool
        // A namesake may come and go between scans. Keep the original
        // name when the display label needs a bundle ID to tell them apart.
        var appName: String? = nil
        var originalName: String { appName ?? name }
    }

    private let move: (String, Bool) -> Void
    private let refresh: () -> Void
    private let window = OrganizerWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 500),
                                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                         backing: .buffered, defer: true)
    private let search = NSSearchField()
    private let bar = Column(drawer: false)
    private let drawer = Column(drawer: true)
    private var entries: [Entry] = []
    private var movableIDs = Set<String>()
    // AppKit can retain a move button while the table reloads. A fresh
    // appearance of the same ID must not revive that older action.
    private var buttonTokens: [String: UUID] = [:]
    private var firstClick: Entry?
    private static let pasteboardType = NSPasteboard.PasteboardType("local.tuckbar.MenuDrawer.organizer")
    private struct Drag {
        let entry: Entry
        let token = UUID().uuidString
    }
    private var drag: Drag?

    init(move: @escaping (String, Bool) -> Void, refresh: @escaping () -> Void) {
        self.move = move
        self.refresh = refresh
        super.init()
        window.title = L("Organize Menu Bar Icons", "整理菜单栏图标")
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 650, height: 350)
        window.delegate = self
        window.onFind = { [weak self] in self?.search.selectText(nil) }
        window.onRefresh = refresh
        window.onEscape = { [weak self] in
            guard let self, !self.search.stringValue.isEmpty else { return false }
            self.search.stringValue = ""
            self.filterChanged()
            return true
        }
        let content = window.contentView!
        let hint = NSTextField(wrappingLabelWithString:
            L("Drag right to add, left to remove. Double-click or use ← →.",
              "向右拖入第二排，向左拖出。也可双击应用或按 ← →。"))
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 13)
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        search.placeholderString = L("Find an app", "搜索应用")
        search.setAccessibilityLabel(search.placeholderString)
        search.toolTip = L("Find an app (⌘F). Press Return to select a result.", "搜索应用 (⌘F)，按回车键选中搜索结果。")
        search.delegate = self
        search.target = self
        search.action = #selector(filterChanged)
        search.sendsSearchStringImmediately = true
        let reload = NSButton(image: symbol("arrow.clockwise"), target: self, action: #selector(refreshItems))
        reload.bezelStyle = .texturedRounded
        reload.toolTip = L("Refresh icons (⌘R)", "刷新图标 (⌘R)")
        reload.setAccessibilityLabel(reload.toolTip)
        for column in [bar, drawer] {
            let table = column.table
            table.delegate = self
            table.dataSource = self
            table.registerForDraggedTypes([Self.pasteboardType])
            table.setDraggingSourceOperationMask(.move, forLocal: true)
            table.setDraggingSourceOperationMask([], forLocal: false)
            table.onClick = { [weak self, weak column] row, count in
                guard let self, let column else { return }
                self.click(in: column, row: row, count: count)
            }
            table.onMove = { [weak self, weak column] in
                guard let self, let column, let entry = column.selectedEntry else { return false }
                return self.requestMove(entry.id, toDrawer: !column.drawer)
            }
        }
        for view: NSView in [hint, search, reload, bar, drawer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            hint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            hint.centerYAnchor.constraint(equalTo: search.centerYAnchor),
            hint.trailingAnchor.constraint(equalTo: search.leadingAnchor, constant: -12),
            search.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            search.trailingAnchor.constraint(equalTo: reload.leadingAnchor, constant: -8),
            search.widthAnchor.constraint(equalToConstant: 166),
            reload.centerYAnchor.constraint(equalTo: search.centerYAnchor),
            reload.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            bar.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 16),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            drawer.topAnchor.constraint(equalTo: bar.topAnchor),
            drawer.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            drawer.widthAnchor.constraint(equalTo: bar.widthAnchor),
            drawer.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 14),
            drawer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18)
        ])
        window.initialFirstResponder = bar.table
    }

    var isVisible: Bool { window.isVisible || window.isMiniaturized }

    func present(_ entries: [Entry]) {
        if !isVisible {
            search.stringValue = ""
            window.center()
        }
        update(entries)
        if window.isMiniaturized { window.deminiaturize(nil) }
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        cancelGesture()
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        buttonTokens.removeAll()
        movableIDs.removeAll()
        cancelGesture()
        bar.table.deselectAll(nil)
        drawer.table.deselectAll(nil)
    }

    func update(_ entries: [Entry]) {
        // A scan can refresh artwork during a drag. Only a stable identity,
        // location and permission to move may survive the refresh.
        let grouped = Dictionary(grouping: entries, by: { $0.id.lowercased() })
        movableIDs = Set(entries.compactMap { entry in
            guard entry.movable, !entry.id.isEmpty, grouped[entry.id.lowercased()]?.count == 1 else { return nil }
            return entry.id
        })
        func current(_ source: Entry) -> Entry? {
            guard let matches = grouped[source.id.lowercased()], matches.count == 1,
                  let entry = matches.first, entry.id == source.id,
                  entry.originalName == source.originalName else { return nil }
            return entry
        }
        func stillMovable(_ source: Entry) -> Bool {
            guard movableIDs.contains(source.id), let entry = current(source) else { return false }
            return entry.inDrawer == source.inDrawer && entry.name == source.name
        }
        if let drag, !stillMovable(drag.entry) { cancelGesture() }
        if let firstClick, !stillMovable(firstClick) { self.firstClick = nil }
        for old in self.entries where !stillMovable(old) { buttonTokens[old.id] = nil }
        // Follow an app through an intermediate lock or a column change,
        // but never redirect the next arrow key to a conflicting identity.
        for column in [bar, drawer] {
            if let selected = column.selectedEntry, current(selected) == nil { column.table.deselectAll(nil) }
        }
        self.entries = entries
        reloadColumns()
    }

    @objc private func filterChanged() {
        buttonTokens.removeAll()
        cancelGesture()
        reloadColumns(revealSelection: true)
    }

    // Input methods can commit a full-width bundle ID. Preserve the exact
    // spelling first, then use the same width folding for filtering and Return.
    private var queries: [String] {
        let literal = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = literal.folding(options: .widthInsensitive, locale: nil)
        return literal == folded ? [literal] : [literal, folded]
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === search, !textView.hasMarkedText(),
              selector == #selector(NSResponder.insertNewline(_:)) || selector == #selector(NSResponder.moveDown(_:))
        else { return false }
        // Return or Down may reach the delegate before the field's final
        // search action. Resolve the command against the current text.
        filterChanged()
        // An exact ID in the second column beats a similarly named helper
        // in the first. Don't redirect an exact locked match to another app.
        func first(_ matches: (Entry) -> Bool) -> (Column, Int)? {
            for column in [bar, drawer] {
                if let index = column.rows.firstIndex(where: matches) { return (column, index) }
            }
            return nil
        }
        let terms = queries
        func exact(_ matches: (Entry, String) -> Bool) -> (Column, Int)? {
            for term in terms {
                if let result = first({ matches($0, term) }) { return result }
            }
            return nil
        }
        let byID = exact({ $0.id == $1 }) ?? exact({ $0.id.caseInsensitiveCompare($1) == .orderedSame })
        let byName = exact({ $0.name.localizedCaseInsensitiveCompare($1) == .orderedSame }) ??
            exact({ $0.originalName.localizedCaseInsensitiveCompare($1) == .orderedSame })
        if let (column, index) = byID ?? byName ?? first({ movableIDs.contains($0.id) }) ?? first({ _ in true }) {
            window.makeFirstResponder(column.table)
            column.table.selectRowIndexes([index], byExtendingSelection: false)
            column.table.scrollRowToVisible(index)
        }
        return true
    }

    @objc private func refreshItems() { refresh() }

    private func reloadColumns(revealSelection: Bool = false) {
        let terms = queries
        let matches = entries.filter { entry in
            terms.contains { $0.isEmpty || entry.name.localizedStandardContains($0) || entry.id.localizedStandardContains($0) }
        }
        let emptyText: String
        if matches.contains(where: { movableIDs.contains($0.id) }) {
            // A search can empty the destination. Keep that side visibly
            // available for a drop while the other side has movable results.
            emptyText = L("Drag an app here", "将应用拖到这里")
        } else {
            emptyText = terms[0].isEmpty ? L("No apps here", "暂无应用") : L("No matching apps", "没有匹配的应用")
        }
        // A move may first produce a locked row in its original column.
        // Track the current selection by ID across every snapshot, so a
        // later commit follows it only if the user hasn't selected another.
        let selected = bar.selectedEntry ?? drawer.selectedEntry
        for column in [bar, drawer] {
            // Follow a visible target through inserts and removals, but don't
            // undo a deliberate scroll away from the selection on every scan.
            let oldRow = column.table.selectedRow
            let wasVisible = oldRow >= 0 && column.table.visibleRect.intersects(column.table.rect(ofRow: oldRow))
            let total = entries.filter { $0.inDrawer == column.drawer }.count
            let shown = matches.filter { $0.inDrawer == column.drawer }
            column.rows = shown
            column.count.stringValue = shown.count == total ? "\(total)" : "\(shown.count) / \(total)"
            column.count.setAccessibilityLabel(L("Showing \(shown.count) of \(total) apps",
                                                 "共 \(total) 个应用，显示 \(shown.count) 个"))
            column.empty.stringValue = emptyText
            column.empty.isHidden = !shown.isEmpty
            column.table.reloadData()
            if let selected, let index = shown.firstIndex(where: { $0.id == selected.id }) {
                column.table.selectRowIndexes([index], byExtendingSelection: false)
                if revealSelection || selected.inDrawer != column.drawer || (wasVisible && oldRow != index) {
                    column.table.scrollRowToVisible(index)
                }
                if selected.inDrawer != column.drawer {
                    let source = selected.inDrawer ? drawer : bar
                    if window.firstResponder === source.table { window.makeFirstResponder(column.table) }
                }
            } else { column.table.deselectAll(nil) }
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let table = notification.object as? NSTableView, table.selectedRow >= 0 else { return }
        (table === bar.table ? drawer : bar).table.deselectAll(nil)
    }

    private func column(for table: NSTableView) -> Column? {
        if table === bar.table { return bar }
        if table === drawer.table { return drawer }
        return nil
    }

    // The move button and a press on its row share one lifetime. A locked
    // entry never registers its token, even if it becomes movable later.
    private func moveToken(for entry: Entry) -> UUID {
        let token = buttonTokens[entry.id] ?? UUID()
        if movableIDs.contains(entry.id) { buttonTokens[entry.id] = token }
        return token
    }

    // AppKit's row index may now belong to a different app. Require the
    // same movable entry on both clicks and ignore later clicks in a burst.
    private func click(in column: Column, row: Int, count: Int) {
        let previous = firstClick
        firstClick = nil
        guard column.rows.indices.contains(row) else {
            column.table.pressedToken = UUID()
            return
        }
        let entry = column.rows[row]
        column.table.pressedToken = moveToken(for: entry)
        guard movableIDs.contains(entry.id) else { return }
        if count == 1 { firstClick = entry }
        if count == 2, previous?.id == entry.id, previous?.inDrawer == column.drawer {
            requestMove(entry.id, toDrawer: !column.drawer)
        }
    }

    @discardableResult
    private func requestMove(_ id: String, toDrawer: Bool) -> Bool {
        let source = toDrawer ? bar : drawer
        guard movableIDs.contains(id), let index = source.rows.firstIndex(where: { $0.id == id }) else { return false }
        cancelGesture()
        source.table.selectRowIndexes([index], byExtendingSelection: false)
        if window.isKeyWindow { window.makeFirstResponder(source.table) }
        move(id, toDrawer)
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { column(for: tableView)?.rows.count ?? 0 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = column(for: tableView), column.rows.indices.contains(row) else { return nil }
        let entry = column.rows[row]
        let reuse = NSUserInterfaceItemIdentifier("OrganizerCell")
        let cell = tableView.makeView(withIdentifier: reuse, owner: self) as? Cell ?? Cell()
        cell.identifier = reuse
        let movable = movableIDs.contains(entry.id)
        let token = moveToken(for: entry)
        cell.show(entry, movable: movable, token: token) { [weak self] in
            guard let self, self.buttonTokens[entry.id] == token else { return }
            self.requestMove(entry.id, toDrawer: !entry.inDrawer)
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        cancelGesture()
        guard let column = column(for: tableView), column.rows.indices.contains(row) else { return nil }
        let entry = column.rows[row]
        guard movableIDs.contains(entry.id) else { return nil }
        // A refresh between mouse-down and drag start can put a different
        // app at this row. Accept only the original, still-movable entry.
        if let pressed = column.table.pressedToken, buttonTokens[entry.id] != pressed { return nil }
        let transaction = Drag(entry: entry)
        let item = NSPasteboardItem()
        guard item.setString(transaction.token, forType: Self.pasteboardType) else { return nil }
        drag = transaction
        return item
    }

    private func cancelGesture() {
        drag = nil
        firstClick = nil
        bar.targeted = false
        drawer.targeted = false
    }

    private func destination(_ table: NSTableView, source: Any?, token: String?) -> Column? {
        guard let drag, drag.token == token, let origin = source as? NSTableView,
              let from = column(for: origin), let to = column(for: table),
              from.drawer == drag.entry.inDrawer, from !== to, movableIDs.contains(drag.entry.id),
              from.rows.contains(where: { $0.id == drag.entry.id }) else { return nil }
        return to
    }

    private func dropToken(_ info: NSDraggingInfo) -> String? {
        // Do not even read an external pasteboard or accept a copied token.
        guard let source = info.draggingSource as? NSTableView, column(for: source) != nil,
              info.draggingSourceOperationMask.contains(.move),
              let items = info.draggingPasteboard.pasteboardItems, items.count == 1 else { return nil }
        return items[0].string(forType: Self.pasteboardType)
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard let to = destination(tableView, source: info.draggingSource, token: dropToken(info)) else {
            column(for: tableView)?.targeted = false
            return []
        }
        tableView.setDropRow(-1, dropOperation: .on)
        to.targeted = true
        return .move
    }

    private func accept(_ table: NSTableView, source: Any?, token: String?) -> Bool {
        guard let to = destination(table, source: source, token: token), let drag else { return false }
        return requestMove(drag.entry.id, toDrawer: to.drawer)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        accept(tableView, source: info.draggingSource, token: dropToken(info))
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   endedAt screenPoint: NSPoint, operation: NSDragOperation) { cancelGesture() }
}

private func symbol(_ name: String) -> NSImage {
    NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage()
}

@MainActor
private final class OrganizerWindow: NSWindow {
    var onFind: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onEscape: (() -> Bool)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f": onFind?(); return true
            case "r": onRefresh?(); return true
            case "w": performClose(nil); return true
            default: break
            }
        }
        if modifiers.isEmpty && event.keyCode == 53 {
            if (firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
            if onEscape?() != true { performClose(nil) }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class OrganizerTable: NSTableView {
    var onClick: ((Int, Int) -> Void)?
    var pressedToken: UUID?
    var onMove: (() -> Bool)?
    var onDragExit: (() -> Void)?
    var drawer = false

    override func mouseDown(with event: NSEvent) {
        defer { pressedToken = nil }
        let modified = !event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        let index = row(at: convert(event.locationInWindow, from: nil))
        onClick?(index, modified ? 0 : event.clickCount)
        if modified || event.clickCount <= 1 { super.mouseDown(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.isEmpty && event.keyCode == (drawer ? 123 : 124) {
            if event.isARepeat || onMove?() == true { return }
        }
        super.keyDown(with: event)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragExit?()
        super.draggingExited(sender)
    }
}

// The first click can expose the next row's +/− button under the pointer.
// Never send the second click of the same gesture to that new app.
private final class MoveButton: NSButton {
    override func mouseDown(with event: NSEvent) {
        if event.clickCount <= 1 { super.mouseDown(with: event) }
    }
}

@MainActor
private final class EmptyLabel: NSTextField {
    // Pass drops on the placeholder through to the empty table.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class Column: NSView {
    let table = OrganizerTable()
    let count = NSTextField(labelWithString: "")
    let empty = EmptyLabel(labelWithString: "")
    let drawer: Bool
    var rows: [IconOrganizer.Entry] = []
    var targeted = false { didSet { if targeted != oldValue { needsDisplay = true } } }
    var selectedEntry: IconOrganizer.Entry? {
        rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
    }

    init(drawer: Bool) {
        self.drawer = drawer
        super.init(frame: .zero)
        let title = drawer ? L("Tuckbar · Second Row", "Tuckbar 第二排") : L("Menu Bar", "系统菜单栏")
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        let icon = NSImageView(image: symbol(drawer ? "tray.full" : "menubar.rectangle"))
        icon.contentTintColor = drawer ? .systemTeal : .secondaryLabelColor
        icon.setAccessibilityElement(false)
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        count.textColor = .secondaryLabelColor
        count.alignment = .right
        empty.textColor = .secondaryLabelColor
        empty.font = .systemFont(ofSize: 13, weight: .medium)
        table.headerView = nil
        table.drawer = drawer
        table.style = .plain
        table.allowsMultipleSelection = false
        table.allowsColumnReordering = false
        table.allowsColumnResizing = false
        table.allowsEmptySelection = true
        table.rowHeight = 50
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.setAccessibilityLabel(title)
        table.onDragExit = { [weak self] in self?.targeted = false }
        let column = NSTableColumn(identifier: .init("application"))
        column.resizingMask = .autoresizingMask
        column.minWidth = 100
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.addTableColumn(column)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = table
        let divider = NSBox()
        divider.boxType = .separator
        for view: NSView in [icon, heading, count, divider, scroll, empty] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 15),
            icon.centerYAnchor.constraint(equalTo: topAnchor, constant: 22),
            icon.widthAnchor.constraint(equalToConstant: 20),
            heading.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            heading.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            count.leadingAnchor.constraint(greaterThanOrEqualTo: heading.trailingAnchor, constant: 8),
            count.centerYAnchor.constraint(equalTo: heading.centerYAnchor),
            count.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            divider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            divider.topAnchor.constraint(equalTo: topAnchor, constant: 44),
            scroll.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 3),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 11, yRadius: 11)
        NSColor.controlBackgroundColor.setFill()
        box.fill()
        if targeted {
            NSColor.controlAccentColor.withAlphaComponent(0.08).setFill()
            box.fill()
        }
        (targeted ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        box.lineWidth = targeted ? 2 : 1
        box.stroke()
    }
}

@MainActor
private final class Cell: NSTableCellView {
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let note = NSTextField(labelWithString: "")
    private var button = MoveButton()
    private var buttonToken: UUID?
    private var onMove: (() -> Void)?

    init() {
        super.init(frame: .zero)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        name.font = .systemFont(ofSize: 13, weight: .medium)
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        for label in [name, note] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
        }
        name.lineBreakMode = .byTruncatingMiddle
        for view in [icon, name, note] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ entry: IconOrganizer.Entry, movable: Bool, token: UUID, move: @escaping () -> Void) {
        // A reload may recycle the cell while its old control is tracking
        // a press. Never attach a new app's action to that same control.
        if buttonToken != token {
            if buttonToken != nil {
                button.action = nil
                button.isEnabled = false
                button.removeFromSuperview()
                button = MoveButton()
            }
            buttonToken = token
            button.bezelStyle = .regularSquare
            button.isBordered = false
            button.imagePosition = .imageOnly
            (button.cell as? NSButtonCell)?.imageDimsWhenDisabled = false
            button.target = self
            button.action = #selector(press(_:))
            addSubview(button)
        }
        let action = entry.inDrawer
            ? L("Remove \(entry.name) from the second row", "从第二排移除\(entry.name)")
            : L("Add \(entry.name) to the second row", "将\(entry.name)添加到第二排")
        let unavailable = entry.note ?? L("This app can’t be moved.", "此应用无法移动。")
        name.stringValue = entry.name
        note.stringValue = entry.note ?? (movable ? "" : unavailable)
        note.isHidden = note.stringValue.isEmpty
        icon.image = entry.icon
        icon.contentTintColor = entry.icon.isTemplate ? .labelColor : nil
        let glyph = movable ? (entry.inDrawer ? "minus.circle.fill" : "plus.circle.fill") : "lock.fill"
        button.image = symbol(glyph).withSymbolConfiguration(.init(pointSize: movable ? 18 : 12, weight: .regular))
        button.contentTintColor = movable ? .controlAccentColor : .secondaryLabelColor
        button.isEnabled = movable
        button.toolTip = movable ? action : unavailable
        button.setAccessibilityLabel(movable ? action : entry.name + " – " + unavailable)
        toolTip = note.isHidden ? entry.name : entry.name + "\n" + note.stringValue
        onMove = movable ? move : nil
        needsLayout = true
    }

    @objc private func press(_ sender: NSButton) {
        if sender === button { onMove?() }
    }

    override func layout() {
        super.layout()
        let mid = bounds.midY
        icon.frame = NSRect(x: 12, y: mid - 12, width: 24, height: 24)
        button.frame = NSRect(x: bounds.maxX - 39, y: mid - 15, width: 30, height: 30)
        let width = max(0, button.frame.minX - 51)
        let dy: CGFloat = isFlipped ? -1 : 1
        name.frame = NSRect(x: 46, y: mid - 9 + (note.isHidden ? 0 : 8 * dy), width: width, height: 18)
        note.frame = NSRect(x: 46, y: mid - 7 - 9 * dy, width: width, height: 15)
    }
}
