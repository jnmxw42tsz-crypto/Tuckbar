
// Concatenate with IconOrganizer.swift to exercise its private offscreen
// content and drop validation. No window is presented and no system
// pasteboard, event queue or preference domain is used.
private var organizerChinese = false
func L(_ english: String, _ chinese: String) -> String { organizerChinese ? chinese : english }

private final class ComposingEditor: NSTextView {
    override func hasMarkedText() -> Bool { true }
}

@main
@MainActor
enum IconOrganizerTests {
    private static var checks = 0

    static func check(_ pass: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        precondition(pass(), message)
    }

    static func main() {
        _ = NSApplication.shared
        for chinese in [false, true] {
            organizerChinese = chinese
            IconOrganizer.testContent()
        }
        print("Icon organizer passed \(checks) offscreen checks.")
    }
}

private extension IconOrganizer {
    static func testContent() {
        let image = NSImage(size: NSSize(width: 24, height: 24))
        func entry(_ id: String, _ name: String, drawer: Bool = false, movable: Bool = true,
                   note: String? = nil) -> Entry {
            Entry(id: id, name: name, icon: image, inDrawer: drawer, note: note, movable: movable)
        }
        var moves = [String]()
        var refreshes = 0
        let app = entry("com.test.read", "Reader")
        let locked = entry("com.apple.system", "Clock", movable: false, note: L("System item", "系统图标"))
        let chat = entry("com.test.chat", "聊天 Chat", drawer: true)
        let items = [app, locked, chat]
        let ui = IconOrganizer(move: { moves.append($0 + ($1 ? " right" : " left")) },
                               refresh: { refreshes += 1 })
        ui.update(items)
        ui.checkInteraction(app, locked, chat, moves: { moves }, refreshes: { refreshes })
    }

