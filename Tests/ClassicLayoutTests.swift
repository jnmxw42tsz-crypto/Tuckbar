import Foundation
import CoreGraphics

@main
enum ClassicLayoutTests {
    private static func testRetry(_ check: (Bool, String) -> Void) {
        var retry = ClassicRetry()
        check(retry.permitsAttempt(now: 100), "A new session can try immediately")
        retry.failed(now: 100)
        check(!retry.permitsAttempt(now: 103.99), "Wait four seconds after one failure")
        check(retry.permitsAttempt(now: 104), "First retry at four seconds")
        retry.failed(now: 104)
        check(!retry.permitsAttempt(now: 121.99), "Wait eighteen seconds after two failures")
        check(retry.permitsAttempt(now: 122), "Second retry at eighteen seconds")

        retry.confirm(now: 122)
        retry.confirm(now: 130)
        retry.confirm(now: 136.99)
        var interrupted = retry
        interrupted.failed(now: 137)
        check(!interrupted.permitsAttempt(now: 155), "A short recovery still counts the third failure")
        check(!interrupted.permitsAttempt(now: 100_000), "The retry limit outlasts the cooldown")

        retry.confirm(now: 137)
        retry.failed(now: 138)
        check(!retry.permitsAttempt(now: 141.99), "Recovery still requires the initial cooldown")
        check(retry.permitsAttempt(now: 142), "Fifteen healthy seconds reset the failure count")
        retry.confirm(now: 142)
        retry.failed(now: 143)
        check(!retry.permitsAttempt(now: 147), "A failure interrupts the previous healthy interval")
        check(retry.permitsAttempt(now: 161), "The second cooldown starts at the latest failure")
    }

    private static func testRotation(_ check: (Bool, String) -> Void) {
        var cursor = 7
        let empty = ClassicLayout.rotated([Int](), cursor: &cursor) { _ in true }
        check(empty.isEmpty && cursor == 0, "No owners resets the scan cursor")
        let owners = [1, 2, 3, 4, 5]
        var first = Set<Int>()
        for _ in owners {
            let order = ClassicLayout.rotated(owners, cursor: &cursor) { $0 == 1 || $0 == 3 }
            check(order.sorted() == owners, "A mixed scan visits each owner once")
            check(Set(order[1...2]) == [1, 3], "Reserve one discovery slot before known owners")
            first.insert(order[0])
        }
        check(first == [2, 4, 5] && cursor == 0, "Every new owner leads a scan within one cycle")
        cursor = 3
        check(ClassicLayout.rotated(owners, cursor: &cursor) { _ in true } == [4, 5, 1, 2, 3],
              "Rotate even when every owner is known")
        check(ClassicLayout.rotated([6, 7, 8], cursor: &cursor) { _ in false } == [7, 8, 6],
              "Wrap a stale cursor after applications quit")
        check(cursor == 2, "Advance relative to the shorter list")
        check(ClassicLayout.rotated([9], cursor: &cursor) { _ in true } == [9] && cursor == 0,
              "A single remaining owner resets the cursor")
    }

