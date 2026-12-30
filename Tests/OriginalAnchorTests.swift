import ApplicationServices
import Foundation

/// Exercise the production rules and dispatch boundary with inert handles.
/// No AX elements, running apps, system preferences or mouse events are used.
@main
enum OriginalAnchorTests {
    private static let popovers = ["com.cloudflare.1dot1dot1dot1.macos", "com.jlcodes.cockpit-tools"]
    private static let ordinary = "example.reader"
    private static let excluded = ["", "invalid id", "com.apple.menuextra.clock",
                                   "local.tuckbar.MenuDrawer", "com.bjango.istatmenus.status",
                                   "com.surteesstudios.Bartender"]
    private static let press = kAXPressAction, menu = kAXShowMenuAction
    private static var checks = 0

    private static func check(_ condition: Bool, _ message: String, line: UInt = #line) {
        precondition(condition, message, line: line)
        checks += 1
    }

    static func main() {
        testCachedHandle()
        testMissingOwner()
        testIsolation()
        testMembership()
        testIdentityAndActions()
        testGeometry()
        testDispatch()
        print("Original anchor passed \(checks) checks.")
    }

    private static func testCachedHandle() {
        func accepts(_ status: AXError, pid: pid_t = 0, single: Bool = true, supplementary: Bool = false,
                     identifier: String = "tray") -> Bool {
            OriginalAnchor.acceptsCachedHandle(status, pid: pid, expected: 7, singleHosted: single,
                                                supplementary: supplementary, identifier: identifier)
        }
        check(accepts(.success, pid: 7, single: false, supplementary: true, identifier: ""),
              "A valid cached button can still be checked against its owner")
        check(!accepts(.success, pid: 9), "Never disregard a contradictory owner")
        check(accepts(.invalidUIElement),
              "A dead handle for a named single hosted button must allow fresh verification")
        check(!accepts(.invalidUIElement, pid: 9) && !accepts(.invalidUIElement, identifier: "") &&
              !accepts(.invalidUIElement, single: false) &&
              !accepts(.invalidUIElement, supplementary: true),
              "An invalid cached handle cannot establish a unique original by itself")
        for error in [AXError.failure, .cannotComplete, .apiDisabled, .noValue, .attributeUnsupported] {
            check(!accepts(error, pid: 7), "An inconclusive PID read cannot authorize a replacement")
        }
    }

    private static func testMembership() {
        let selected = popovers[0], tucked = popovers[1]
        func state(_ slots: [pid_t: Int]?, hidden: Set<String>? = nil, current: Bool = true) -> OriginalIsolation {
            let owners: [pid_t: String] = [1: selected, 2: tucked, 3: selected, 4: ordinary]
            return .membership(slots: slots, pid: 1, id: selected, hidden: hidden ?? [tucked],
                               currentOwner: current) { owners[$0] }
        }
        check(state([1: 1, 4: 1]) == .eligible, "One target among other visible apps")
        check(state([4: 1]) == .notReady, "An absent target cannot be pressed or establish a new sibling")
        check(state(nil) == .notReady, "Incomplete host data keeps the existing timer with no action")
        check(state([1: 1], current: false) == .unavailable && state(nil, current: false) == .unavailable,
              "Owner loss or replacement ends the reveal even without live host data")
        check(state([1: 2]) == .unavailable, "New sibling requires prompt restoration")
        check(state([1: 1, 2: 1]) == .unavailable && state([2: 1]) == .unavailable,
              "Any other hidden owner requires restoration even if the selected slot vanished")
        check(state([1: 1, 3: 1]) == .unavailable && state([3: 1]) == .unavailable,
              "A second process with the same bundle is a conflict")
        check(state([1: 1], hidden: [selected]) == .unavailable, "Selected icon is still filtered")
        guard state([1: 1, 5: 1]) == .notReady else {
            print("FAIL: an unresolved owner allowed a temporary click before isolation was established")
            exit(1)
        }
        check(state([1: 1, 5: 1, 2: 1]) == .unavailable && state([1: 1, 3: 1, 5: 1]) == .unavailable,
              "A confirmed conflict takes precedence over any unknown owner")
    }

