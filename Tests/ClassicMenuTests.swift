import AppKit
import ApplicationServices
import Foundation

/// These handles are local values. This suite never asks for Accessibility
/// permission, inspects other applications, or sends an action.
private struct ClassicFixture: DirectPressTarget, Equatable {
    let handle: Int
    var button: Int { handle }
    var knownButtons = Set<Int>()
    var pid: pid_t = 17
    var bundleID = "example.status"
    var identifier = "primary"

    func sameElement(as other: Self) -> Bool { handle == other.handle && pid == other.pid }
}

@main
enum ClassicMenuTests {
    private static func checkMeterButtons(_ check: (Bool, String) -> Void) {
        // Each handle indexes a simulated AX reply. A nil reply means the
        // child timed out. A foreign handle must never be queried.
        var reads = [Int]()
        func expect(_ replies: [[AnyObject]?]?, _ expected: MeterReading<Int>, _ reason: String,
                    foreign: Int? = nil, handles: [Int]? = nil) {
            reads.removeAll()
            let children = replies.map { (handles ?? Array($0.indices)).map { NSNumber(value: $0) } }
            let result = MenuItems.meterButton(in: children, owned: { child -> Int? in
                guard let index = child as? Int, index != foreign else { return nil }
                return index
            }, fields: { index in
                reads.append(index)
                return replies?[index]
            })
            switch (result, expected) {
            case (.absent, .absent), (.inconclusive, .inconclusive): check(true, reason)
            case let (.found(actual), .found(wanted)): check(actual == wanted, reason)
            default: check(false, reason)
            }
        }

        let role = kAXMenuBarItemRole as NSString, extra = "AXMenuExtra" as NSString
        let visible: [AnyObject] = [role, extra, NSNumber(value: false)]
        let hidden: [AnyObject] = [role, extra, NSNumber(value: true)]
        let unrelated: [AnyObject] = [kAXButtonRole as NSString, extra, NSNull()]
        expect(nil, .inconclusive, "An unreadable bar cannot prove a meter disappeared")
        expect([], .absent, "An explicitly empty extras bar has no meter")
        expect([hidden, unrelated], .absent, "Hidden and unrelated children do not establish a meter")
        expect(Array(repeating: visible, count: 65), .inconclusive, "Reject oversized bars before reading children")
        check(reads.isEmpty, "Do not inspect an oversized bar")
        expect(Array(repeating: hidden, count: 63) + [visible], .found(63), "The last permitted child can be a meter")

        expect([nil, hidden], .inconclusive, "A hidden sibling cannot resolve a timeout")
        expect([hidden], .inconclusive, "Repeated hidden handles cannot prove all meters are absent",
               handles: [0, 0])
        expect([hidden, visible], .found(1), "A verified meter after a duplicate still counts",
               handles: [0, 0, 1])
        expect([visible], .inconclusive, "A child owned by another PID cannot confirm absence", foreign: 0)
        check(reads.isEmpty, "Never read another PID's fields")
        expect([[role, extra]], .inconclusive, "A truncated reply leaves visibility unknown")
        expect([[NSNull(), extra, NSNull()]], .inconclusive, "Missing role is not an unrelated role")
        expect([[role, NSNull(), NSNull()]], .inconclusive, "An unreadable subrole cannot confirm a menu extra")
        expect([[role, "AXUnknown" as NSString, NSNull()]], .absent, "Require the explicit AXMenuExtra subrole")
        expect([[role, extra, "false" as NSString]], .inconclusive, "Reject malformed visibility")
        expect([[role, extra, NSNull()]], .found(0), "A meter needs no identifier, title or optional hidden flag")
        for var error in [AXError.noValue, .attributeUnsupported, .cannotComplete, .invalidUIElement] {
            let value = AXValueCreate(.axError, &error)!
            let reading: MeterReading<Int> = MenuItems.meterButton(
                in: value, owned: { _ in nil }, fields: { _ in nil })
            let inconclusive: Bool
            if case .inconclusive = reading { inconclusive = true } else { inconclusive = false }
            check(inconclusive, "An AX error is not a confirmed empty meter list")
            let optional = error == .noValue || error == .attributeUnsupported
            expect([[role, extra, value]], optional ? .found(0) : .inconclusive,
                   "Distinguish an unsupported visibility field from an interrupted read")
        }

        expect([visible, nil, unrelated], .found(0), "One verified button is sufficient for the locked row")
        check(reads == [0], "Stop before a slow sibling can erase a successful read")
        expect([nil, visible, [role], hidden, visible, nil], .found(4),
               "A verified sibling resolves timeouts, foreign children and malformed replies", foreign: 1)
        check(reads == [0, 2, 3, 4], "Skip foreign handles and stop at the first verified sibling")
    }

