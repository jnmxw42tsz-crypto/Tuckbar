import AppKit
import ApplicationServices

/// Read just the verified extra and its own immediate image. Menus, windows,
/// documents and screen content are outside this reader's scope.
private enum ArtworkReader {
    typealias Frame = ArtworkFrame

    static func read(_ item: MenuItemRef, previous: Frame?, deadline: DispatchTime,
                     ticket: Progress, allowAlias: Bool, extras: inout [pid_t: [MenuItemRef]]) -> Frame? {
        func current() -> Bool { !ticket.isCancelled && DispatchTime.now() < deadline }
        func valid(_ element: AXUIElement) -> Bool {
            var pid: pid_t = 0
            return current() && AXUIElementGetPid(element, &pid) == .success && pid == item.pid &&
                AXUIElementSetMessagingTimeout(element, 0.065) == .success
        }
        func fields(_ el: AXUIElement, _ keys: [String]) -> [AnyObject]? {
            var raw: CFArray?
            guard valid(el), AXUIElementCopyMultipleAttributeValues(el, keys as CFArray, [], &raw) == .success,
                  let values = raw as? [AnyObject], values.count == keys.count else { return nil }
            return values
        }
        func array(_ el: AXUIElement, _ name: String, limit: Int) -> [AnyObject]? {
            var count = 0, values: CFArray?
            guard valid(el) else { return nil }
            let status = AXUIElementGetAttributeValueCount(el, name as CFString, &count)
            if status == .attributeUnsupported || status == .noValue { return [] }
            // A custom control can expose one scalar Data value instead of
            // AppKit's one-element array. Never retry a busy or stale owner.
            if name == "AXImageData", status == .illegalArgument || (status == .success && count == 0) {
                guard current() else { return nil }
                var scalar: CFTypeRef?
                let result = AXUIElementCopyAttributeValue(el, name as CFString, &scalar)
                if result == .noValue || result == .attributeUnsupported { return [] }
                guard result == .success, let scalar, CFGetTypeID(scalar) == CFDataGetTypeID() else { return nil }
                return [scalar]
            }
            guard status == .success, count >= 0, count <= limit else { return nil }
            if count == 0 { return [] }
            guard current(), AXUIElementCopyAttributeValues(el, name as CFString, 0, count, &values) == .success,
                  let result = values as? [AnyObject], result.count == count else { return nil }
            return result
        }

        guard current(), let button = MenuItems.artworkButton(item),
              let direct = array(button, "AXImageData", limit: 1),
              let children = array(button, kAXChildrenAttribute, limit: 8) else { return nil }
        var source: AXUIElement?
        for raw in children {
            guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            let child = raw as! AXUIElement
            guard let info = fields(child, [kAXRoleAttribute, kAXHiddenAttribute]),
                  let role = info[0] as? String else { return nil }
            if role == kAXImageRole {
                guard source == nil, direct.isEmpty, info[1] as? Bool != true else { return nil }
                source = child
            }
        }
        let id = item.bundleID
        let acceptsDot = MenuBarPins.liveApps.contains(id)
        let keys = [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute, kAXHelpAttribute, "AXStatusLabel"]
        let buttonLabels = acceptsDot ? (fields(button, keys) ?? []).compactMap { $0 as? String } : []
        let imageLabels: [String]
        let bytes: Data?
        if let source {
            guard let raw = array(source, "AXImageData", limit: 1),
                  raw.isEmpty || raw.first is Data else { return nil }
            bytes = raw.first as? Data
            imageLabels = (acceptsDot || BadgeTotal.eligible(id))
                ? (fields(source, keys) ?? []).compactMap { $0 as? String } : []
        } else {
            guard direct.isEmpty || direct.first is Data else { return nil }
            bytes = direct.first as? Data
            imageLabels = []
        }
        guard current() else { return nil }
        let frame = Frame(owner: id, data: bytes, buttonLabels: buttonLabels,
                          imageLabels: imageLabels, previous: previous)
        guard current() else { return nil }
        if bytes == nil && frame == nil {
            // An app can expose a second AX representation of its native
            // button. A single matching stable ID on BOTH sides is required.
            // Never replace the click handle or guess by order or app name.
            guard allowAlias, source == nil, !item.isSupplementary, !item.identifier.isEmpty,
                  ArtworkMark.permitsAlternateArtwork(after: buttonLabels) else { return nil }
            if extras[item.pid] == nil {
                let remaining = Double(deadline.uptimeNanoseconds - min(deadline.uptimeNanoseconds,
                                                                       DispatchTime.now().uptimeNanoseconds)) / 1e9
                extras[item.pid] = MenuItems.supplementaryItems(for: [item.pid: id], skipping: [],
                                                               budget: min(0.12, remaining), requireComplete: true)
            }
            guard current(), let match = item.replacement(in: extras[item.pid] ?? []) else { return nil }
            return read(match, previous: previous, deadline: deadline, ticket: ticket,
                        allowAlias: false, extras: &extras)
        }
        return frame
    }
}

/// Only an open row with the global preference enabled can start reads.
/// The row never changes identity or order during a sampling session.
@MainActor
final class LiveArtworkCenter {
    private static let key = "PreferLiveMenuBarIcons"
    private let drawer: Drawer
    private let defaults: UserDefaults
    private var watched: [MenuItemRef] = []
    private var entries: [MenuItemRef] = []
    private var frames: [Int: ArtworkReader.Frame] = [:]
    private var badgeHistory: [Int: EmbeddedBadgeHistory] = [:]
    private var launches: [pid_t: NSRunningApplication] = [:]
    private var unique = Set<Int>()
    private var lastGood: [Int: DispatchTime] = [:]
    private var ticket: Progress?
    private var next: DispatchWorkItem?
    private var expiry: DispatchWorkItem?