    private static func testOffset(_ check: (Bool, String) -> Void) {
        let screen = CGRect(x: -1512, y: -982, width: 1512, height: 982)
        let line = CGRect(x: -414, y: -979, width: 14, height: 24)
        func offset(_ divider: CGRect) -> Int? { ClassicLayout.offset(screen: screen, divider: divider) }
        check(offset(line) == 400, "Manual placement uses the display's right edge")
        check(offset(line.offsetBy(dx: -0.5, dy: 0)) == 401, "Round fractional points once")
        check(offset(line.offsetBy(dx: 400, dy: 0)) == 1, "A flush divider saves a positive offset")
        check(offset(line.offsetBy(dx: 401, dy: 0)) == nil, "Divider protrudes on the right")
        check(offset(line.offsetBy(dx: -1099, dy: 0)) == nil, "Divider protrudes on the left")
        check(offset(line.offsetBy(dx: 0, dy: 982)) == nil, "Same x on a different display")
        check(offset(line.offsetBy(dx: 0, dy: -10)) == nil, "Divider above the menu strip")
        for width: CGFloat in [0, -14, 76, .infinity, .nan] {
            check(offset(CGRect(x: line.minX, y: line.minY, width: width, height: 24)) == nil,
                  "Reject invalid or expanded divider width \(width)")
        }
        for height: CGFloat in [0, -24, 65, .infinity, .nan] {
            check(offset(CGRect(x: line.minX, y: line.minY, width: 14, height: height)) == nil,
                  "Reject invalid divider height \(height)")
        }
        func position(_ tray: CGRect) -> Int? { ClassicLayout.position(before: tray, on: screen) }
        let tray = CGRect(x: -244, y: -982, width: 34, height: 37)
        check(position(tray) == 245, "Place the divider one point before the tray")
        check(position(tray.offsetBy(dx: -0.5, dy: 0)) == 246, "Round outward before a fractional tray")
        check(position(tray.offsetBy(dx: 0, dy: 982)) == nil, "Ignore a tray on a stacked display")
        check(position(tray.offsetBy(dx: 211, dy: 0)) == nil, "Ignore a partially offscreen tray")
        for value: CGFloat in [.nan, .infinity, -.infinity] {
            let badX = CGRect(x: value, y: line.minY, width: 14, height: 24)
            let badY = CGRect(x: line.minX, y: value, width: 14, height: 24)
            check(offset(badX) == nil && offset(badY) == nil, "Reject non-finite divider coordinates")
            check(position(badX) == nil && position(badY) == nil, "Leave an unplaced tray to AppKit")
        }
        let wide = CGRect(x: 0, y: 0, width: 12_000, height: 900)
        let far = CGRect(x: 1986, y: 0, width: 14, height: 24)
        check(ClassicLayout.offset(screen: wide, divider: far) == nil, "Reject a distance of 10,000 points")
        for invalid: CGRect in [.zero, .null, .infinite, CGRect(x: -1512, y: -982, width: 1512, height: 0)] {
            check(ClassicLayout.offset(screen: invalid, divider: line) == nil, "Missing display geometry")
            check(ClassicLayout.position(before: tray, on: invalid) == nil, "Missing tray display geometry")
        }
    }

    private static func testTallMenuBar(_ check: (Bool, String) -> Void) {
        // Synthetic Tahoe layout. Buttons are inset within 37-point status windows.
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        func slot(_ x: CGFloat, _ width: CGFloat = 34) -> CGRect {
            CGRect(x: x, y: 0, width: width, height: 37)
        }
        func button(_ window: CGRect) -> CGRect { window.insetBy(dx: 5, dy: 6.5) }
        let first = slot(1020), second = slot(1058), line = slot(1104, 14)
        let meter = slot(1128, 90), right = slot(1224), tray = slot(1268), clock = slot(1367, 145)
        let suffix = [meter, right, tray, clock]
        let prefix = [first, second]
        func layout(_ windows: [CGRect]) -> ClassicLayout {
            ClassicLayout(screen: screen, tray: button(tray), items: [right, first, second].map(button),
                          protected: [meter, clock].map(button), windows: windows)
        }
        let open = layout(prefix + suffix)
        check(open.preferredPosition == 385, "Use the meter window's full left margin")
        let narrow = layout(prefix + [line] + suffix)
        check(narrow.foldable(before: line) == [1, 2], "Keep owner indices in discovery order")
        check(narrow.visibleProtectedCount == 2, "Both inset protected buttons are visible")
        check(narrow.rightSlotCount(after: line.maxX) == 4, "Count all occupied slots after the divider")
        let spacer = slot(line.maxX - 3024, 3024)
        let folded = layout([spacer] + suffix)
        check(folded.confirmsFold(rightEdge: line.maxX), "Verify expansion on a tall menu bar")
        check(folded.isOnRight(button(right), of: line.maxX), "The right-hand owner remains accessible")
        check(!folded.isOnRight(button(first), of: line.maxX), "A stale left button is not visible")
        let missingMeter = layout([spacer, right, tray, clock])
        check(missingMeter.visibleProtectedCount < narrow.visibleProtectedCount,
              "A cached button cannot stand in for a missing protected window")
        check(missingMeter.rightSlotCount(after: line.maxX) < narrow.rightSlotCount(after: line.maxX),
              "A lost right-hand window reduces the verified slot count")
    }