    private static func checkSupplementaryButtons(_ check: (Bool, String) -> Void) {
        let visible = NSNumber(value: false), hidden = NSNumber(value: true)
        func read(_ handles: [Int]?, second: AnyObject? = nil, partial: Bool = false,
                  confirming: [Int]? = nil, timeout: Bool = false) -> [Int]? {
            let children = handles?.map { NSNumber(value: $0) }
            return MenuItems.supplementaryButtons(in: children, allowingPartial: partial,
                                                  confirming: { timeout ? nil : (confirming ?? handles)?.map { NSNumber(value: $0) } },
                                                  owned: { $0 as? Int }) { index in
                guard let flag = index == 1 ? visible : second else { return nil }
                return [kAXMenuBarItemRole as NSString, "AXMenuExtra" as NSString, "tray" as NSString, flag]
            }?.map { $0.button }
        }
        check(read([]) == [] && read(nil) == nil, "Only a verified empty list can confirm removal")
        check(read([1]) == [1], "A visible supplementary button survives the recheck")
        check(read([1, 2]) == nil, "A timeout after one valid button invalidates the whole owner")
        check(read([1, 1]) == nil, "Duplicate handles cannot establish a complete group")
        check(read([2], second: hidden) == nil && read([1, 2], second: hidden) == nil,
              "A hidden extra cannot prove a previous group has shrunk")
        check(read([1, 2], second: hidden, partial: true) == [1], "Discovery can skip a deliberately hidden extra")
        // A changing slot can carry an individual AX error even when
        // the other fields and a sibling are available. No partial batch
        // may authorize a bundle-wide hide during launch.
        func discovered(role: AnyObject, subrole: AnyObject, foreign: Bool = false) -> [Int]? {
            let children = [1, 2].map { NSNumber(value: $0) }
            return MenuItems.supplementaryButtons(in: children, allowingPartial: true, confirming: { children },
                                           owned: { child in
                guard let handle = child as? Int, !foreign || handle != 2 else { return nil }
                return handle
            }, fields: { handle in
                [handle == 1 ? kAXMenuBarItemRole as NSString : role,
                 handle == 1 ? "AXMenuExtra" as NSString : subrole, "tray" as NSString, visible]
            })?.map { $0.button }
        }
        let item = kAXMenuBarItemRole as NSString, extra = "AXMenuExtra" as NSString
        var interrupted = AXError.cannotComplete
        let error = AXValueCreate(.axError, &interrupted)!
        check(discovered(role: item, subrole: error) == nil, "An unreadable sibling subrole cannot authorize hiding")
        check(discovered(role: item, subrole: extra, foreign: true) == nil, "A foreign child invalidates the batch")
        check(read([1, 1], partial: true) == nil, "Do not interpret duplicated handles as one button during launch")
        check(discovered(role: item, subrole: extra) == [1, 2], "Both buttons arrive together after the scan settles")
        for partial in [false, true] {
            check(read([1], partial: partial, confirming: [1, 2]) == nil, "A new sibling cancels the batch")
            check(read([1, 2], second: visible, partial: partial, confirming: [2, 1]) == nil,
                  "Do not publish a mixture of two different button orders")
            check(read([], partial: partial, confirming: [1]) == nil && read([], partial: partial, timeout: true) == nil,
                  "An empty list must remain empty to establish absence")
            check(read([1, 2], second: NSNull(), partial: partial) == [1, 2], "The hidden flag is optional")
            for var error in [AXError.attributeUnsupported, .noValue, .cannotComplete, .invalidUIElement] {
                let flag = AXValueCreate(.axError, &error)!
                let optional = error == .attributeUnsupported || error == .noValue
                check(read([1, 2], second: flag, partial: partial) == (optional ? [1, 2] : nil),
                      "An interrupted AXHidden read must reject the owner's entire supplementary batch")
            }
            check(read([1, 2], second: "false" as NSString, partial: partial) == nil, "Malformed hidden flag")
        }
    }