    init(drawer: Drawer, defaults: UserDefaults) {
        self.drawer = drawer
        self.defaults = defaults
        drawer.didClearCount = { [weak self] owner in self?.countCleared(for: owner) }
    }

    var enabled: Bool {
        get { defaults.bool(forKey: Self.key) }
        set {
            guard newValue != enabled else { return }
            defaults.set(newValue, forKey: Self.key)
            restart()
        }
    }

    func watch(_ items: [MenuItemRef]) {
        guard !watched.elementsEqual(items, by: {
            $0.bundleID == $1.bundleID && $0.identifier == $1.identifier && $0.sameElement(as: $1)
        }) else { return }
        watched = items
        restart()
    }

    func open(_ items: [MenuItemRef]) {
        entries = items
        launches.removeAll()
        for item in items where launches[item.pid] == nil {
            if let app = NSRunningApplication(processIdentifier: item.pid), !app.isTerminated,
               app.bundleIdentifier == item.bundleID { launches[item.pid] = app }
        }
        restart()
    }

    func close() {
        entries = []
        launches.removeAll()
        cancel()
    }

    func stop() {
        watched = []
        close()
    }

    private func countCleared(for owner: String) {
        guard ticket != nil else { return }
        // Discard in-flight replies from before the count cleared. Keep the
        // other apps' pictures visible and ask for a fresh reading.
        for index in entries.indices where entries[index].bundleID == owner {
            frames[index] = nil
            lastGood[index] = nil
        }
        restart(.countCleared)
    }

    private enum Reset { case session, retry, countCleared }

    private func cancel(_ reason: Reset = .session) {
        ticket?.cancel()
        ticket = nil
        next?.cancel()
        next = nil
        expiry?.cancel()
        expiry = nil
        if reason == .session { badgeHistory.removeAll() }
        guard reason != .countCleared else { return }
        if drawer.isVisible {
            for index in frames.keys { drawer.updateArtwork(nil, at: index) }
        }
        frames.removeAll()
        lastGood.removeAll()
    }

    private func restart(_ reason: Reset = .session) {
        cancel(reason)
        guard enabled, drawer.isVisible, !entries.isEmpty else { return }
        let targets = entries.indices.filter { index in
            let item = entries[index]
            return watched.contains { $0.bundleID == item.bundleID && $0.identifier == item.identifier &&
                $0.sameElement(as: item) }
        }
        guard !targets.isEmpty else { return }
        unique = Set(targets.filter { index in
            let item = entries[index]
            func matches(_ candidate: MenuItemRef) -> Bool {
                candidate.pid == item.pid && candidate.bundleID == item.bundleID &&
                    candidate.identifier == item.identifier
            }
            return !item.identifier.isEmpty && entries.filter(matches).count == 1 && watched.filter(matches).count == 1
        })
        let request = Progress(totalUnitCount: 1)
        ticket = request
        sample(targets, cursor: 0, request: request)
    }

    private func sample(_ targets: [Int], cursor: Int, request: Progress) {
        guard ticket === request, drawer.isVisible else { return }
        let items = entries, previous = frames, unique = unique, launches = launches
        let expires = DispatchTime.now() + 2.0
        // If discovery stalls, don't leave an old color or number on the row.
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.ticket === request else { return }
            self.restart(.retry)
        }
        expiry = timeout
        DispatchQueue.main.asyncAfter(deadline: expires, execute: timeout)
        MenuAccess.read({
            let end = min(expires, DispatchTime.now() + 0.42)
            var extras: [pid_t: [MenuItemRef]] = [:]
            var results: [(Int, ArtworkReader.Frame?)] = []
            for offset in targets.indices {
                guard !request.isCancelled, DispatchTime.now() < end else { break }
                let index = targets[(cursor + offset) % targets.count]
                let frame = autoreleasepool { () -> ArtworkReader.Frame? in
                    let item = items[index]
                    guard let launch = launches[item.pid], !launch.isTerminated,
                          launch.isEqual(NSRunningApplication(processIdentifier: item.pid)) else { return nil }
                    return ArtworkReader.read(item, previous: previous[index], deadline: end, ticket: request,
                                              allowAlias: unique.contains(index), extras: &extras)
                }
                results.append((index, frame))
            }
            return results
        }) { [weak self] results in
            guard let self, self.ticket === request, self.drawer.isVisible else { return }
            timeout.cancel()
            self.expiry = nil
            let now = DispatchTime.now()
            guard now < expires else { self.restart(.retry); return }
            for (index, read) in results {
                let frame: ArtworkReader.Frame?
                if launches[items[index].pid]?.isTerminated == false {
                    frame = self.badgeHistory[index, default: EmbeddedBadgeHistory()].verified(read)
                } else {
                    self.badgeHistory[index] = nil
                    frame = nil
                }
                let old = self.frames[index]
                self.lastGood[index] = frame == nil ? nil : now
                guard old?.data != frame?.data || old?.mark != frame?.mark else { continue }
                self.frames[index] = frame
                self.drawer.updateArtwork(frame?.presentation(), at: index)
            }
            for (index, time) in self.lastGood where time + 2 < now {
                self.lastGood[index] = nil
                self.frames[index] = nil
                self.drawer.updateArtwork(nil, at: index)
            }
            let position = (cursor + results.count) % targets.count
            let work = DispatchWorkItem { [weak self] in self?.sample(targets, cursor: position, request: request) }
            self.next = work
            let delay = results.count < targets.count ? 0.15 : 0.8
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }
}
