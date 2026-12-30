import AppKit

/// The status button summarizes distinct hidden owners. The drawer keeps
/// their individual badges, even if it remains open during a change.
@MainActor
final class BadgeCenter {
    private let status: NSStatusItem
    private let drawer: Drawer
    private var appearance: NSKeyValueObservation?
    private var lastRenderedDark: Bool?
    private var lastImageWidth: CGFloat = 18
    private var state = BadgeState()
    private lazy var dock = DockBadges { [weak self] values, owners in
        guard let self else { return }
        // A launch may end after the worker read its tile but before the
        // workspace change is delivered. Keep other apps' verified counts.
        let live = values.filter { self.state.launches[$0.key]?.isTerminated == false }
        self.state.receiveDock(live, from: owners)
        if self.state.usesWeChatDock, self.menuTicket != nil { self.cancelMenuRead() }
        self.refresh()
    }
    private var labels = [String: String]()
    private var weChatItem: MenuItemRef?
    private var next: DispatchWorkItem?
    private var menuTicket: Progress?
    private(set) var values = [String: String]()

    init(status: NSStatusItem, drawer: Drawer) {
        self.status = status
        self.drawer = drawer
        observeAppearance()
    }

    /// An AppKit button can be replaced without the unread total changing.
    /// Rebind its observer and redraw from current state without polling again.
    func restoreButton() {
        observeAppearance()
        refresh(.button)
    }

    private func observeAppearance() {
        appearance?.invalidate()
        appearance = status.button?.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self, !self.values.isEmpty else { return }
                self.refresh(.appearance)
            }
        }
    }

    func watch(_ items: [MenuItemRef]) {
        // Choose the same first item as the drawer for duplicate owners.
        var launches = [String: NSRunningApplication]()
        for item in items where BadgeTotal.eligible(item.bundleID) && launches[item.bundleID] == nil {
            guard let app = item.classic?.application ?? item.originalOwner,
                  app.processIdentifier == item.pid else { continue }
            launches[item.bundleID] = app
        }
        let previous = state.launches
        let previousLaunch = state.weChatLaunch
        state.watchRunningApps(launches)
        let changedLaunch = previousLaunch != state.weChatLaunch
        if previous != state.launches {
            labels.removeAll(keepingCapacity: true)
            for item in items where state.owners[item.bundleID] != nil && labels[item.bundleID] == nil {
                labels[item.bundleID] = ItemPresentation.displayName(for: item)
            }
            dock.watch(state.owners, launches: state.launches)
        }
        let current = items.first { $0.bundleID == BadgeState.weChat && $0.pid == state.owners[BadgeState.weChat] }
        if let current, changedLaunch || weChatItem?.identifier != current.identifier ||
            weChatItem?.sameElement(as: current) != true {
            cancelMenuRead()
            weChatItem = current
            state.receiveMenu(nil, from: current.pid)
            if !state.usesWeChatDock {
                let request = Progress(totalUnitCount: 1)
                menuTicket = request
                sampleWeChat(request)
            }
        } else if current == nil, weChatItem != nil {
            cancelMenuRead()
            weChatItem = nil
        }
        refresh()
    }

    func stop() {
        cancelMenuRead()
        weChatItem = nil
        labels.removeAll()
        state.watchRunningApps([:])
        dock.stop()
        refresh()
    }

    private func cancelMenuRead() {
        next?.cancel()
        next = nil
        menuTicket?.cancel()
        menuTicket = nil
    }

    private func sampleWeChat(_ request: Progress) {
        guard menuTicket === request, let item = weChatItem else { return }
        MenuAccess.read({ request.isCancelled ? nil : MenuItems.weChatBadge(item) }) { [weak self] result in
            guard let self, self.menuTicket === request else { return }
            let running = self.state.weChatLaunch?.isTerminated == false
            self.state.receiveMenu(running ? result : nil, from: item.pid)
            self.refresh()
            guard running else { self.cancelMenuRead(); return }
            let work = DispatchWorkItem { [weak self] in self?.sampleWeChat(request) }
            self.next = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.25, execute: work)
        }
    }

    private enum Refresh { case counts, button, appearance }

    private func refresh(_ reason: Refresh = .counts) {
        // The other source can still hold a count for an exited launch
        // while we wait for the new list of watched buttons.
        let updated = state.values.filter { state.launches[$0.key]?.isTerminated == false }
        guard values != updated else {
            if reason != .counts { render(appearanceOnly: reason == .appearance) }
            return
        }
        values = updated
        drawer.updateBadges(updated)
        render()
    }

    private func render(appearanceOnly: Bool = false) {
        guard let button = status.button else { return }
        let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // AppKit can temporarily change the appearance while preparing the
        // status item for another display. Replacing the image on every such
        // notification would schedule another pass, even for an identical icon.
        // Check the settled appearance on the next main queue turn. Badge
        // changes still need to update the image and accessibility details.
        guard !appearanceOnly || lastRenderedDark != dark else { return }
        lastRenderedDark = dark
        let total = BadgeTotal.display(values)
        let image = TuckbarMark.menuImage(badge: total, dark: dark)
        let delta = image.size.width - lastImageWidth
        lastImageWidth = image.size.width
        if delta != 0 { drawer.statusImageWidthChanged(by: delta) }
        let length = total == nil ? NSStatusItem.squareLength : image.size.width + 10
        if status.length != length { status.length = length }
        button.image = image
        if appearanceOnly { return }
        let details = values.keys.sorted().compactMap { id -> String? in
            guard let name = labels[id], let count = values[id] else { return nil }
            return L("\(name) · \(count) unread", "\(name) \(count) 条未读")
        }
        let text = (["Tuckbar"] + details).joined(separator: " · ")
        button.setAccessibilityLabel(text)
        button.toolTip = details.isEmpty ? L("Tuckbar · Click for hidden items", "Tuckbar · 点击展开隐藏的项目") : text
    }
}