    static func main() {
        var checks = 0
        func check(_ ok: Bool, _ message: String) {
            precondition(ok, message)
            checks += 1
        }

        let first = ClassicMenu.discoveryDeadline(start: 0, limit: 1.5, index: 0)
        let next = ClassicMenu.discoveryDeadline(start: first, limit: 1.5, index: 1)
        check(first > 7 * 0.079 && next - first > 7 * 0.079,
              "Rotating owners get enough time to confirm two slow buttons")
        check(ClassicMenu.discoveryDeadline(start: 0, limit: 1.5, index: 2) == 0.30,
              "Retain room for other applications in every pass")
        check(ClassicMenu.discoveryDeadline(start: 1.4, limit: 1.5, index: 0) == 1.5,
              "A priority read cannot extend the full scan")

        var frame = CGRect(x: -6017.5, y: -1080, width: 39.5, height: 22)
        var position = CGPoint(x: 389, y: 4.5)
        var size = CGSize(width: 23, height: 24)
        let full = AXValueCreate(.cgRect, &frame)!
        let point = AXValueCreate(.cgPoint, &position)!
        let extent = AXValueCreate(.cgSize, &size)!
        let missing = NSNull()
        func rect(_ raw: AnyObject, _ origin: AnyObject, _ dimensions: AnyObject) -> CGRect? {
            ClassicMenu.bounds(frame: raw, position: origin, size: dimensions)
        }
        check(rect(full, missing, missing) == frame, "Preserve offscreen and negative display coordinates")
        check(rect(missing, point, extent) == CGRect(origin: position, size: size),
              "An older extra can supply AXPosition and AXSize alone")
        check(rect(missing, point, missing) == nil, "Never infer an extra's width")
        check(rect(missing, missing, extent) == nil, "Never invent a position")
        check(rect(missing, extent, point) == nil, "Reject malformed AX value types")
        for var bad in [CGRect.zero, CGRect.infinite, CGRect.null,
                        CGRect(x: CGFloat.infinity, y: 0, width: 15, height: 22),
                        CGRect(x: 100, y: 2, width: -1, height: 22),
                        CGRect(x: 100, y: 2, width: 28, height: CGFloat.nan)] {
            let value = AXValueCreate(.cgRect, &bad)!
            check(rect(value, missing, missing) == nil, "Invalid geometry cannot authorize grouping")
            check(rect(value, point, extent) == CGRect(origin: position, size: size),
                  "Use valid position and size after a bad frame")
        }

        check(ClassicMenu.accepts(role: kAXMenuBarItemRole, subrole: "AXMenuExtra"), "Standard extra")
        // Local stand-ins for three distinct children of one owner. The
        // identity check rejects a fourth handle belonging to another app.
        func visible(_ first: AnyObject, _ last: AnyObject) -> Set<Int>? {
            ClassicMenu.visibleChildren(first, last, among: [1, 2, 3]) { object in
                guard let handle = object as? Int, handle != 4 else { return nil }
                return handle
            }
        }
        let shown = [1, 3] as NSArray, empty = NSArray()
        check(visible(shown, [3, 1] as NSArray) == [1, 3], "Visible membership survives reordering")
        check(visible(empty, empty) == [], "Two genuine empty arrays can identify overflow")
        check(visible(shown, [1, 2] as NSArray) == nil, "Changed visible membership is uncertain")
        check(visible(shown, empty) == nil, "A newly empty visible subset requires another reading")
        check(visible(missing, missing) == nil, "Missing visibility is not proof of overflow")
        check(visible(point, point) == nil, "Only actual arrays can describe visible children")
        for invalid in [[1, 1], [1, 4], [1, 5], [1, 2, 3, 4]] {
            let values = invalid as NSArray
            check(visible(values, values) == nil, "Reject duplicate, foreign or unrelated visible handles")
        }
        let malformed = [point, missing] as NSArray
        check(visible(malformed, malformed) == nil, "Malformed entries invalidate the entire subset")
        for var error in [AXError.attributeUnsupported, .noValue, .cannotComplete, .invalidUIElement] {
            let optional = AXValueCreate(.axError, &error)!
            let expected = error == .attributeUnsupported || error == .noValue
            check(ClassicMenu.optionalField(optional, as: String.self) == expected,
                  "Differentiate unsupported metadata from a failed identity read")
            check((ClassicMenu.children(optional)?.isEmpty == true) == (error == .noValue),
                  "An explicitly empty extras bar differs from an interrupted read")
            check(visible(optional, empty) == nil && visible(empty, optional) == nil,
                  "Neither visibility read can turn an AX error into an empty subset")
        }
        check(ClassicMenu.children(NSArray())?.isEmpty == true, "An empty extras bar is complete")
        check(ClassicMenu.children(Array(repeating: point, count: 65) as NSArray) == nil,
              "Bound work for an oversized extras bar")
        check(ClassicMenu.optionalField(NSNull(), as: Bool.self), "Optional fields can be null")
        check(ClassicMenu.optionalField(NSNumber(value: true), as: Bool.self), "Real AX boolean values")
        check(!ClassicMenu.optionalField(point, as: String.self), "Wrong field type cannot authorize a match")
        check(ClassicMenu.accepts(role: kAXMenuBarItemRole, subrole: nil), "Missing optional subrole")
        check(ClassicMenu.accepts(role: kAXButtonRole, subrole: nil), "Native button in the extras bar")
        check(!ClassicMenu.accepts(role: kAXMenuBarItemRole, subrole: "AXCloseButton"), "Unrelated subrole")
        for role in [kAXWindowRole, kAXMenuItemRole, kAXMenuBarRole, kAXGroupRole, kAXApplicationRole] {
            check(!ClassicMenu.accepts(role: role, subrole: "AXMenuExtra"), "A different role cannot be a button")
        }
        func usable(_ id: String, hidden: Bool? = nil, enabled: Bool? = nil) -> Bool {
            ClassicMenu.usable(id: id, role: kAXMenuBarItemRole, subrole: "AXMenuExtra", hidden: hidden, enabled: enabled)
        }
        check(usable("example.app"), "Missing optional hidden and enabled fields")
        check(!usable("example.app", hidden: true), "A deliberately hidden item is not actionable")
        check(!usable("example.app", enabled: false), "A disabled button cannot be grouped")
        // Even a partial read can conclusively rule out a known handle.
        func mayKeep(_ role: String? = nil, subrole: String? = nil,
                     hidden: Bool? = nil, enabled: Bool? = nil) -> Bool {
            ClassicMenu.mayKeep(id: "example.app", role: role, subrole: subrole, hidden: hidden, enabled: enabled)
        }
        check(mayKeep() && !ClassicMenu.accepts(role: nil, subrole: nil),
              "A role timeout may preserve an existing handle but cannot establish a new one")
        check(!mayKeep(kAXWindowRole) && !mayKeep(subrole: "AXCloseButton"),
              "An incompatible role or subrole vetoes a simultaneous identifier timeout")
        check(!mayKeep(hidden: true) && !mayKeep(enabled: false),
              "An unavailable field cannot override a hidden or disabled control")
        for id in ["", "com.apple.controlcenter", "com.apple.systemuiserver", "com.bjango.istatmenus.status",
                   "com.surteesstudios.Bartender", "local.tuckbar.menudrawer"] {
            check(!usable(id), "Protected owners must never be targeted")
        }
        var snapshot = ClassicMenuSnapshot()
        snapshot.rootUnavailable(pid: 23, id: "com.apple.finder", error: .noValue)
        snapshot.rootUnavailable(pid: 30, id: "example.app", error: .attributeUnsupported)
        check(snapshot.complete && snapshot.unanswered.isEmpty, "Ordinary applications may have no extras")
        snapshot.rootUnavailable(pid: 913, id: "example.app", error: .cannotComplete)
        check(snapshot.confirmedOwners == [23, 30], "Only explicit absence survives a later interruption")
        check(snapshot.unanswered == [913], "An unknown owner timeout is available for a window cross-check")
        check(snapshot.complete, "An unresponsive app without evidence of extras is separate")
        snapshot.block(pid: 17, frame: frame)
        check(snapshot.complete && snapshot.completeExceptForUnplacedItems && snapshot.blocked == [frame],
              "A known ungroupable item can still have a complete frame")
        snapshot.unresolved.insert(17)
        check(!snapshot.complete && !snapshot.completeExceptForUnplacedItems,
              "An unresolved owner prevents grouping and confirmation")
        var meters = ClassicMenuSnapshot()
        meters.rootUnavailable(pid: 61, id: "com.bjango.istatmenus.status", error: .cannotComplete)
        check(!meters.complete && !meters.completeExceptForUnplacedItems && meters.unresolved == [61],
              "A timed-out native meter prevents grouping and confirmation")
        checkMeterButtons(check)
        checkSupplementaryButtons(check)

        // Construct a local reference for the test process. No AX read is needed.
        let origin = ClassicMenuOrigin(application: .current, uniqueIdentifier: true)
        check(origin.visibleInExtrasBar == nil, "A direct action lookup has no visibility evidence")
        for value in [true, false] {
            let observed = ClassicMenuOrigin(application: .current, uniqueIdentifier: true, visibleInExtrasBar: value)
            check(observed.visibleInExtrasBar == value, "Keep explicit owner visibility distinct from unknown")
        }
        func button(_ rect: CGRect) -> MenuItemRef {
            .classicButton(AXUIElementCreateApplication(getpid()), origin: origin, id: "example.status",
                           slot: 0, frame: rect, identifier: "primary", detail: "")
        }
        var folded = ClassicMenuSnapshot()
        folded.items = [button(frame)]
        check(folded.complete && folded.completeExceptForUnplacedItems, "Offscreen frames remain valid")
        folded.items = [button(.zero)]
        check(!folded.complete && folded.completeExceptForUnplacedItems && folded.unresolved.isEmpty,
              "An unplaced item may coexist with a separately verified group of visible buttons")
        var stopped = folded
        stopped.interrupted = true
        check(!stopped.complete && !stopped.completeExceptForUnplacedItems,
              "A verified unplaced item cannot excuse an interrupted scan")
        var unplacedBlocker = folded
        unplacedBlocker.block(pid: 22, frame: .zero)
        check(!unplacedBlocker.completeExceptForUnplacedItems && unplacedBlocker.unresolved == [22],
              "A zero rectangle cannot stand in for an unplaced protected item")
        folded.block(pid: getpid(), frame: nil)
        check(!folded.complete && !folded.completeExceptForUnplacedItems && folded.unresolved == [getpid()],
              "A missing blocker frame fails closed even beside an unplaced sibling from the same PID")

        let original = ClassicFixture(handle: 1)
        let fresh = ClassicFixture(handle: 2)
        let other = ClassicFixture(handle: 3, identifier: "secondary")
        func match(_ entries: [ClassicFixture], allowReplacement: Bool = true) -> ClassicFixture? {
            ClassicMenu.match(original, in: entries, canReplace: allowReplacement)
        }
        check(match([other, original], allowReplacement: false) == original, "Preserve a reordered handle")
        check(match([fresh, original]) == original, "An exact handle distinguishes duplicate identifiers")
        check(match([original, original]) == nil, "Repeated handles are not unique")
        check(match([fresh, other]) == fresh, "Replace only by a unique stable identifier")
        var multi = original
        multi.knownButtons = [original.handle, other.handle]
        let renamed = ClassicFixture(handle: other.handle, identifier: original.identifier)
        check(ClassicMenu.match(multi, in: [renamed], canReplace: true) == nil,
              "A surviving sibling that inherited a missing handle's identifier is ambiguous")
        check(ClassicMenu.match(multi, in: [fresh, other], canReplace: true) == fresh,
              "A genuinely new handle may still replace a uniquely identified button")
        check(ClassicMenu.match(multi, in: [renamed, original], canReplace: true) == original,
              "An exact handle still works even after a sibling takes its identifier")
        check(match([fresh], allowReplacement: false) == nil, "An incomplete owner cannot authorize replacement")
        check(match([fresh, ClassicFixture(handle: 4)]) == nil, "Ambiguous identifier")
        check(match([fresh, ClassicFixture(handle: fresh.handle, identifier: "other")]) == nil,
              "A replacement button cannot have two identities in one owner reading")
        check(match([ClassicFixture(handle: 2, pid: 35)]) == nil, "Never switch to a restarted process")
        check(match([ClassicFixture(handle: 1, bundleID: "example.other")]) == nil, "Recycled PID")
        check(match([ClassicFixture(handle: 1, identifier: "changed"), fresh]) == nil,
              "An altered handle cannot redirect a request to its sibling")
        let unnamed = ClassicFixture(handle: 1, identifier: "")
        check(ClassicMenu.match(unnamed, in: [unnamed], canReplace: false) == unnamed,
              "An unlabelled button is still usable by exact identity")
        check(ClassicMenu.match(unnamed, in: [ClassicFixture(handle: 2, identifier: "")], canReplace: true) == nil,
              "Never retarget an unnamed control by ordinal or coordinates")

        let press = kAXPressAction, show = kAXShowMenuAction
        check(ClassicMenu.action(secondary: false, names: [show, press]) == press, "Primary press")
        check(ClassicMenu.action(secondary: false, names: [show]) == show, "Show-only extra, one action")
        check(ClassicMenu.action(secondary: true, names: [press, show]) == show, "Secondary menu")
        check(ClassicMenu.action(secondary: true, names: [press]) == nil, "No silent left-click fallback")
        check(ClassicMenu.action(secondary: false, names: []) == nil, "Do not click a noninteractive extra")
        check(ClassicMenu.action(secondary: false, names: nil) == press, "Absent action list permits one attempt")
        func reading(_ status: AXError, _ names: [String]? = nil) -> ClassicMenu.ActionRead {
            ClassicMenu.actionRead(secondary: false, status: status, names: names)
        }
        check(reading(.cannotComplete, [press]) == .unreadable && reading(.success) == .unreadable,
              "Failed or truncated action lists cannot authorize a press or prove removal")
        check(reading(.success, []) == .unsupported && reading(.success, ["AXRaise"]) == .unsupported,
              "A complete list that omits both supported actions rules out a button")
        check(reading(.invalidUIElement) == .unsupported && reading(.actionUnsupported) == .unsupported,
              "An invalid handle or explicit refusal cannot preserve a usable button")
        check(reading(.success, [show]) == .request(show) && reading(.attributeUnsupported) == .request(press),
              "Keep the show-only fallback and the one-shot path for apps without action-list support")
        check(ClassicMenu.actionRead(secondary: true, status: .success, names: [press]) == .unsupported,
              "An unavailable secondary action must not become a primary press")
        print("Classic menu passed \(checks) checks.")
    }
}