    private struct Extra: OriginalExtra {
        let identifier: String
        let hidden: Bool
    }

    private static func testIsolation() {
        typealias Owner = OriginalOwner<Extra>
        func observed(_ first: [Int], _ latest: [Int]?, hidden: Bool = false,
                      identifier: String = "tray", readable: Bool = true) -> Owner {
            Owner.inspect(first, control: { _ in
                readable ? Extra(identifier: identifier, hidden: hidden) : nil
            }, confirm: { latest })
        }
        func isolate(_ owner: Owner, _ id: String, single: Bool = true, supplementary: Bool = false,
                     native: Bool = false) -> OriginalIsolation {
            owner.isolation(id: id, identifier: "tray", singleHosted: single,
                            supplementary: supplementary, allowMissingOwner: native)
        }
        let empty = observed([], []), hidden = observed([1], [1], hidden: true)
        for owner in [empty, hidden, .missing(.noValue), .missing(.attributeUnsupported)] {
            check(owner.visibleExtra == nil, "A filtered slot cannot authorize an action before it returns")
            for id in popovers {
                check(isolate(owner, id) == .eligible, "Recover a verified filtered slot for \(id)")
            }
            check(isolate(owner, ordinary) == .unavailable, "Do not expand the filtered-slot exception")
            check(isolate(owner, ordinary, native: true) == .eligible, "Native hiding removes the live slot")
            for id in popovers + [ordinary] {
                check(isolate(owner, id, single: false, native: true) == .unavailable,
                      "No single hosted original")
                check(isolate(owner, id, supplementary: true, native: true) == .unavailable,
                      "An extras-only control cannot establish a filtered slot")
            }
        }
        check(observed([1], [1]).visibleExtra?.identifier == "tray", "Reacquire the new visible extra")
        for id in popovers + [ordinary] {
            for root in [true, false] {
                check(isolate(.failure(.cannotComplete, atRoot: root), id) == .notReady,
                      "A timeout permits another read, never immediate reveal")
                for status in [AXError.noValue, .attributeUnsupported] {
                    check(isolate(.failure(status, atRoot: root), id, native: true) ==
                          (root ? .eligible : .unavailable), "A failed child read is never an empty bar")
                }
            }
            check(isolate(observed([1], [1]), id, single: false) == .eligible,
                  "A visible sole extra still supports the ordinary reveal path")
            for invalid: Owner in [
                .invalid, .missing(.failure), .failure(.invalidUIElement), .failure(.apiDisabled, atRoot: true),
                observed([], nil), observed([], [1]), observed([1], []),
                observed([1], [2]), observed([1], nil), observed([1, 2], [1, 2]), observed([1], [1, 2]),
                observed([1], [1], readable: false), observed([1], [1], identifier: "sibling"),
                observed([1], [1], hidden: true, identifier: "sibling")
            ] {
                check(isolate(invalid, id, native: true) == .unavailable,
                      "Reject conflicting, multiple, malformed or changing owner data")
            }
        }
        for id in excluded {
            for owner in [empty, hidden, observed([1], [1])] {
                check(isolate(owner, id, native: true) == .unavailable, "Excluded owner \(id)")
            }
        }
    }

