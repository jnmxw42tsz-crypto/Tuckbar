import ApplicationServices
import Foundation

private struct Button: DirectPressTarget, Equatable {
    let pid: pid_t
    let bundleID: String
    let identifier: String
    let handle: Int
    var button: Int { handle }
    var knownButtons = Set<Int>()
    var originalOwner: Int? = 1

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
        var multi = original
        multi.knownButtons = [original.handle, sibling.handle]
        let renamedSibling = Button(sibling.handle, id: original.identifier)
        guard multi.replacement(in: [renamedSibling]) == nil else {
            print("FAIL: a previous sibling inherited the stale button's action and artwork identity")
            exit(1)
        }
        guard let rebuilt = multi.replacement(in: [fresh, sibling]), rebuilt.handle == fresh.handle,
              rebuilt.replacement(in: [renamedSibling]) == nil else {
            print("FAIL: a verified new handle forgot its predecessor's sibling")
            exit(1)
        }
        check(!rebuilt.knownButtons.contains(original.handle) && rebuilt.replacement(in: [original]) != nil,
              "The original can return without inheriting a sibling's exclusion")
        var relaunched = fresh
        relaunched.originalOwner = 2
        check(multi.replacement(in: [relaunched]) == nil, "A PID and bundle can outlive the old launch")
        var unknown = fresh
        unknown.originalOwner = nil
        check(multi.replacement(in: [unknown]) == nil, "A verified owner must stay verified")
        // A long-lived button can see an unbounded number of short-lived
        // siblings. Once the history fills, a new handle cannot be trusted.
        var longLived = multi
        func refresh(_ button: Button) -> Button {
            let bar = BarInventory(items: [button], slots: [button.pid: 1], live: true)
            return bar.updating([longLived], hidden: []).items.last!
        }
        for handle in 4...200 {
            var update = original
            update.knownButtons = [original.handle, handle]
            longLived = refresh(update)
        }
        guard longLived.replacement(in: [renamedSibling]) == nil else {
            print("FAIL: a long-lived button accepted a retired sibling after repeated refreshes")
            exit(1)
        }
        check(longLived.knownButtons.count <= 65 && longLived.replacement(in: [fresh]) == nil,
              "Bound the history without accepting a forgotten handle")
        check(ClassicMenu.match(longLived, in: [original], canReplace: true) == original,
              "The verified original remains usable after repeated sibling changes")
        let overflow = refresh(fresh)
        check(overflow.handle == fresh.handle && !overflow.knownButtons.contains(original.handle) &&
              overflow.replacement(in: [Button(201)]) == nil, "Rebuilding cannot reset a full history")
        for other in [relaunched, unknown, Button(1, pid: 8), Button(1, owner: "other.app"), Button(1, id: "other")] {
            check(refresh(other) == other, "Do not share history across distinct controls")
        }
        check(original.replacement(in: [original]) == nil, "Never repeat the original handle")
        check(original.replacement(in: [original, fresh]) == nil, "Old and new handles coexist")
        for changed in ["other", ""] {
            let reused = Button(original.handle, id: changed)
            check(original.replacement(in: [fresh, reused]) == nil &&
                  original.replacement(in: [reused, fresh]) == nil,
                  "A changed original handle must not redirect a stale press to its sibling")
        }
        check(original.replacement(in: [fresh, Button(4)]) == nil, "Ambiguous identifier")
        let changed = Button(fresh.handle, id: "other")
        check(original.replacement(in: [fresh, changed]) == nil &&
              original.replacement(in: [changed, fresh]) == nil,
              "A replacement handle with conflicting identities is not a unique button")
        check(original.replacement(in: [Button(2, pid: 8)]) == nil, "Owner restarted")
        check(original.replacement(in: [Button(2, owner: "different.app")]) == nil, "PID recycled")
        check(original.replacement(in: [sibling]) == nil, "Different control at the same position")
        check(blank.replacement(in: [Button(2, id: "")]) == nil, "Empty identifiers cannot match")
        check(original.replacement(in: []) == nil, "Hidden host has no verifiable replacement")

