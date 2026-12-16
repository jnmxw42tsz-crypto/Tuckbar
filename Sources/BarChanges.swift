import AppKit
import ApplicationServices

/// Watch the host's shallow tree. Changes to titles and positions should
/// never trigger a full scan of the owners of the status buttons.
@MainActor
final class BarChanges {
    private let onChange: () -> Void
    private let onPoll: () -> Void
    private let worker = DispatchQueue(label: "local.tuckbar.bar-changes", qos: .utility)
    private var timer: Timer?
    private var pending: DispatchWorkItem?
    private var observer: AXObserver?
    private var listener: NSObjectProtocol?
    private var host: pid_t?
    private var groups: Set<AXUIElement>?
    private var candidate: Set<AXUIElement>?
    private var unstableReadings = 0
    private var generation = 0
    private var sampling = false
    private var startedSampling = false

    init(onChange: @escaping () -> Void, onPoll: @escaping () -> Void) {
        self.onChange = onChange
        self.onPoll = onPoll
    }

    func start() {
        guard timer == nil else { return }
        // Some helpers create their status item long after launching, without
        // a corresponding host notification. Check the shallow tree as a fallback.
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.timer != nil else { return }
                if self.pending == nil { self.sample() }
                // A hidden app can change its extras without touching the
                // host tree. Use this same timer for a bounded owner check.
                self.onPoll()
            }
        }
        timer?.tolerance = 1
        sample()
    }

    func stop() {
        generation += 1
        timer?.invalidate()
        timer = nil
        pending?.cancel()
        pending = nil
        sampling = false
        startedSampling = false
        host = nil
        groups = nil
        candidate = nil
        unstableReadings = 0
        bind(nil)
    }

    // Use a fixed leading deadline. Repeated AX events cannot postpone a
    // check forever or enqueue a separate query for every dynamic menu title.
    private func schedule() {
        // Two rapid confirmations after the first difference. If all three
        // readings disagree, only the regular timer checks for stability.
        guard timer != nil, pending == nil, !sampling, unstableReadings < 3 else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.sample()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func sample() {
        guard timer != nil, !sampling else { return }
        sampling = true
        let first = !startedSampling
        startedSampling = true
        let token = generation
        let bound = observer == nil ? nil : host
        worker.async { [weak self] in
            let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent")
                .first?.processIdentifier
            let connection = pid == bound ? nil : pid.flatMap(Self.connect)
            let current = pid.flatMap(Self.membership)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.sampling = false
                if pid != bound { self.bind(connection) }
                if self.host != pid {
                    self.host = pid
                    self.groups = nil
                    self.candidate = nil
                    self.unstableReadings = 0
                }
                guard let current else {
                    self.candidate = nil // Never interpret an AX timeout as a removal.
                    return
                }
                if let groups = self.groups, current != groups, current != self.candidate {
                    self.candidate = current
                    self.unstableReadings = min(3, self.unstableReadings + 1)
                    self.schedule()
                    return
                }
                let changed = self.groups != current
                self.groups = current
                self.candidate = nil
                self.unstableReadings = 0
                if changed && !first { self.onChange() }
            }
        }
    }

    private func bind(_ next: AXObserver?) {
        if let listener { NotificationCenter.default.removeObserver(listener) }
        listener = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = next
        guard let next else { return }
        listener = NotificationCenter.default.addObserver(forName: Self.hint, object: next, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule() }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(next), .commonModes)
    }

    private nonisolated static let hint = Notification.Name("local.tuckbar.menu-host-hint")

    private nonisolated static func connect(_ pid: pid_t) -> AXObserver? {
        var observer: AXObserver?
        let callback: AXObserverCallback = { source, _, _, _ in
            NotificationCenter.default.post(name: BarChanges.hint, object: source)
        }
        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return nil }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.08)
        let names = [kAXCreatedNotification, kAXUIElementDestroyedNotification,
                     kAXLayoutChangedNotification, kAXWindowCreatedNotification]
        for name in names { AXObserverAddNotification(observer, root, name as CFString, nil) }
        return observer
    }

    private nonisolated static func membership(_ pid: pid_t) -> Set<AXUIElement>? {
        func children(_ node: AXUIElement, _ key: String) -> [AXUIElement]? {
            var value: CFTypeRef?
            guard AXUIElementSetMessagingTimeout(node, 0.08) == .success,
                  AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success else { return nil }
            return value as? [AXUIElement]
        }
        guard let windows = children(AXUIElementCreateApplication(pid), kAXWindowsAttribute),
              !windows.isEmpty else { return nil }
        var result = Set<AXUIElement>()
        for window in windows {
            guard let items = children(window, kAXChildrenAttribute) else { return nil }
            result.formUnion(items)
        }
        return result
    }
}