    private static func testMissingOwner() {
        func allows(_ status: AXError, _ id: String, single: Bool = true, supplementary: Bool = false,
                    native: Bool = false) -> Bool {
            OriginalAnchor.allowsMissingOwner(status, id: id, singleHosted: single,
                                              supplementary: supplementary, allowMissingOwner: native)
        }
        for status in [AXError.noValue, .attributeUnsupported] {
            for id in popovers {
                check(allows(status, id), "\(id) can regain a previously verified slot after filtering")
            }
            check(!allows(status, ordinary), "An ordinary filtered owner needs its extras bar")
            check(allows(status, ordinary, native: true), "Native hiding can remove the owner's entire bar")
            for id in popovers + [ordinary] {
                check(!allows(status, id, single: false, native: true), "Unverified or multiple original slots")
                check(!allows(status, id, supplementary: true, native: true), "Supplementary item lacks a host")
            }
            for id in excluded {
                check(!allows(status, id, native: true), "Native hiding cannot authorize \(id)")
            }
        }
        for status in [AXError.success, .failure, .cannotComplete, .invalidUIElement, .apiDisabled,
                       .notImplemented, .illegalArgument, .actionUnsupported] {
            for id in popovers + [ordinary] {
                check(!allows(status, id, native: true), "\(status) cannot establish an absent bar for \(id)")
            }
        }
    }

    private static func testIdentityAndActions() {
        func action(_ id: String, secondary: Bool = false, original: String = "tray", current: String = "tray",
                    retained: Bool = true, single: Bool = true, hostedButton: Bool = true,
                    actions: [String]? = [press, menu], retainedExtra: Bool = false) -> OriginalReadiness {
            OriginalAnchor.action(id: id, secondary: secondary, original: original, current: current,
                                  retained: retained, singleHosted: single, isHostedButton: hostedButton,
                                  actions: actions, retainedExtra: retainedExtra)
        }
        check(OriginalAnchor.compatible("tray", "tray"), "Equal identifiers")
        check(OriginalAnchor.compatible("", "tray") && OriginalAnchor.compatible("tray", ""),
              "One missing identifier can still permit a manual reveal")
        check(!OriginalAnchor.compatible("Tray", "tray"), "Identifiers are case-sensitive")
        for id in excluded {
            check(action(id) == .unavailable && action(id, secondary: true) == .unavailable,
                  "Never activate an excluded owner \(id)")
        }
        for id in popovers + [ordinary] {
            for secondary in [false, true] {
                check(action(id, secondary: secondary, current: "sibling") == .unavailable,
                      "A contradictory identifier overrides a retained handle for \(id)")
                check(action(id, secondary: secondary, original: "") == .manual &&
                      action(id, secondary: secondary, current: "") == .manual,
                      "An identifier on only one reading cannot authorize dispatch for \(id)")
                check(action(id, secondary: secondary, retained: false, single: false) == .manual,
                      "A replacement needs a unique original slot for \(id)")
                check(action(id, secondary: secondary, original: "", current: "", retained: false,
                             single: false) == .manual, "Ambiguous recreated anonymous button for \(id)")
                for names: [String]? in [nil, [], ["AXRaise"]] {
                    check(action(id, secondary: secondary, actions: names) == .manual,
                          "Missing, empty or irrelevant action names cannot authorize dispatch for \(id)")
                }
            }
            check(action(id, secondary: true, actions: [press]) == .manual,
                  "Unsupported secondary gestures must never press \(id)")
            check(action(id, secondary: true, retained: false) == .accessibility(menu),
                  "A verified replacement can show the requested menu for \(id)")
            check(action(id, secondary: true, original: "", current: "", retained: false) == .manual,
                  "No anonymous replacement for a secondary gesture on \(id)")
            check(action(id, secondary: true, original: "", current: "", hostedButton: false,
                         actions: [menu]) == .accessibility(menu), "A retained anonymous extra can show its menu")
        }
        for id in popovers {
            check(action(id, retained: false, single: false, retainedExtra: true) == .primaryClick &&
                  action(id, original: "", current: "", retained: false, single: false, retainedExtra: true) == .primaryClick,
                  "A sole retained owner extra can identify the distinct live host button for \(id)")
            check(action(id, current: "other", retained: false, single: false, retainedExtra: true) == .unavailable,
                  "An unchanged owner extra cannot override a conflicting host identity")
            check(action(id, current: "", retained: false, single: false, retainedExtra: true) == .manual &&
                  action(id, retained: false, single: false, hostedButton: false, retainedExtra: true) == .manual &&
                  action(id, retained: false, single: false, actions: [menu], retainedExtra: true) == .manual &&
                  action(id, secondary: true, retained: false, single: false, retainedExtra: true) == .manual,
                  "Still require an exact live host ID, a primary button and the requested action")
            check(action(id, actions: [press]) == .primaryClick, "Retained primary button for \(id)")
            check(action(id, retained: false) == .primaryClick, "New single button with the same ID for \(id)")
            check(action(id, original: "", current: "", retained: false) == .primaryClick,
                  "A single recreated anonymous popover needs its visible button for \(id)")
            check(action(id, hostedButton: false) == .manual, "Never click an owner extra in place of \(id)'s button")
            check(action(id, actions: [menu]) == .manual, "A menu alone cannot authorize a mouse click for \(id)")
            check(action(id + ".helper") == .accessibility(press), "Do not extend the mouse exception to helpers")
        }
        check(action(ordinary, retained: false) == .accessibility(press), "Fresh unique ordinary button")
        check(action(ordinary, retained: false, single: false, retainedExtra: true) == .manual,
              "A distinct owner extra never authorizes an action on another app's new button")
        check(action(ordinary, original: "", current: "", retained: false) == .manual,
              "Anonymous replacements outside the two exceptions require a manual click")
        check(action(ordinary, original: "", current: "", single: false) == .accessibility(press),
              "An exact ordinary handle survives an absent identifier")
        check(action(ordinary, hostedButton: false, actions: [menu]) == .accessibility(menu),
              "An ordinary menu-only extra can open once")
    }

