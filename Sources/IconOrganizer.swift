import AppKit

@MainActor
final class IconOrganizer: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    struct Entry {
        let id: String
        let name: String
        let icon: NSImage
        let inDrawer: Bool
        let note: String?
        let movable: Bool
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
    private var pendingFocus: String?
    private static let pasteboardType = NSPasteboard.PasteboardType("local.tuckbar.MenuDrawer.organizer")
    private struct Drag {
        let id: String
        let fromDrawer: Bool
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
        let content = window.contentView!
        let hint = NSTextField(wrappingLabelWithString:
            L("Drag right to add to the second row, left to remove. Or use ← and →.",
              "向右拖入第二排，向左拖出。也可选中应用后按 ← 或 → 键。"))
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 13)
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        search.placeholderString = L("Find an app", "搜索应用")
        search.setAccessibilityLabel(search.placeholderString)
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
        cancelDrag()
        pendingFocus = nil
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        cancelDrag()
        pendingFocus = nil
    }

    func update(_ entries: [Entry]) {
        // A scan can refresh artwork during a drag. Only a stable identity,
        // location and permission to move may survive the refresh.
        let grouped = Dictionary(grouping: entries, by: { $0.id.lowercased() })
        movableIDs = Set(entries.compactMap { entry in
            guard entry.movable, !entry.id.isEmpty, grouped[entry.id.lowercased()]?.count == 1 else { return nil }
            return entry.id
        })
        if let drag {
            let source = self.entries.first { $0.id == drag.id }
            let valid = movableIDs.contains(drag.id) && entries.contains {
                $0.id == drag.id && $0.name == source?.name && $0.inDrawer == drag.fromDrawer
            }
            if !valid { cancelDrag() }
        }
        self.entries = entries
        reloadColumns()
    }

    @objc private func filterChanged() {
        cancelDrag()
        pendingFocus = nil
        reloadColumns()
    }

    @objc private func refreshItems() { refresh() }

    private func reloadColumns() {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        for column in [bar, drawer] {
            let all = entries.filter { $0.inDrawer == column.drawer }
            let shown = all.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) ||
                $0.id.localizedCaseInsensitiveContains(query) }
            let selected = column.selectedEntry?.id
            column.rows = shown
            column.count.stringValue = shown.count == all.count ? "\(all.count)" : "\(shown.count) / \(all.count)"
            column.empty.stringValue = all.isEmpty
                ? L("Drag an app here", "将应用拖到这里") : L("No matching apps", "没有匹配的应用")
            column.empty.isHidden = !shown.isEmpty
            column.table.reloadData()
            let target = pendingFocus ?? selected
            if let target, let index = shown.firstIndex(where: { $0.id == target }) {
                column.table.selectRowIndexes([index], byExtendingSelection: false)
                if pendingFocus != nil {
                    column.table.scrollRowToVisible(index)
                    if window.isKeyWindow { window.makeFirstResponder(column.table) }
                }
            } else { column.table.deselectAll(nil) }
        }
        pendingFocus = nil
    }

    private func column(for table: NSTableView) -> Column? {
        if table === bar.table { return bar }
        if table === drawer.table { return drawer }
        return nil
    }

    @discardableResult
    private func requestMove(_ id: String, toDrawer: Bool) -> Bool {
        guard movableIDs.contains(id),
              let entry = entries.first(where: { $0.id == id }), entry.inDrawer != toDrawer else { return false }
        cancelDrag()
        pendingFocus = id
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
        cell.show(entry, movable: movableIDs.contains(entry.id)) { [weak self] in
            self?.requestMove(entry.id, toDrawer: !entry.inDrawer)
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let column = column(for: tableView), column.rows.indices.contains(row) else { return nil }
        let entry = column.rows[row]
        guard movableIDs.contains(entry.id) else { return nil }
        let transaction = Drag(id: entry.id, fromDrawer: column.drawer)
        let item = NSPasteboardItem()
        guard item.setString(transaction.token, forType: Self.pasteboardType) else { return nil }
        drag = transaction
        return item
    }

    private func cancelDrag() {
        drag = nil
        bar.targeted = false
        drawer.targeted = false
    }

    private func destination(_ table: NSTableView, source: Any?, token: String?) -> Column? {
        guard let drag, drag.token == token, let origin = source as? NSTableView,
              let from = column(for: origin), let to = column(for: table),
              from.drawer == drag.fromDrawer, from !== to, movableIDs.contains(drag.id),
              from.rows.contains(where: { $0.id == drag.id }) else { return nil }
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
        guard let to = destination(tableView, source: info.draggingSource, token: dropToken(info)) else { return [] }
        tableView.setDropRow(-1, dropOperation: .on)
        to.targeted = true
        return .move
    }

    private func accept(_ table: NSTableView, source: Any?, token: String?) -> Bool {
        guard let to = destination(table, source: source, token: token), let drag else { return false }
        return requestMove(drag.id, toDrawer: to.drawer)
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        accept(tableView, source: info.draggingSource, token: dropToken(info))
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   endedAt screenPoint: NSPoint, operation: NSDragOperation) { cancelDrag() }
}

private func symbol(_ name: String) -> NSImage {
    NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage()
}

@MainActor
private final class OrganizerWindow: NSWindow {
    var onFind: (() -> Void)?
    var onRefresh: (() -> Void)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command {
            switch event.charactersIgnoringModifiers {
            case "f": onFind?(); return true
            case "r": onRefresh?(); return true
            case "w": performClose(nil); return true
            default: break
            }
        }
        if modifiers.isEmpty && event.keyCode == 53 { performClose(nil); return true }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class OrganizerTable: NSTableView {
    var onMove: (() -> Bool)?
    var onDragExit: (() -> Void)?
    var drawer = false

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.isEmpty && event.keyCode == (drawer ? 123 : 124) && onMove?() == true { return }
        super.keyDown(with: event)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragExit?()
        super.draggingExited(sender)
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
    private let button = NSButton()
    private var onMove: (() -> Void)?

    init() {
        super.init(frame: .zero)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        name.font = .systemFont(ofSize: 13, weight: .medium)
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(press)
        for label in [name, note] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
        }
        for view in [icon, name, note, button] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ entry: IconOrganizer.Entry, movable: Bool, move: @escaping () -> Void) {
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
        button.setAccessibilityLabel(button.toolTip)
        toolTip = note.isHidden ? entry.name : entry.name + "\n" + note.stringValue
        onMove = movable ? move : nil
        needsLayout = true
    }

    @objc private func press() { onMove?() }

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