    func checkInteraction(_ app: Entry, _ locked: Entry, _ chat: Entry, moves: () -> [String], refreshes: () -> Int) {
        func check(_ value: Bool, _ message: String) { IconOrganizerTests.check(value, message) }
        let items = [app, locked, chat]
        let left = bar.table, right = drawer.table
        let content = window.contentView!
        func layout() {
            content.layoutSubtreeIfNeeded()
            for table in [left, right] { table.layoutSubtreeIfNeeded() }
        }
        func token(_ table: NSTableView, _ index: Int) -> String? {
            let item = self.tableView(table, pasteboardWriterForRow: index) as? NSPasteboardItem
            return item?.string(forType: Self.pasteboardType)
        }
        func key(_ code: UInt16, repeated: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                             windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                             isARepeat: repeated, keyCode: code)!
        }
        func arrow(_ table: NSTableView, _ index: Int) -> NSButton {
            let cell = self.tableView(table, viewFor: table.tableColumns[0], row: index)!
            cell.frame = NSRect(x: 0, y: 0, width: 280, height: 50)
            cell.layoutSubtreeIfNeeded()
            return cell.subviews.compactMap { $0 as? NSButton }.first!
        }
        layout()
        check(!isVisible, "offscreen construction must not present a window")
        check(left.numberOfRows == 2 && right.numberOfRows == 1 && bar.count.stringValue == "2" &&
              drawer.count.stringValue == "1", "both lists reflect the controller's snapshot")
        check(left.accessibilityLabel() == L("Menu Bar", "系统菜单栏") && search.placeholderString == L("Find an app", "搜索应用"),
              "localize the column and search field")
        for size in [window.contentMinSize, NSSize(width: 900, height: 600)] {
            window.setContentSize(size)
            layout()
            check(bar.frame.maxX < drawer.frame.minX && bar.frame.width == drawer.frame.width &&
                  bar.frame.minY >= 0 && drawer.frame.maxY < search.frame.minY,
                  "minimum and expanded layouts keep both columns separate")
            check(left.bounds.width >= 250 && right.bounds.width >= 250 &&
                  left.tableColumns[0].width >= 240 && right.tableColumns[0].width >= 240,
                  "both table columns fill their scroll views")
        }
        let disabled = arrow(left, 1)
        check(!disabled.isEnabled && disabled.toolTip == locked.note && token(left, 1) == nil &&
              !requestMove(locked.id, toDrawer: true), "a locked item has an explanation and no move action")
        check(disabled.accessibilityLabel()?.contains(locked.name) == true &&
              disabled.accessibilityLabel()?.contains(locked.note!) == true,
              "a locked control announces the app and the reason")
        check(token(left, -1) == nil && token(right, 20) == nil, "reject invalid row indexes")
        let valid = token(left, 0)!
        check(valid != app.id && !valid.contains(app.name), "dragging puts only an opaque token on the pasteboard")
        check(!accept(right, source: nil, token: valid) && !accept(right, source: NSTableView(), token: valid) &&
              !accept(right, source: right, token: valid) && !accept(left, source: left, token: valid) &&
              !accept(right, source: left, token: "copied") && moves().isEmpty,
              "external, forged and same-column drops cannot move anything")
        check(accept(right, source: left, token: valid) && !accept(right, source: left, token: valid) &&
              moves() == [app.id + " right"], "a legal drag moves exactly once")
        update(items)
        let back = token(right, 0)!
        check(accept(left, source: right, token: back) && moves().last == chat.id + " left",
              "a drop on the menu bar moves in the opposite direction")
        update(items)
        let live = token(left, 0)!
        update([app, chat])
        check(accept(right, source: left, token: live), "unrelated scan changes preserve a valid drag")
        update(items)
        let revoked = token(left, 0)!
        update([Entry(id: app.id, name: app.name, icon: app.icon, inDrawer: false,
                      note: "Unavailable", movable: false), locked, chat])
        update(items)
        check(!accept(right, source: left, token: revoked), "losing move permission invalidates the drag")
        let stale = token(left, 0)!
        update([locked, chat])
        update(items)
        check(!accept(right, source: left, token: stale), "reappearing IDs cannot revive a stale drag")
        let interrupted = token(left, 0)!
        check(token(left, 1) == nil && !accept(right, source: left, token: interrupted),
              "a failed drag on a locked row cannot leave the previous drag available")
        let replaced = token(left, 0)!
        drawer.targeted = true
        let replacement = token(left, 0)!
        check(!drawer.targeted && !accept(right, source: left, token: replaced) && replacement != replaced,
              "a replacement drag clears the old highlight and invalidates the old token")
        search.stringValue = "  REAd "
        filterChanged()
        check(!accept(right, source: left, token: replacement) && left.numberOfRows == 1 &&
              right.numberOfRows == 0 && !drawer.empty.isHidden && bar.count.stringValue == "1 / 2",
              "search filters both sides and invalidates an in-progress drag")
        check(drawer.empty.stringValue == L("Drag an app here", "将应用拖到这里") &&
              accept(right, source: left, token: token(left, 0)),
              "a filtered destination still offers and accepts a drop")
        search.stringValue = "NoSuchApp"
        filterChanged()
        check(bar.empty.stringValue == L("No matching apps", "没有匹配的应用") &&
              drawer.empty.stringValue == bar.empty.stringValue, "an empty search offers no impossible drop")
        search.stringValue = "聊天"
        filterChanged()
        check(right.numberOfRows == 1 && left.numberOfRows == 0, "search understands Chinese app names")
        let editor = NSTextView()
        let enter = #selector(NSResponder.insertNewline(_:))
        let down = #selector(NSResponder.moveDown(_:))
        let searchMoves = moves().count
        check(!control(search, textView: ComposingEditor(), doCommandBy: enter),
              "Return belongs to the input method during composition")
        check(control(search, textView: editor, doCommandBy: enter) &&
              drawer.selectedEntry?.id == chat.id && window.firstResponder === right && moves().count == searchMoves,
              "Return focuses the match without moving it")
        search.stringValue = "com.apple.system"
        filterChanged()
        check(control(search, textView: editor, doCommandBy: down) &&
              bar.selectedEntry?.id == locked.id && left.onMove?() == false && moves().count == searchMoves,
              "a locked search result stays inspectable but cannot move")
        search.stringValue = ""
        filterChanged()
        update([locked, chat])
        check(control(search, textView: editor, doCommandBy: down) && drawer.selectedEntry?.id == chat.id,
              "Down prefers a movable match over a locked one")
        update(items)
        let before = moves().count
        window.makeFirstResponder(left)
        left.selectRowIndexes([0], byExtendingSelection: false)
        left.keyDown(with: key(124))
        left.keyDown(with: key(124, repeated: true))
        check(moves().count == before + 1 && moves().last == app.id + " right",
              "holding Right Arrow sends only one request while the move is pending")
        let moved = Entry(id: app.id, name: app.name, icon: app.icon, inDrawer: true, note: nil, movable: true)
        let updating = Entry(id: app.id, name: app.name, icon: app.icon, inDrawer: false,
                             note: L("Updating the second row…", "正在更新第二排…"), movable: false)
        update([updating, locked, chat])
        check(bar.selectedEntry?.id == app.id && token(left, 0) == nil,
              "the selection survives an intermediate locked snapshot without allowing another move")
        update([locked, chat, moved])
        check(drawer.selectedEntry?.id == app.id && bar.selectedEntry == nil && window.firstResponder === right,
              "the moved app stays selected after the asynchronous update commits")
        right.keyDown(with: key(123))
        right.keyDown(with: key(123, repeated: true))
        check(moves().count == before + 2 && moves().last == app.id + " left",
              "holding Left Arrow sends only one request to move the app back")
        update(items)
        left.selectRowIndexes([0], byExtendingSelection: false)
        right.selectRowIndexes([0], byExtendingSelection: false)
        check(bar.selectedEntry == nil && drawer.selectedEntry?.id == chat.id,
              "only the most recently selected row is highlighted")
        search.stringValue = "Reader"
        filterChanged()
        check(window.performKeyEquivalent(with: key(53)) && search.stringValue.isEmpty &&
              left.numberOfRows == 2 && right.numberOfRows == 1,
              "Escape clears the filter before closing the organizer")
        let cell = self.tableView(left, viewFor: left.tableColumns[0], row: 0)!
        let button = cell.subviews.compactMap { $0 as? NSButton }.first!
        check(button.isEnabled && button.accessibilityLabel() ==
              L("Add Reader to the second row", "将Reader添加到第二排"), "the add control is explicit")
        check(arrow(right, 0).accessibilityLabel() ==
              L("Remove 聊天 Chat from the second row", "从第二排移除聊天 Chat"), "the remove control is explicit")
        withExtendedLifetime(cell) { button.performClick(nil) }
        check(moves().count == before + 3 && moves().last == app.id + " right", "click fires once")
        update([updating, locked, chat])
        right.selectRowIndexes([0], byExtendingSelection: false)
        update([locked, chat, moved])
        check(drawer.selectedEntry?.id == chat.id, "a later selection wins over an earlier move")
        checkDoubleClick(app, moved: moved, locked: locked, chat: chat, moves: moves)
        checkRefresh(app, moved: moved, updating: updating, chat: chat, moves: moves)
        update([app, locked])
        layout()
        check(right.numberOfRows == 0 && !drawer.empty.isHidden &&
              drawer.empty.stringValue == L("Drag an app here", "将应用拖到这里") &&
              right.bounds.height >= right.enclosingScrollView!.contentSize.height - 1,
              "the full empty list remains a drop target")
        check(accept(right, source: left, token: token(left, 0)), "the empty column accepts the first item")
        let alias = Entry(id: app.id.uppercased(), name: "Alias", icon: app.icon, inDrawer: true, note: nil, movable: true)
        update([app, alias])
        check(token(left, 0) == nil && token(right, 0) == nil, "duplicate IDs are never guessed")
        let many = (0..<40).map { i in
            Entry(id: "test.\(i)", name: "Example \(i)", icon: app.icon, inDrawer: false, note: nil, movable: true)
        }
        update(many)
        layout()
        check(left.numberOfRows == 40 && left.bounds.height > left.visibleRect.height,
              "a long list scrolls instead of growing the window")
        search.stringValue = "Example 39"
        filterChanged()
        _ = control(search, textView: editor, doCommandBy: enter)
        _ = window.performKeyEquivalent(with: key(53))
        layout()
        check(bar.selectedEntry?.id == "test.39" && left.visibleRect.intersects(left.rect(ofRow: 39)),
              "clearing a filter keeps the selected result in view")
        // A refresh can insert a batch of newly discovered apps above a
        // selected one. The keyboard target should stay visible as it moves.
        let extra = (0..<12).map { i in
            Entry(id: "added.\(i)", name: "Added \(i)", icon: app.icon, inDrawer: false, note: nil, movable: true)
        }
        update(extra + many)
        layout()
        check(bar.selectedEntry?.id == "test.39" && left.visibleRect.intersects(left.rect(ofRow: 51)),
              "a refresh keeps a visible keyboard selection in view after rows are inserted")
        left.scrollRowToVisible(0)
        layout()
        update(many)
        layout()
        check(bar.selectedEntry?.id == "test.39" && left.visibleRect.intersects(left.rect(ofRow: 0)),
              "a refresh respects manual scrolling away from the selection")
        refreshItems()
        check(refreshes() == 1, "refresh invokes the controller")
        let closing = token(left, 0)!
        let oldCell = self.tableView(left, viewFor: left.tableColumns[0], row: 0)!
        let oldButton = oldCell.subviews.compactMap { $0 as? NSButton }.first!
        let beforeClose = moves().count
        close()
        check(!isVisible && !accept(right, source: left, token: closing), "closing cancels live drags")
        withExtendedLifetime(oldCell) {
            oldButton.performClick(nil)
            update(many)
            oldButton.performClick(nil)
        }
        check(moves().count == beforeClose,
              "a retained move button cannot change placement after close or on the next snapshot")
        let freshCell = self.tableView(left, viewFor: left.tableColumns[0], row: 0)!
        freshCell.subviews.compactMap { $0 as? NSButton }.first!.performClick(nil)
        check(moves().count == beforeClose + 1 && moves().last == "test.0 right",
              "the current move button for the same app remains usable")
    }

    func checkRefresh(_ app: Entry, moved: Entry, updating: Entry, chat: Entry, moves: () -> [String]) {
        func check(_ value: Bool, _ message: String) { IconOrganizerTests.check(value, message) }
        let left = bar.table
        let renamed = Entry(id: app.id, name: "Different App", icon: app.icon,
                            inDrawer: false, note: nil, movable: true)
        let initial = [app, chat]
        func retainedClick(_ refresh: () -> Void) -> Int {
            update(initial)
            let cell = tableView(left, viewFor: left.tableColumns[0], row: 0)!
            let button = cell.subviews.compactMap { $0 as? NSButton }.first!
            let before = moves().count
            refresh()
            withExtendedLifetime(cell) { button.performClick(nil) }
            return moves().count - before
        }
        check(retainedClick({ update([app]) }) == 1 && moves().last == app.id + " right",
              "an independent app leaving does not cancel a stable move button")
        check(retainedClick({ update([renamed, chat]) }) == 0,
              "a retained button cannot move a renamed replacement")
        for change in [[chat], [updating, chat], [moved, chat], [app, renamed, chat]] {
            check(retainedClick({ update(change); update(initial) }) == 0,
                  "a missing, locked, moved or ambiguous app cannot revive its old button")
        }
        check(retainedClick({
            search.stringValue = chat.id
            filterChanged()
            search.stringValue = ""
            filterChanged()
        }) == 0, "clearing a filter cannot revive an excluded button")

        let before = moves().count
        for command in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:))] {
            // Deliver the command before the field sends its search action.
            search.stringValue = chat.id
            check(control(search, textView: NSTextView(), doCommandBy: command) &&
                  drawer.selectedEntry?.id == chat.id && bar.selectedEntry == nil && moves().count == before,
                  "Return and Down use the current search text, even before the search action")
            search.stringValue = ""
            filterChanged()
        }
        update(initial)
        left.selectRowIndexes([0], byExtendingSelection: false)
        update([renamed, app, chat])
        check(bar.selectedEntry == nil && drawer.selectedEntry == nil,
              "a duplicate identity cannot take over the keyboard selection")
        left.selectRowIndexes([1], byExtendingSelection: false)
        update([renamed, chat])
        check(left.onMove?() == false && moves().count == before,
              "a locked selection cannot move a different survivor of the ID conflict")
        update(initial)
        left.selectRowIndexes([0], byExtendingSelection: false)
        update([renamed, chat])
        check(left.onMove?() == false && moves().count == before,
              "an identity change requires an explicit new selection")
    }

    func checkDoubleClick(_ app: Entry, moved: Entry, locked: Entry, chat: Entry, moves: () -> [String]) {
        func check(_ value: Bool, _ message: String) { IconOrganizerTests.check(value, message) }
        func secondClick(_ table: NSTableView, row: Int) -> NSEvent {
            let rect = table.rect(ofRow: row)
            let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            return NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                      timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                      clickCount: 2, pressure: 1)!
        }
        let left = bar.table, right = drawer.table
        let next = Entry(id: "com.test.next", name: "Next", icon: app.icon, inDrawer: false, note: nil, movable: true)
        let before = moves().count
        // Simulate the first click callback directly. Only the second event
        // goes through mouseDown, avoiding AppKit's live mouse tracking loop.
        update([app, next, chat])
        left.onClick?(0, 1)
        update([next, app, chat])
        left.mouseDown(with: secondClick(left, row: 0))
        left.onClick?(1, 1)
        update([locked, chat])
        update([locked, app, chat])
        left.mouseDown(with: secondClick(left, row: 1))
        left.onClick?(0, 1)
        left.mouseDown(with: secondClick(left, row: 0))
        check(moves().count == before, "stale clicks and double-clicks on locked rows do nothing")
        left.onClick?(1, 1)
        update([locked, app])
        left.mouseDown(with: secondClick(left, row: 1))
        check(moves().count == before + 1 && moves().last == app.id + " right",
              "a row double-click moves one app through an unrelated refresh")
        update([locked, chat, moved])
        right.onClick?(1, 1)
        right.mouseDown(with: secondClick(right, row: 1))
        check(moves().count == before + 2 && moves().last == app.id + " left",
              "a double-click on a drawer app moves it back")
        update([app, next])
        let first = tableView(left, viewFor: left.tableColumns[0], row: 0)!
        first.subviews.compactMap { $0 as? NSButton }.first!.performClick(nil)
        update([next, moved])
        let exposed = tableView(left, viewFor: left.tableColumns[0], row: 0)!
        exposed.subviews.compactMap { $0 as? NSButton }.first!.mouseDown(with: secondClick(left, row: 0))
        left.mouseDown(with: secondClick(left, row: 0))
        check(moves().count == before + 3 && moves().last == app.id + " right",
              "a second click cannot move the next app exposed beneath the button")
    }
}