    private static func testGeometry() {
        // A display can be to the left of or above the primary display.
        let slot = CGRect(x: -105, y: -40, width: 25, height: 24)
        let button = slot.insetBy(dx: 3, dy: 1), extra = slot.insetBy(dx: 1, dy: 2)
        let other = slot.offsetBy(dx: 30, dy: 0)
        let point = OriginalAnchor.center(of: slot, inside: button, extra: extra, usableFrames: [other, slot])
        check(point == CGPoint(x: -92.5, y: -28), "Use the exact center of the verified host on its own display")
        check(OriginalAnchor.confirmsSlot(slot, button: nil), "A hosted manual target can lack button bounds")
        check(OriginalAnchor.confirmsSlot(slot, button: button), "A smaller button confirms the host slot")
        for usable in [[], [other], [slot.offsetBy(dx: 1, dy: 0)]] {
            check(OriginalAnchor.center(of: slot, inside: button, extra: extra, usableFrames: usable) == nil,
                  "A missing, stale or nearby host slot is unsafe")
        }
        let covering = CGRect(x: -100, y: -40, width: 90, height: 24)
        let edge = CGRect(x: -104, y: -40, width: 4, height: 24)
        for bad in [other, covering, edge, .zero, .null, .infinite,
                    CGRect(x: -92, y: -40, width: -15, height: 24),
                    CGRect(x: -105, y: -40, width: 25, height: 0),
                    CGRect(x: CGFloat.nan, y: -40, width: 25, height: 24),
                    CGRect(x: -105, y: -40, width: 25, height: CGFloat.infinity)] {
            check(!OriginalAnchor.confirmsSlot(slot, button: bad),
                  "Do not offer a stale or contradictory manual target")
            check(OriginalAnchor.center(of: slot, inside: bad, extra: extra, usableFrames: [slot]) == nil,
                  "Unsafe hosted button \(bad)")
            check(OriginalAnchor.center(of: slot, inside: button, extra: bad, usableFrames: [slot]) == nil,
                  "Unsafe owner extra \(bad)")
        }
        let overflow = CGFloat(Float.greatestFiniteMagnitude) * 2
        for bad in [CGRect.zero, .infinite, .null, CGRect(x: overflow, y: 0, width: overflow, height: 20),
                    CGRect(x: 0, y: overflow, width: 20, height: overflow),
                    CGRect(x: 50, y: 0, width: -10, height: 20),
                    CGRect(x: 50, y: CGFloat.nan, width: 10, height: 20)] {
            check(!OriginalAnchor.confirmsSlot(bad, button: nil), "Manual frames must have a finite hit point")
            check(OriginalAnchor.center(of: bad, inside: bad, extra: bad, usableFrames: [bad]) == nil,
                  "Even a listed host must have a finite AX hit-test point")
        }
    }