        func matches(_ item: Button, system: Bool = false, fromHit: Bool = false,
                     role: String? = kAXButtonRole, identifier: AnyObject = "menu" as NSString,
                     subrole: String? = nil, enabled: AnyObject = NSNull()) -> Bool {
            DirectPressResult.matches(item, system: system, fromHit: fromHit, role: role,
                                      identifier: identifier, subrole: subrole, enabled: enabled)
        }
        check(matches(original, identifier: " menu\n" as NSString), "Match normalized discovery identity")
        check(matches(blank, identifier: NSNull()), "Retained anonymous control still has no identifier")
        check(!matches(original, identifier: NSNull()) && !matches(blank), "Identity appeared or disappeared")
        check(!matches(original, identifier: "other" as NSString), "Same handle acquired another identifier")
        check(!matches(blank, identifier: NSNumber(value: 7)), "A malformed identifier is never blank")
        for var error in [AXError.cannotComplete, .invalidUIElement, .failure, .attributeUnsupported, .noValue] {
            let raw = AXValueCreate(.axError, &error)!
            let absent = error == .noValue || error == .attributeUnsupported
            check(blank.matchesIdentifier(raw) == absent && matches(blank, identifier: raw) == absent,
                  "A status or action may use a missing identifier only when the read was conclusive")
            check(!original.matchesIdentifier(raw), "A named status button must still provide its identifier")
        }
        check(!matches(original, enabled: NSNumber(value: false)), "A disabled control cannot be pressed")
        check(!matches(original, enabled: "yes" as NSString), "Reject a malformed enabled flag")
        check(!matches(original, role: nil) && !matches(original, role: kAXWindowRole), "Unexpected role")
        check(matches(original, fromHit: true, role: kAXMenuBarItemRole, subrole: "AXMenuExtra"),
              "A hit-tested extra still matches")
        check(!matches(original, fromHit: true, role: kAXMenuBarItemRole) &&
              !matches(original, fromHit: true, subrole: "AXMenuExtra"), "Unexpected extra role or subrole")
        check(matches(original, system: true, role: kAXMenuBarItemRole, identifier: original.bundleID as NSString)
              && !matches(original, system: true, role: kAXMenuBarItemRole),
              "System controls use the full menu extra identifier")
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
        expect((.success, [menu, press]), primary: .actionUnsupported, .unsupported, [press],
               "An explicit refusal can offer only the original, never dispatch a second app action")
        expect((.success, [menu, press]), primary: .notImplemented, .unsupported, [press],
               "An unimplemented primary cannot turn into a second gesture")
        expect((.success, [press]), primary: .notImplemented, .unsupported, [press], "No menu fallback")
        expect((.success, [press, menu]), primary: .cannotComplete, .handled, [press], "Modal timeout")
        expect((.success, [press, menu]), primary: .failure, .refused, [press], "Nonspecific refusal")
        expect((.success, [press, menu]), primary: .invalidUIElement, .refused, [press],
               "Losing an app button during dispatch must not re-press its replacement")
        expect((.success, [menu]), secondary: true, showMenu: .invalidUIElement, .refused, [menu],
               "Losing a secondary button during dispatch is terminal too")
        expect((.invalidUIElement, []), .stale, [], "A stale action list cannot authorize a reveal")
        expect(nil, .refused, [], "Cancelled or failed preflight")
        expect((.success, nil), .handled, [press], "Missing names cannot establish refusal")
        for error in [AXError.cannotComplete, .notImplemented, .actionUnsupported, .failure, .apiDisabled] {
            expect((error, []), .handled, [press], "Ignore names returned by a failed read")
        }
        expect((.success, []), system: true, .handled, [press], "Keep system primary behavior")
        expect((.success, [menu]), system: true, primary: .actionUnsupported, .handled, [press, menu],
               "Keep system fallback behavior")
        expect((.invalidUIElement, nil), system: true, primary: .actionUnsupported, .refused, [press],
               "A stale fallback action list must never retry the original system press")
        var dispatched = [String]()
        let staleFallback = DirectPressResult.hostedPress(secondary: false, system: true, readActions: {
            (.success, [menu])
        }, perform: { action in
            if action == menu { return .stale } // Failed setup before sending AXShowMenu.
            dispatched.append(action)
            return .unsupported
        })
        check(dispatched == [press] && staleFallback == .refused,
              "A stale system menu setup cannot reopen the replacement path")
        expect((.invalidUIElement, nil), secondary: true, system: true, .stale, [],
               "A stale system menu handle before any dispatch remains refreshable")
        expect((.success, [press]), secondary: true, .unsupported, [], "Never convert a right click")
        expect((.success, [menu]), secondary: true, .handled, [menu], "Right click opens the menu")

        let stale = DirectPressResult.stale
        check(stale.canRefresh(original, uniqueID: true), "Invalid handles may be refreshed")
        check(!stale.canRefresh(original, uniqueID: false), "Original identifier was ambiguous")
        check(!stale.canRefresh(blank, uniqueID: true), "Missing original identifier")
        for error in [AXError.success, .cannotComplete, .failure, .actionUnsupported, .invalidUIElement,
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
            let mayReveal = result == .unsupported || result == .stale
            let unsafe = MenuAccess.reply(result, ticket: ticket, deadline: deadline, uniqueOriginal: false, now: now)
            check(unsafe == (mayReveal ? .refused : result),
                  "A replacement or ambiguous original cannot authorize reveal")
            let late = MenuAccess.reply(result, ticket: ticket, deadline: deadline, uniqueOriginal: true, now: deadline)
            check(late == (mayReveal ? .refused : result),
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
