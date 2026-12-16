import ApplicationServices
import Foundation

private struct Button: DirectPressTarget, Equatable {
    let pid: pid_t
    let bundleID: String
    let identifier: String
    let handle: Int

    init(_ handle: Int, pid: pid_t = 7, owner: String = "example.app", id: String = "menu") {
        self.handle = handle
        self.pid = pid
        bundleID = owner
        identifier = id
    }

    func sameElement(as other: Button) -> Bool { pid == other.pid && handle == other.handle }
}

/// No Accessibility elements, live processes, or simulated mouse clicks.
@main
enum DirectPressTests {
    static func main() {
        var checks = 0
        func check(_ ok: Bool, _ message: String) {
            precondition(ok, message)
            checks += 1
        }
        let original = Button(1), fresh = Button(2), sibling = Button(3, id: "other")
        let blank = Button(1, id: "")
        check(original.replacement(in: [fresh, sibling]) == fresh, "Unique verified replacement")
        check(original.replacement(in: [original]) == nil, "Never repeat the original handle")
        check(original.replacement(in: [original, fresh]) == nil, "Old and new handles coexist")
        check(original.replacement(in: [fresh, Button(4)]) == nil, "Ambiguous identifier")
        check(original.replacement(in: [Button(2, pid: 8)]) == nil, "Owner restarted")
        check(original.replacement(in: [Button(2, owner: "different.app")]) == nil, "PID recycled")
        check(original.replacement(in: [sibling]) == nil, "Different control at the same position")
        check(blank.replacement(in: [Button(2, id: "")]) == nil, "Empty identifiers cannot match")
        check(original.replacement(in: []) == nil, "Hidden host has no verifiable replacement")
        check(DirectPressResult.secondaryRefusal(.success, actions: [kAXPressAction]) == .unsupported,
              "A primary-only button can silently accept an unsupported secondary request")
        check(DirectPressResult.secondaryRefusal(.success, actions: []) == .unsupported,
              "An empty authoritative list rules out the secondary action")
        check(DirectPressResult.secondaryRefusal(.success, actions: [kAXShowMenuAction, kAXPressAction]) == nil,
              "An available secondary action must run")
        check(DirectPressResult.secondaryRefusal(.success, actions: nil) == nil,
              "A missing list is different from a verified empty list")
        for error in [AXError.notImplemented, .actionUnsupported, .failure, .apiDisabled] {
            check(DirectPressResult.secondaryRefusal(error, actions: []) == nil,
                  "Failure to fetch action names cannot establish a missing action")
        }
        check(DirectPressResult.secondaryRefusal(.cannotComplete, actions: nil) == nil,
              "An unavailable list is not a refusal or a reason to retry the action")
        check(DirectPressResult.secondaryRefusal(.invalidUIElement, actions: nil) == .stale,
              "A stale handle must not be used for secondary dispatch")
        let stale = DirectPressResult.action(.invalidUIElement)
        check(stale.canRefresh(original, uniqueID: true), "Invalid handles may be refreshed")
        check(!stale.canRefresh(original, uniqueID: false), "Original identifier was ambiguous")
        check(!stale.canRefresh(blank, uniqueID: true), "Missing original identifier")
        for error in [AXError.success, .cannotComplete, .failure, .actionUnsupported,
                      .illegalArgument, .apiDisabled, .notImplemented, .attributeUnsupported] {
            let result = DirectPressResult.action(error)
            check(!result.canRefresh(original, uniqueID: true), "Never replay after \(error)")
            check((result == .handled) == (error == .success || error == .cannotComplete),
                  "Only success and ambiguous dispatches count as handled")
            check((result == .unsupported) == (error == .actionUnsupported || error == .notImplemented),
                  "Only explicit action errors establish missing support")
        }

        let ticket = Progress(totalUnitCount: 1)
        let now = DispatchTime.now(), deadline = now + MenuAccess.pressTimeout
        let results: [DirectPressResult] = [.handled, .stale, .refused, .unsupported]
        for result in results {
            check(MenuAccess.reply(result, ticket: ticket, deadline: deadline, now: now) == result,
                  "Preserve a timely reply")
            let late = MenuAccess.reply(result, ticket: ticket, deadline: deadline, now: deadline)
            check(late == (result == .unsupported ? .refused : result),
                  "The watchdog deadline rules out a delayed fallback")
        }
        ticket.cancel()
        for result in results {
            check(MenuAccess.reply(result, ticket: ticket, deadline: deadline, now: now) == nil,
                  "A cancelled press cannot deliver a result")
        }
        print("Direct press passed \(checks) checks.")
    }
}
