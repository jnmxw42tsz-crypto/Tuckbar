import Foundation

/// Project verified menu buttons into app-level choices. Saved pins alone
/// never create rows, so a closed app cannot become a launcher shortcut.
@MainActor
enum OrganizerPolicy {
    static func entries(catalog: [MenuItemRef], extras: [MenuItemRef], inDrawer: Set<String>,
                        pins: MenuBarPins, mode: BarMode, native: Bool, paused: Bool,
                        unavailable: Set<String>, awaitingButtons: Set<String>) -> [IconOrganizer.Entry] {
        var seen = Set<String>()
        var items = catalog.filter { MenuBarPins.canPin($0.bundleID) && seen.insert($0.bundleID).inserted }
        // Several iStat helpers can publish meters at once. Show one locked
        // app row, preferring the real status process regardless of scan order.
        func meterPriority(_ item: MenuItemRef) -> (Int, String) {
            switch item.bundleID.lowercased() {
            case "com.bjango.istatmenus.status": return (0, item.bundleID)
            case "com.bjango.istatmenus": return (1, item.bundleID)
            default: return (2, item.bundleID)
            }
        }
        if let meter = catalog.filter({ BarPolicy.nativeMeter($0.bundleID) })
            .min(by: { meterPriority($0) < meterPriority($1) }) {
            items.append(meter)
            seen.insert(meter.bundleID)
        }
        // Only visible groups belong in the organizer. A tucked group has
        // neither an independent switch nor a usable second-row button.
        items += extras.filter {
            ItemPresentation.isCustomGroup($0) && !inDrawer.contains($0.bundleID) &&
                seen.insert($0.bundleID).inserted
        }

        let rows = ItemPresentation.row(items)
        let appNames = rows.map { row -> String in
            // A drawer title can contain live status text. Use only the app
            // name for sorting and searching, even for a multi-button owner.
            let title = row.item.detail.isEmpty ? row.title : ItemPresentation.displayName(for: row.item)
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? row.item.bundleID : name
        }
        // App names can themselves contain " · ". Reserve each generated
        // label before deciding whether another literal name is unique.
        var names = appNames
        var counts = Dictionary(names.map { ($0.lowercased(), 1) }, uniquingKeysWith: +)
        for index in names.indices.sorted(by: { names[$0].utf8.count < names[$1].utf8.count }) {
            if counts[names[index].lowercased()] != 1 {
                names[index] += " · " + rows[index].item.bundleID
                counts[names[index].lowercased(), default: 0] += 1
            }
        }
        let spellings = Dictionary(grouping: seen, by: { $0.lowercased() })

        return rows.indices.map { index -> IconOrganizer.Entry in
            let row = rows[index]
            let id = row.item.bundleID
            let name = names[index]
            let pinned = pins.keepsVisible(id)
            // A saved exception can predate a failed release. Until the
            // release succeeds, show the button where the drawer has it.
            // While paused the two columns edit the next active selection.
            let selected = paused ? !pinned : inDrawer.contains(id)

            func entry(_ drawer: Bool, movable: Bool = true, note: String? = nil) -> IconOrganizer.Entry {
                .init(id: id, name: name, icon: row.icon, inDrawer: drawer, note: note, movable: movable,
                      appName: name == appNames[index] ? nil : appNames[index])
            }

            if BarPolicy.nativeMeter(id) {
                return entry(false, movable: false, note: L("Live meters stay in the menu bar", "实时读数保留在菜单栏"))
            }
            if ItemPresentation.isCustomGroup(row.item) {
                return entry(false, movable: false,
                             note: L("Can’t move this group separately", "由控制中心管理，无法单独移动"))
            }
            if spellings[id.lowercased()]?.count != 1 {
                return entry(selected, movable: false, note: L("Conflicting app identifiers", "应用标识符冲突"))
            }
            if mode == .hosted, !paused, !selected, !pinned, awaitingButtons.contains(id) {
                // Incomplete owners are also excluded from native switch
                // planning. Don't report a missing switch before the retry.
                return entry(false, movable: false, note: L("Waiting for icons · ⌘R to retry", "图标尚未就绪 · ⌘R 重试"))
            }
            if mode == .hosted && native && unavailable.contains(id) {
                return entry(inDrawer.contains(id), movable: false,
                             note: L("No separate macOS switch", "没有可单独操作的 macOS 开关"))
            }
            if paused && mode != .unavailable {
                return entry(selected, note: L("Applies when hiding resumes", "恢复隐藏后生效"))
            }
            if !native && (mode == .hosted || mode == .mirror) && selected == pinned {
                // An in-flight filter or mirror refresh has not applied
                // the last move yet. Repeating the same move would do nothing.
                return entry(selected, movable: false, note: L("Updating the second row…", "正在更新第二排…"))
            }
            switch mode {
            case .classic:
                // An unpinned button outside the confirmed section cannot
                // be tucked by unpinning it a second time.
                if !pinned && !selected {
                    return entry(false, movable: false,
                                 note: L("Adjust the divider to include this app", "请调整分隔线，将此应用纳入隐藏范围"))
                }
                return entry(selected, note: L("Hiding depends on the divider", "隐藏范围取决于分隔线位置"))
            case .mirror:
                return entry(selected, note: L("Original stays in the menu bar", "原图标保留在菜单栏"))
            case .hosted:
                if native && !selected && !pinned {
                    return entry(false, note: L("Move to retry the macOS switch", "移到第二排可重试 macOS 开关"))
                }
                if !native && pinned && unavailable.contains(id) {
                    return entry(false, note: L("No menu bar button detected", "未检测到顶栏按钮"))
                }
                return entry(selected)
            case .unavailable:
                return entry(false, movable: false, note: L("Grouping is unavailable", "暂时无法收起图标"))
            }
        }.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}
