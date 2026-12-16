import AppKit

/// One temporary visibility request is active at a time. Stage its replacement
/// first, so a change in running apps doesn't flash every icon in the bar.
@MainActor
final class Visibility {
    private struct Request {
        let handle: TBMenuVisibility
        let allowlist: Set<String>
        var hidden: Set<String>
        var completion: (Bool) -> Void
    }

    private var active: TBMenuVisibility?
    private var activeAllowlist: Set<String>?
    private var pending: Request?
    private var timeout: DispatchWorkItem?
    private(set) var hidden: Set<String> = []

    var isFiltering: Bool { active != nil }

    private func discardPending() {
        timeout?.cancel()
        timeout = nil
        pending?.handle.invalidate()
        pending = nil
    }

    func restore() {
        discardPending()
        active?.invalidate()
        active = nil
        activeAllowlist = nil
        hidden = []
    }

    func apply(_ requested: Set<String>, keeping pins: MenuBarPins, completion: @escaping (Bool) -> Void) {
        let ownID = Bundle.main.bundleIdentifier ?? "local.tuckbar.MenuDrawer"
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let plan = pins.filter(requested: requested, running: running, ownID: ownID)
        let targets = plan.hidden
        guard !targets.isEmpty else {
            restore()
            completion(true)
            return
        }
        guard TBMenuVisibility.supported, AXIsProcessTrusted() else {
            restore()
            completion(false)
            return
        }
        var allowed = plan.allowed
        allowed.insert(ProcessInfo.processInfo.processName)
        // The newest caller owns the completion, but repeated identical calls
        // must not restart the host operation or extend the original deadline.
        if pending?.allowlist == allowed {
            pending?.hidden = targets
            pending?.completion = completion
            return
        }
        discardPending()
        if active != nil, activeAllowlist == allowed {
            hidden = targets
            completion(true)
            return
        }
        let next = TBMenuVisibility()
        pending = Request(handle: next, allowlist: allowed, hidden: targets, completion: completion)
        let expiry = DispatchWorkItem { [weak self, weak next] in
            guard let self, let next, self.pending?.handle === next, let pending = self.pending else { return }
            self.restore()
            pending.completion(false)
        }
        timeout = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: expiry)
        next.showOnlyBundles(allowed.sorted()) { [weak self, weak next] error in
            // The Objective-C bridge always delivers this block on the main
            // queue, even if the menu host calls back on another thread.
            MainActor.assumeIsolated {
                guard let self, let next, let request = self.pending, request.handle === next else { return }
                self.timeout?.cancel()
                self.timeout = nil
                self.pending = nil
                guard error == nil, AXIsProcessTrusted() else {
                    next.invalidate()
                    self.restore()
                    request.completion(false)
                    return
                }
                let previous = self.active
                self.active = next
                self.activeAllowlist = request.allowlist
                self.hidden = request.hidden
                previous?.invalidate()
                request.completion(true)
            }
        }
    }
}