    private enum Event: Equatable {
        case click(CGPoint)
        case action(Int, String)
    }

    private static func testDispatch() {
        typealias Target = OriginalTarget<Int>
        let point = CGPoint(x: 425.5, y: 12)
        let click = Target.primaryClick(point, confirm: { true })
        let primary = Target.accessibility(17, press), secondary = Target.accessibility(23, menu)
        func expect(_ target: Target, proceed: Bool = true, axReply: AXError = .success,
                    clickReply: OriginalOpenResult = .sent, _ result: OriginalOpenResult, _ events: [Event],
                    line: UInt = #line) {
            var recorded = [Event]()
            let actual = target.send(shouldProceed: { proceed }, prepareClick: { location in
                return {
                    recorded.append(.click(location))
                    return clickReply
                }
            }, perform: { handle, action in
                recorded.append(.action(handle, action))
                return axReply
            })
            check(actual == result && recorded == events,
                  "Expected \(result) with \(events), got \(actual) with \(recorded)", line: line)
        }

        check(click.readiness == .primaryClick && primary.readiness == .accessibility(press) &&
              secondary.readiness == .accessibility(menu) && Target.manual.readiness == .manual &&
              Target.unavailable.readiness == .unavailable && Target.notReady.readiness == .unavailable,
              "Dry runs never report a placeholder as actionable")
        for target in [click, primary, secondary, .manual, .unavailable, .notReady] {
            expect(target, proceed: false, .unavailable, [])
        }
        expect(.manual, .manual, [])
        expect(.unavailable, .unavailable, [])
        expect(.notReady, .notReady, [])
        expect(.primaryClick(point, confirm: { false }), .unavailable, [])
        var prepared = false, cancelled = false
        let interrupted = Target.primaryClick(point, confirm: {
            precondition(prepared, "Recheck the foreground after the mouse pair is ready")
            cancelled = true
            return true
        })
        let aborted = interrupted.send(shouldProceed: { !cancelled }, prepareClick: { _ in
            prepared = true
            return { preconditionFailure("A click cancelled during the final hit test must never be posted") }
        }, perform: { _, _ in preconditionFailure("No AX fallback") })
        check(aborted == .unavailable && prepared && cancelled, "Cancellation during the final hit is terminal")
        check(click.send(shouldProceed: { true }, prepareClick: { _ in nil },
                         perform: { _, _ in preconditionFailure("No AX fallback") }) == .manual,
              "An unavailable event pair leaves the original for a manual click")
        expect(click, clickReply: .notReady, .unavailable, [.click(point)])
        for result in [OriginalOpenResult.sent, .manual, .unavailable] {
            expect(click, clickReply: result, result, [.click(point)])
        }
        for (target, event) in [(primary, Event.action(17, press)), (secondary, .action(23, menu))] {
            // A timeout can mean a modal menu is still open. A stale handle
            // or refusal must not result in a second attempt of either kind.
            for reply in [AXError.success, .cannotComplete] {
                expect(target, axReply: reply, .sent, [event])
            }
            for reply in [AXError.actionUnsupported, .notImplemented] {
                expect(target, axReply: reply, .manual, [event])
            }
            for reply in [AXError.invalidUIElement, .failure, .apiDisabled, .illegalArgument, .attributeUnsupported] {
                expect(target, axReply: reply, .unavailable, [event])
            }
        }
    }
}