    private static func testLayeredMenuBar(_ check: (Bool, String) -> Void) {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        func rect(_ x: CGFloat, _ width: CGFloat = 32) -> CGRect {
            CGRect(x: x, y: 0, width: width, height: 37)
        }
        let a = rect(910), b = rect(972, 60), line = rect(1050, 14)
        let pin = rect(1090, 74), right = rect(1190), tray = rect(1260, 22), clock = rect(1367, 145)
        let prefix = [a, b], suffix = [pin, right, tray, clock]
        let bar = rect(0, screen.width), narrow = prefix + [line] + suffix
        func layout(_ windows: [CGRect], items: [CGRect]? = nil, protected: [CGRect]? = nil,
                    anchor: CGRect? = nil) -> ClassicLayout {
            ClassicLayout(screen: screen, tray: anchor ?? tray, items: items ?? [a, b, right],
                          protected: protected ?? [pin], windows: windows)
        }
        let parked: [CGRect] = [.zero, rect(-200), rect(1512), rect(965).offsetBy(dx: 0, dy: 90)]
        let mixed = parked + [a, b, right]
        let mixedLayout = layout(narrow, items: mixed + [rect(1300)])
        let side = CGRect(x: -1920, y: -170, width: 1920, height: 1080)
        let elsewhere = CGRect(x: -500, y: -166, width: 28, height: 24)
        let screens = ClassicLayout(screen: screen, tray: tray, items: [elsewhere, .zero, rect(-4000)],
                                    protected: [], windows: [elsewhere, tray], otherScreens: [side])
        check(screens.parkedIndices == [1, 2] && !screens.canPresentUnplaced(),
              "An occupied second menu bar rules out guessing that a frameless item is parked")
        check(screens.onAnotherScreen(elsewhere) && !screens.onAnotherScreen(rect(-4000)),
              "Distinguish global display coordinates from offscreen parking")
        check(!layout(narrow).canPresentUnplaced(excluding: line),
              "An unknown slot to the right of the tray can belong to a frameless app")
        check(layout(narrow, protected: [pin, clock]).canPresentUnplaced(excluding: line),
              "The confirmed slim divider and known owners account for every slot")
        check(!layout(narrow, protected: [pin, clock]).canPresentUnplaced(),
              "A newly seen window is not automatically our divider")
        check(!layout(narrow + [rect(1168, 18)], protected: [pin, clock]).canPresentUnplaced(excluding: line),
              "A known first owner does not explain an unidentified slot farther right")
        check(!layout(narrow, items: [a, b, right, right], protected: [pin, clock]).canPresentUnplaced(excluding: line),
              "An ambiguous backing window cannot prove overflow")
        check(mixedLayout.parkedIndices == [0, 1, 2, 3],
              "A missed on-screen slot cannot be called parked")
        check(mixedLayout.visibleIndices == [4, 5, 6],
              "Return only uniquely corroborated items, preserving discovery order")
        let shortTray = CGRect(x: tray.minX, y: 0, width: tray.width, height: 22)
        let lower = CGRect(x: 840, y: 25, width: 22, height: 12)
        let otherRow = layout([lower, shortTray], items: [lower], protected: [], anchor: shortTray)
        check(otherRow.parkedIndices == [0] && otherRow.visibleIndices.isEmpty,
              "A separate row below the actual tray is not a visible menu-bar slot")
        check(layout(narrow, items: [a, a, b, right]).visibleIndices == [2, 3],
              "Two AX owners at one slot cannot both be visible")
        check(layout(prefix + suffix, items: mixed).preferredPosition == 423,
              "Parked owner buttons do not veto placement for other verified buttons")
        check(layout(narrow, items: mixed).foldable(before: line) == [4, 5],
              "Only verified, currently visible items form the left group")
        check(layout(narrow, items: [rect(825), a, b, right]).foldable(before: line) == [1, 2],
              "An AX-only frame cannot qualify an item as visibly folded")
        check(layout(narrow + [a, line, tray, right, pin]).foldable(before: line) == [0, 1],
              "Exact duplicates represent one physical slot")
        check(layout(narrow + [bar]).foldable(before: line) == [0, 1],
              "Individually identifiable controls distinguish a display-wide background")
        check(layout([bar, tray, line], protected: []).foldable(before: line).isEmpty,
              "A host background cannot supply missing app slots")
        check(layout(narrow + [rect(0, screen.width - 1)]).foldable(before: line).isEmpty,
              "A nearly full-width window is still an unknown")
        check(layout(narrow + [a.offsetBy(dx: 1, dy: 0)]).foldable(before: line).isEmpty,
              "Never merge two different overlapping windows")
        check(layout(narrow, items: [a, b, right, line]).foldable(before: line).isEmpty,
              "A stale app at the proposed separator is ambiguous")
        check(layout(narrow.filter { $0 != pin }).foldable(before: line).isEmpty,
              "A protected frame alone cannot prove that its slot is present")
        check(layout(narrow, protected: [.zero]).foldable(before: line).isEmpty,
              "An unplaced protected control still vetoes expansion")
        check(layout(narrow, protected: [pin, pin]).foldable(before: line).isEmpty,
              "Two protected controls cannot share a single witness")
        check(layout(narrow, protected: [pin.offsetBy(dx: 0, dy: 90)]).preferredPosition == nil,
              "An off-row protected control has no safe automatic position")
        check(layout(narrow, items: [a, b, right, rect(850)]).visibleIndices == [0, 1, 2],
              "AX alone does not establish visibility")
        for pad: CGFloat in [16, 18, 20] {
            for padded in [rect(a.minX, a.width + pad), rect(a.minX - pad, a.width + pad)] {
                let windows = [padded] + narrow.dropFirst()
                check(layout(windows).foldable(before: line) == [0, 1],
                      "A unique AX button may share either edge of its padded window")
            }
        }
        check(layout([rect(a.minX, a.width + 21)] + narrow.dropFirst()).foldable(before: line).isEmpty,
              "An excessively wide window is not evidence for a smaller button")
        check(layout(narrow, items: [a.offsetBy(dx: 6, dy: 0), b, right]).foldable(before: line).isEmpty,
              "An equal-width displacement is not one-sided padding")
        let paddedTray = rect(tray.minX, tray.width + 20)
        let paddedLine = rect(line.minX, line.width + 20)
        let paddedMeter = rect(pin.minX, pin.width + 20)
        let padded = layout(prefix + [paddedLine, paddedMeter, right, paddedTray, clock])
        check(padded.foldable(before: line) == [0, 1] && padded.rightSlots(after: line.maxX) ==
              [paddedMeter, right, paddedTray, clock], "Padded controls and the divider retain distinct slots")

        let edge = line.maxX, wide = rect(edge - 3024, 3024)
        let witnesses = layout(narrow + [clock, right, line]).rightSlots(after: edge)
        check(witnesses == suffix, "Record one physical witness per right slot and omit the separator")
        func verified(_ windows: [CGRect], divider: CGRect? = nil, targets: [CGRect]? = nil) -> Bool {
            layout(windows).confirmsFold(rightEdge: edge, expandedDivider: divider ?? wide,
                                        previouslyVisible: targets ?? prefix)
        }
        check(verified(suffix) && !layout(suffix).confirmsFold(rightEdge: edge),
              "A missing spacer needs both real expansion and the lost group")
        check(verified([rect(850, edge - 850)] + suffix), "A clamped spacer covers both previous targets")
        check(verified([rect(0, edge + 8)] + suffix), "Allow right-side CG spacer padding")
        check(!verified([rect(950, edge - 950)] + suffix), "A clamped spacer may not strand a target")
        check(!verified(suffix, divider: line), "A slim AppKit divider is not an expansion")
        check(!verified(suffix, divider: wide.offsetBy(dx: 150, dy: 0)), "A displaced edge is not an expansion")
        check(!verified(suffix, targets: []), "No missing group means no proof of expansion")
        check(!verified(suffix, targets: [rect(1310)]), "An unmatched right-hand frame is not a lost target")
        check(!verified(suffix + [a]), "A previous target is still present")
        check(!verified(suffix + [rect(840)]), "An unrecognized left slot remains")
        check(!verified(suffix.filter { $0 != pin }), "The protected meter is missing")
        check(!verified(suffix.filter { $0 != tray }), "The tray is missing")
        check(!verified(suffix + [line]), "An unchanged slim divider is still reported")
        let systemOnly = layout([bar, tray, clock], items: [.zero, .zero], protected: [])
        check(systemOnly.confirmsFold(rightEdge: edge, expandedDivider: wide, previouslyVisible: prefix) &&
              systemOnly.preservesRightSlots([tray, clock], from: edge, after: edge),
              "A background may remain beside the tray and a separately verified system suffix")
        check(!layout([bar, tray], items: [.zero], protected: []).confirmsFold(
            rightEdge: edge, expandedDivider: wide, previouslyVisible: prefix),
              "A tray alone does not establish that a full-width rectangle is a background")
        check(layout(suffix + [right]).preservesRightSlots(witnesses, from: edge, after: edge),
              "A duplicate does not disrupt a preserved suffix")
        check(!layout([pin, right, tray, right]).preservesRightSlots(witnesses, from: edge, after: edge),
              "A duplicate cannot replace a missing system control")
        check(!layout([pin, right, tray, rect(1320)]).preservesRightSlots(witnesses, from: edge, after: edge),
              "A new unrelated slot cannot compensate for a missing clock")
        check(!layout(suffix + [clock.offsetBy(dx: -5, dy: 0)])
              .preservesRightSlots(witnesses, from: edge, after: edge),
              "A second overlapping window makes a right-hand witness ambiguous")

        let shift: CGFloat = -34, enlarged = rect(tray.minX + shift, 56)
        let newPin = pin.offsetBy(dx: shift, dy: 0), newRight = right.offsetBy(dx: shift, dy: 0)
        let moved = [newPin, newRight, enlarged, clock]
        let badged = layout(moved, items: [.zero, .zero, newRight], protected: [newPin], anchor: enlarged)
        check(badged.preservesRightSlots(witnesses, from: edge, after: edge + shift),
              "An unread badge widens the tray leftward without moving the clock")
        check(layout(suffix).preservesRightSlots(moved, from: edge + shift, after: edge),
              "Clearing the unread badge restores the prior positions")
        check(!layout([newPin, newRight, enlarged, clock.offsetBy(dx: shift, dy: 0)],
                      items: [newRight], protected: [newPin], anchor: enlarged)
              .preservesRightSlots(witnesses, from: edge, after: edge + shift),
              "Growing the tray cannot explain moving a control to its right")
    }

