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

        let press = kAXPressAction, menu = kAXShowMenuAction
        func expect(_ list: (AXError, [String]?)?, secondary: Bool = false, system: Bool = false,
                    primary: AXError = .success, showMenu: AXError = .success,
                    _ result: DirectPressResult, _ actions: [String], _ message: String) {
            var sent = [String]()
            let actual = DirectPressResult.hostedPress(secondary: secondary, system: system, readActions: {
                if system && !secondary { precondition(sent == [press], "System controls try AXPress first") }
                return list
            }, perform: { action in
                sent.append(action)
                return .action(action == press ? primary : showMenu)
            })
            check(actual == result && sent == actions, message)
        }
        expect((.success, []), .unsupported, [], "No advertised action authorizes reveal without a click")
        expect((.success, ["AXRaise"]), .unsupported, [], "Unrelated actions cannot open the button")
        expect((.success, [menu]), .handled, [menu], "A menu-only app must open exactly once")
        expect((.success, [menu]), showMenu: .failure, .refused, [menu], "Ambiguous menu failure")
        expect((.success, [menu]), showMenu: .actionUnsupported, .unsupported, [menu], "Menu refused")
        expect((.success, [menu, press]), .handled, [press], "Prefer the advertised primary action")
        expect((.success, [menu, press]), primary: .actionUnsupported, .handled, [press, menu],
               "Explicit refusal permits the other advertised action")
        expect((.success, [press]), primary: .notImplemented, .unsupported, [press], "No menu fallback")
        expect((.success, [press, menu]), primary: .cannotComplete, .handled, [press], "Modal timeout")
        expect((.success, [press, menu]), primary: .failure, .refused, [press], "Nonspecific refusal")
        expect((.success, [press, menu]), primary: .invalidUIElement, .stale, [press], "Stale dispatch")
        expect((.invalidUIElement, []), .stale, [], "A stale action list cannot authorize a reveal")
        expect(nil, .refused, [], "Cancelled or failed preflight")
        expect((.success, nil), .handled, [press], "Missing names cannot establish refusal")
        for error in [AXError.cannotComplete, .notImplemented, .actionUnsupported, .failure, .apiDisabled] {
            expect((error, []), .handled, [press], "Ignore names returned by a failed read")
        }
        expect((.success, []), system: true, .handled, [press], "Keep system primary behavior")
        expect((.success, [menu]), system: true, primary: .actionUnsupported, .handled, [press, menu],
               "Keep system fallback behavior")
        expect((.success, [press]), secondary: true, .unsupported, [], "Never convert a right click")
        expect((.success, [menu]), secondary: true, .handled, [menu], "Right click opens the menu")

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
            check(MenuAccess.reply(result, ticket: ticket, deadline: deadline, uniqueOriginal: true, now: now) == result,
                  "Preserve a timely reply")
            let unsafe = MenuAccess.reply(result, ticket: ticket, deadline: deadline, uniqueOriginal: false, now: now)
            check(unsafe == (result == .unsupported ? .refused : result),
                  "A replacement or ambiguous original cannot authorize reveal")
            let late = MenuAccess.reply(result, ticket: ticket, deadline: deadline, uniqueOriginal: true, now: deadline)
            check(late == (result == .unsupported ? .refused : result),
                  "The watchdog deadline rules out a delayed fallback")
        }
        ticket.cancel()
        for result in results {
            check(MenuAccess.reply(result, ticket: ticket, deadline: deadline, uniqueOriginal: true, now: now) == nil,
                  "A cancelled press cannot deliver a result")
        }
        print("Direct press passed \(checks) checks.")
    }
}
