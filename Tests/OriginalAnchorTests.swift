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
        testMissingOwner()
        testIdentityAndActions()
        testGeometry()
        testDispatch()
        print("Original anchor passed \(checks) checks.")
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
                    actions: [String]? = [press, menu]) -> OriginalReadiness {
            OriginalAnchor.action(id: id, secondary: secondary, original: original, current: current,
                                  retained: retained, singleHosted: single, isHostedButton: hostedButton,
                                  actions: actions)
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
            check(action(id, actions: [press]) == .primaryClick, "Retained primary button for \(id)")
            check(action(id, retained: false) == .primaryClick, "New single button with the same ID for \(id)")
            check(action(id, original: "", current: "", retained: false) == .primaryClick,
                  "A single recreated anonymous popover needs its visible button for \(id)")
            check(action(id, hostedButton: false) == .manual, "Never click an owner extra in place of \(id)'s button")
            check(action(id, actions: [menu]) == .manual, "A menu alone cannot authorize a mouse click for \(id)")
            check(action(id + ".helper") == .accessibility(press), "Do not extend the mouse exception to helpers")
        }
        check(action(ordinary, retained: false) == .accessibility(press), "Fresh unique ordinary button")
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
            check(OriginalAnchor.center(of: slot, inside: bad, extra: extra, usableFrames: [slot]) == nil,
                  "Unsafe hosted button \(bad)")
            check(OriginalAnchor.center(of: slot, inside: button, extra: bad, usableFrames: [slot]) == nil,
                  "Unsafe owner extra \(bad)")
        }
        let overflow = CGFloat(Float.greatestFiniteMagnitude) * 2
        for bad in [CGRect.zero, .infinite, .null, CGRect(x: overflow, y: 0, width: overflow, height: 20),
                    CGRect(x: 0, y: overflow, width: 20, height: overflow)] {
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
        let click = Target.primaryClick(point)
        let primary = Target.accessibility(17, press), secondary = Target.accessibility(23, menu)
        func expect(_ target: Target, proceed: Bool = true, axReply: AXError = .success,
                    clickReply: OriginalOpenResult = .sent, _ result: OriginalOpenResult, _ events: [Event],
                    line: UInt = #line) {
            var recorded = [Event]()
            let actual = target.send(shouldProceed: { proceed }, click: { location in
                recorded.append(.click(location))
                return clickReply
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
