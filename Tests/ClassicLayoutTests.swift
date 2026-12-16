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
        check(BarMode.select(majorVersion: 28, hostSupported: false) == .mirror, "Host missing, retain access")
        check(probes == 1, "Probe once")
        testRetry(check)
        testRotation(check)
        testOffset(check)
        testTallMenuBar(check)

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
