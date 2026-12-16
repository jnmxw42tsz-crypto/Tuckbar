import AppKit
import ApplicationServices

struct BarSnapshot {
    var inventory: BarInventory<MenuItemRef>
    var system: [MenuItemRef]
    var clocks: [CGRect]
    var buttons: [CGRect]
}

/// Discovery is serialized. Direct button actions don't read or mutate
/// discovery state and should never wait behind a scan of unrelated apps.
enum MenuAccess {
    private static let queue = DispatchQueue(label: "local.tuckbar.menu-access", qos: .userInitiated)
    private static let clicks = DispatchQueue(label: "local.tuckbar.direct", qos: .userInteractive)
    static let pressTimeout: TimeInterval = 2

    static func pressDirectly(_ item: MenuItemRef, secondary: Bool, ticket: Progress, uniqueID: Bool,
                              completion: @escaping @MainActor (Bool) -> Void) {
        attemptDirectPress(item, secondary: secondary, ticket: ticket, uniqueID: uniqueID) {
            completion($0 == .handled)
        }
    }

    /// A reply can wait on the main queue past cancellation or the watchdog.
    /// Only a timely refusal from the unique original button may reveal it.
    static func reply(_ result: DirectPressResult, ticket: Progress, deadline: DispatchTime,
                      uniqueOriginal: Bool, now: DispatchTime = .now()) -> DirectPressResult? {
        guard !ticket.isCancelled else { return nil }
        return result == .unsupported && (!uniqueOriginal || now >= deadline) ? .refused : result
    }

    static func attemptDirectPress(_ item: MenuItemRef, secondary: Bool, ticket: Progress, uniqueID: Bool,
                                   completion: @escaping @MainActor (DirectPressResult) -> Void) {
        // The main queue's watchdog may itself be delayed. Never send a
        // queued action after its original deadline, even in that case.
        let deadline = DispatchTime.now() + pressTimeout
        let current = { !ticket.isCancelled && DispatchTime.now() < deadline }
        @Sendable func finish(_ result: DirectPressResult, refreshed: Bool = false) {
            DispatchQueue.main.async {
                if let value = reply(result, ticket: ticket, deadline: deadline,
                                     uniqueOriginal: uniqueID && !refreshed) { completion(value) }
            }
        }
        clicks.async {
            guard current() else { finish(.refused); return }
            let first = MenuItems.press(item, secondary: secondary, uniqueID: uniqueID, shouldProceed: current)
            guard item.classic == nil, first.canRefresh(item, uniqueID: uniqueID), current() else {
                finish(first)
                return
            }
            // Only discovery touches the shared host snapshot. The filter
            // stays in place, and a replacement never gets a second retry.
            queue.async {
                guard current(), let replacement = MenuItems.replacement(for: item, shouldProceed: current),
                      current() else { finish(.stale); return }
                clicks.async {
                    guard current() else { finish(.stale); return }
                    let result = MenuItems.press(replacement, secondary: secondary, verifyIdentity: true,
                                                 shouldProceed: current)
                    // The controller still holds the stale original, not the replacement.
                    finish(result, refreshed: true)
                }
            }
        }
    }

    static func read<T>(_ operation: @escaping () -> T, then completion: @escaping @MainActor (T) -> Void) {
        queue.async {
            let value = operation()
            DispatchQueue.main.async { completion(value) }
        }
    }

    static func snapshot() -> BarSnapshot {
        MenuItems.withSnapshot {
            let inventory = inventory()
            let controls = MenuItems.systemExtras()
            return BarSnapshot(inventory: inventory, system: controls,
                               clocks: MenuItems.clockFrames(), buttons: MenuItems.ownButtonFrames())
        }
    }

    static func inventory() -> BarInventory<MenuItemRef> {
        MenuItems.withSnapshot {
            BarInventory(items: MenuItems.scan(), slots: MenuItems.slotCounts(), live: MenuItems.hasLiveBar())
        }
    }
}
