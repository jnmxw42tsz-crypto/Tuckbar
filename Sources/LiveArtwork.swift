import AppKit
import ApplicationServices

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
    // Row indices change on reopen. Only the exact same button from the
    // same launch can inherit a previous rejection of unchanged pixels.
    private struct ButtonKey: Hashable {
        let launch: NSRunningApplication
        let button: AXUIElement
        let identifier: String

        init?(_ item: MenuItemRef) {
            guard let app = item.classic?.application ?? item.originalOwner,
                  app.processIdentifier == item.pid, app.bundleIdentifier == item.bundleID else { return nil }
            launch = app
            button = item.button
            identifier = item.identifier
        }
    }
    private var badgeHistory: [ButtonKey: EmbeddedBadgeHistory] = [:]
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
        get { defaults.object(forKey: Self.key) == nil || defaults.bool(forKey: Self.key) }
        set {
            guard newValue != enabled else { return }
            defaults.set(newValue, forKey: Self.key)
            if !newValue { badgeHistory.removeAll() }
            restart()
        }
    }

    func watch(_ items: [MenuItemRef]) {
        guard !watched.elementsEqual(items, by: {
            ButtonKey($0) == ButtonKey($1) && $0.knownButtons == $1.knownButtons &&
                $0.isSupplementary == $1.isSupplementary
        }) else { return }
        watched = items
        let active = Set(items.compactMap(ButtonKey.init))
        badgeHistory = badgeHistory.filter { active.contains($0.key) && !$0.key.launch.isTerminated }
        restart()
    }

    func open(_ items: [MenuItemRef]) {
        entries = items
        restart()
    }

    func close() {
        entries = []
        cancel()
    }

    func stop() {
        watched = []
        badgeHistory.removeAll()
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
        restart(keepingFrames: true)
    }

    private func cancel(keepingFrames: Bool = false) {
        ticket?.cancel()
        ticket = nil
        next?.cancel()
        next = nil
        expiry?.cancel()
        expiry = nil
        // Release the frame cache on close. The history of watched buttons
        // contains only process-local digests of previous badge readings.
        guard !keepingFrames else { return }
        if drawer.isVisible {
            for index in frames.keys { drawer.updateArtwork(nil, at: index) }
        }
        frames.removeAll()
        lastGood.removeAll()
    }

    private func restart(keepingFrames: Bool = false) {
        cancel(keepingFrames: keepingFrames)
        guard enabled, drawer.isVisible, !entries.isEmpty else { return }
        let groups = Dictionary(grouping: watched) { ButtonKey($0)?.launch }
        var targets: [Int] = []
        unique.removeAll(keepingCapacity: true)
        for index in entries.indices {
            let item = entries[index]
            guard let key = ButtonKey(item), !key.launch.isTerminated, let group = groups[key.launch],
                  var current = group.first(where: { ButtonKey($0) == key }) else { continue }
            // Only update the exact opening button. Discovery can identify
            // further siblings while the row stays open, including hidden
            // ones. A later alias must not borrow any of their images.
            current.knownButtons.formUnion(group.map(\.button))
            entries[index] = current.rememberingSiblings(of: item)
            targets.append(index)
            // The identifier must be unique in both views of this launch.
            // A stale entry for a recycled PID belongs to a different group.
            if !item.identifier.isEmpty, group.filter({ $0.identifier == item.identifier }).count == 1,
               entries.filter({ $0.identifier == item.identifier && ButtonKey($0)?.launch == key.launch }).count == 1 {
                unique.insert(index)
            }
        }
        guard !targets.isEmpty else { return }
        let request = Progress(totalUnitCount: 1)
        ticket = request
        sample(targets, cursor: 0, request: request)
    }

    private func sample(_ targets: [Int], cursor: Int, request: Progress) {
        guard ticket === request, drawer.isVisible else { return }
        let items = entries, previous = frames, unique = unique
        let expires = DispatchTime.now() + 2.0
        // If discovery stalls, don't leave an old color or number on the row.
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.ticket === request else { return }
            self.restart()
        }
        expiry = timeout
        DispatchQueue.main.asyncAfter(deadline: expires, execute: timeout)
        MenuAccess.read({
            let end = min(expires, DispatchTime.now() + 0.42)
            var extras: [pid_t: [MenuItemRef]] = [:]
            var results: [(Int, ArtworkReader.Frame?, ArtworkDispute?)] = []
            for offset in targets.indices {
                guard !request.isCancelled, DispatchTime.now() < end else { break }
                let index = targets[(cursor + offset) % targets.count]
                var disputed: ArtworkDispute?
                let frame = autoreleasepool { () -> ArtworkReader.Frame? in
                    let item = items[index]
                    // A missed lookup on open is transient. Verify the original
                    // launch on each sample without forgetting its badge clear.
                    guard let launch = ButtonKey(item)?.launch, !launch.isTerminated,
                          launch.isEqual(NSRunningApplication(processIdentifier: item.pid)) else { return nil }
                    return ArtworkReader.read(item, previous: previous[index], deadline: end, ticket: request,
                                              allowAlias: unique.contains(index), extras: &extras,
                                              disputedPixels: { disputed = $0 })
                }
                results.append((index, frame, disputed))
            }
            return results
        }) { [weak self] results in
            guard let self, self.ticket === request, self.drawer.isVisible else { return }
            timeout.cancel()
            self.expiry = nil
            let now = DispatchTime.now()
            guard now < expires else { self.restart(); return }
            for (index, read, disputed) in results {
                guard let key = ButtonKey(items[index]) else { continue }
                let frame: ArtworkReader.Frame?
                if !key.launch.isTerminated {
                    var history = self.badgeHistory[key] ?? EmbeddedBadgeHistory()
                    frame = history.verified(read, disputedPixels: disputed)
                    self.badgeHistory[key] = history.hasEvidence ? history : nil
                } else {
                    self.badgeHistory[key] = nil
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
