import AppKit

/// Stage a replacement before invalidating the active filter so the menu
/// bar never has to be released between two visibility requests.
@MainActor
final class Visibility {
    private enum Change { case apply, reveal, hideAgain }

    private struct Request {
        let handle: TBMenuVisibility
        let change: Change
        let allowlist: Set<String>
        var hidden: Set<String>
        var completion: (Bool) -> Void
    }

    /// Remember the filter from before the click. Only always-visible
    /// meter helpers can join this list during a temporary reveal.
    private struct Baseline {
        let bundle: String
        let allowlist: Set<String>
        let hidden: Set<String>
    }

    private var active: TBMenuVisibility?
    private var activeAllowlist: Set<String>?
    private var pending: Request?
    private var timeout: DispatchWorkItem?
    private var baseline: Baseline?
    private var meterIDs = Set<String>()
    private(set) var hidden: Set<String> = []

    var isFiltering: Bool { active != nil }
    var temporaryBundle: String? { baseline?.bundle }

    private func discardPending() {
        timeout?.cancel()
        timeout = nil
        let previous = pending
        pending = nil
        previous?.handle.invalidate()
    }

    func restore() {
        discardPending()
        baseline = nil
        active?.invalidate()
        active = nil
        activeAllowlist = nil
        hidden = []
    }

    // Workspace enumeration can briefly omit a running helper. Before
    // dropping a requested bundle, corroborate the same launch by PID.
    // A stale bundle lookup or a PID reused by another launch cannot count.
    private static func runningBundles(checking requested: Set<String>) -> Set<String> {
        var running = Set(NSWorkspace.shared.runningApplications.compactMap {
            $0.isTerminated ? nil : $0.bundleIdentifier
        })
        for id in requested.subtracting(running) where !id.isEmpty {
            let matches = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            if matches.contains(where: { app in
                guard !app.isTerminated, app.bundleIdentifier == id, app.processIdentifier > 0,
                      let current = NSRunningApplication(processIdentifier: app.processIdentifier) else { return false }
                return !current.isTerminated && current.bundleIdentifier == id && current.isEqual(app)
            }) {
                running.insert(id)
            }
        }
        return running
    }

    static func runningTargets(_ requested: Set<String>) -> Set<String> {
        requested.intersection(runningBundles(checking: requested))
    }

    // All iStat helpers are exempt, even while relaunching. Remember only
    // their bundle IDs for this session. No owner or button is retained
    // here, and an exemption cannot create an organizer entry or a target.
    func rememberMeters(_ ids: Set<String>) {
        meterIDs.formUnion(ids.filter(BarPolicy.nativeMeter))
    }

    var needsMeterRefresh: Bool {
        guard let allowed = pending?.allowlist ?? activeAllowlist else { return false }
        return !meterIDs.isSubset(of: allowed)
    }

    func apply(_ requested: Set<String>, keeping pins: MenuBarPins, completion: @escaping (Bool) -> Void) {
        baseline = nil
        let ownID = Bundle.main.bundleIdentifier ?? "local.tuckbar.MenuDrawer"
        let running = Self.runningBundles(checking: requested)
        rememberMeters(running)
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
        allowed.formUnion(meterIDs)
        allowed.insert(ProcessInfo.processInfo.processName)
        // The newest caller owns the completion, but repeated identical calls
        // must not restart the host operation or extend the original deadline.
        if pending?.change == .apply, pending?.allowlist == allowed {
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
        stage(.apply, allowed: allowed, hidden: targets, completion: completion)
    }

    func revealTemporarily(_ id: String, completion: @escaping (Bool) -> Void) {
        guard baseline == nil, pending == nil, isFiltering, let allowed = activeAllowlist,
              hidden.contains(id), !allowed.contains(id), MenuBarPins.canPin(id),
              TBMenuVisibility.supported, AXIsProcessTrusted() else {
            completion(false)
            return
        }
        baseline = Baseline(bundle: id, allowlist: allowed, hidden: hidden)
        // Even if this is the last hidden app, keep a live filter. Releasing
        // the host could also expose system items or newly registered apps.
        stage(.reveal, allowed: allowed.union([id]), hidden: hidden.subtracting([id]), completion: completion)
    }

    func endTemporaryReveal(completion: @escaping (Bool) -> Void) {
        guard let baseline else { completion(true); return }
        if pending?.change == .reveal {
            // The original filter is still active.
            discardPending()
            self.baseline = nil
            completion(true)
            return
        }
        if pending?.change == .hideAgain {
            pending?.completion = completion
            return
        }
        guard TBMenuVisibility.supported, AXIsProcessTrusted() else { completion(false); return }
        stage(.hideAgain, allowed: baseline.allowlist, hidden: baseline.hidden, completion: completion)
    }

    private func stage(_ change: Change, allowed: Set<String>, hidden: Set<String>,
                       completion: @escaping (Bool) -> Void) {
        // A meter can launch after the saved filter was created. Its
        // exemption applies to both the reveal and every return attempt.
        let allowed = allowed.union(meterIDs)
        let next = TBMenuVisibility()
        pending = Request(handle: next, change: change, allowlist: allowed, hidden: hidden, completion: completion)
        let expiry = DispatchWorkItem { [weak self, weak next] in
            if let next { self?.finish(next, success: false) }
        }
        timeout = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: expiry)
        next.showOnlyBundles(allowed.sorted()) { [weak self, weak next] error in
            // The Objective-C bridge always delivers this block on the main
            // queue, even if the menu host calls back on another thread.
            MainActor.assumeIsolated {
                if let next { self?.finish(next, success: error == nil && AXIsProcessTrusted()) }
            }
        }
    }

    private func finish(_ next: TBMenuVisibility, success: Bool) {
        guard let request = pending, request.handle === next else { return }
        timeout?.cancel()
        timeout = nil
        pending = nil
        guard success else {
            next.invalidate()
            switch request.change {
            case .apply: restore()
            case .reveal: baseline = nil
            case .hideAgain: break // Keep the restricted filter and baseline for a retry.
            }
            request.completion(false)
            return
        }
        let previous = active
        active = next
        activeAllowlist = request.allowlist
        hidden = request.hidden
        if request.change == .hideAgain { baseline = nil }
        previous?.invalidate()
        request.completion(true)
    }
}