    static func main() {
        var count = 0
        func check(_ condition: Bool, _ reason: String) {
            precondition(condition, reason)
            count += 1
        }
        var probes = 0
        func host() -> Bool { probes += 1; return true }
        check(BarMode.select(majorVersion: 11, hostSupported: host()) == .unavailable, "Deployment floor")
        for version in 12...26 {
            check(BarMode.select(majorVersion: version, hostSupported: host()) == .classic, "No host on older OS")
        }
        check(probes == 0, "Never load the private framework on the legacy path")
        check(BarMode.select(majorVersion: 27, hostSupported: host()) == .hosted, "Use the verified host")
        check(BarMode.select(majorVersion: 27, hostSupported: false) == .mirror,
              "A missing host on macOS 27 must not prevent startup")
        check(BarMode.select(majorVersion: 28, hostSupported: false) == .mirror, "Host missing, retain access")
        check(BarMode.select(majorVersion: 28, hostSupported: host()) == .mirror,
              "Do not load an unverified host on a newer system")
        check(BarMode.select(majorVersion: 29, hostSupported: host()) == .mirror,
              "Future major versions must also skip private host discovery")
        check(probes == 1, "Probe once only for the verified host version")
        testRetry(check)
        testRotation(check)
        testOffset(check)
        testTallMenuBar(check)
        testLayeredMenuBar(check)

        for x: CGFloat in [0, -1728, 2560] {
            for y: CGFloat in [0, -1080, 720] {
                let display = CGRect(x: x, y: y, width: 1440, height: 900)
                func rect(_ left: CGFloat, _ length: CGFloat = 22) -> CGRect {
                    CGRect(x: x + left, y: y + 3, width: length, height: 24)
                }
                let a = rect(980), b = rect(1010), c = rect(1090), tray = rect(1250)
                let meter = rect(1120, 90), clock = rect(1350, 90), line = rect(1050, 14)
                let standard = [a, b, line, c, meter, tray, clock]
                func layout(_ windows: [CGRect], _ protected: [CGRect] = [],
                            _ items: [CGRect]? = nil, _ trigger: CGRect? = nil) -> ClassicLayout {
                    ClassicLayout(screen: display, tray: trigger ?? tray, items: items ?? [a,b,c],
                                  protected: protected, windows: windows)
                }
                let open = layout([a,b,c,meter,tray,clock], [meter,clock])
                check(open.preferredPosition == 321, "Place the divider to the left of the live meter")
                check(layout([a,b,c,tray,clock]).preferredPosition == 191, "Tray is always protected")
                check(layout([a,b,c,meter,tray,clock], [b,meter,clock], [a,c]).preferredPosition == 431,
                      "Automatic position honors a pin inside the row")
                check(layout([a,b,c,meter,tray,clock], [a], [b,c]).preferredPosition == nil,
                      "No place left of the first protected slot")
                check(layout([a,b,c,meter,tray,clock]).preferredPosition == 321,
                      "Unidentified status windows remain untouched")
                let actual = layout(standard, [meter, clock])
                check(actual.foldable(before: line) == [0,1], "Only a contiguous group may collapse")
                check(layout(standard, [c,meter], [a,b]).foldable(before: line) == [0,1], "Protected suffix")
                check(layout(standard, [b,meter], [a,c]).foldable(before: line).isEmpty, "Interleaved pin")
                check(layout(standard, [a,meter], [b,c]).foldable(before: line).isEmpty, "Interleaved meter")
                check(layout(standard + [rect(950)]).foldable(before: line).isEmpty, "Unknown icon")
                check(layout(standard + [rect(940,80)]).foldable(before: line).isEmpty, "Ambiguous overlap")
                check(layout(standard + [rect(1030,100)]).foldable(before: line).isEmpty, "Crossing from the right")
                check(layout(standard, [], [a,a,b,c]).foldable(before: line).isEmpty, "Ambiguous owners")
                check(layout(standard, [], [a,.zero,c]).foldable(before: line).isEmpty, "Missing geometry")
                check(layout([]).foldable(before: line).isEmpty, "No window metadata")
                check(layout([a,b,line,c,meter,clock]).foldable(before: line).isEmpty, "Missing tray")
                check(layout([a,b,c,meter,tray,clock]).foldable(before: line).isEmpty, "Missing divider")
                check(actual.foldable(before: .zero).isEmpty, "Invalid divider")
                check(actual.foldable(before: tray).isEmpty, "Divider and tray must be separate")
                check(actual.foldable(before: clock).isEmpty, "Never hide the tray")
                check(layout(standard, [], [a,b,c], rect(-1200)).preferredPosition == nil, "Parked tray")
                check(layout(standard + [rect(940).offsetBy(dx:0, dy: 100)]).foldable(before: line) == [0,1],
                      "Only the status strip is relevant")
                let spaced = standard.map { $0.insetBy(dx: -3, dy: -2) }
                check(layout(spaced).foldable(before: line) == [0,1], "Allow small status-window margins")
                let expanded = rect(-2100, 3164)
                let hidden = layout([expanded,c,meter,tray,clock], [meter,clock],
                                    [rect(-2200),rect(-2150),c])
                check(hidden.confirmsFold(rightEdge: line.maxX), "Verify the expanded divider")
                check(!actual.confirmsFold(rightEdge: line.maxX), "Request without expansion is not success")
                check(!hidden.confirmsFold(rightEdge: tray.maxX), "Wrong edge")
                check(!layout([expanded, c,meter,tray,clock], [rect(-2150),clock])
                       .confirmsFold(rightEdge: line.maxX), "Meter or pin pushed offscreen")
                check(!layout([expanded, c,meter,clock]).confirmsFold(rightEdge: line.maxX), "Tray lost")
                check(!layout([expanded, rect(990),c,meter,tray,clock]).confirmsFold(rightEdge: line.maxX),
                      "Unknown visible item inside the spacer")
            }
        }
        check(ClassicLayout.length(for: [1280, 3840]) == 7680, "Cover the widest screen")
        check(ClassicLayout.length(for: [9000]) == 10_000, "Bound the spacer")
        check(ClassicLayout.length(for: []) == nil, "No screens")
        check(ClassicLayout.length(for: [0, .nan]) == nil, "No valid screens")
        print("\(count) compatibility and classic layout checks passed")
    }
}
