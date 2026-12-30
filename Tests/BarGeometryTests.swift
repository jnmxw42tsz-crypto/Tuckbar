import AppKit

@main
enum BarGeometryTests {
    static func main() {
        var checks = 0
        func expect(_ actual: CGRect, _ expected: CGRect, _ scenario: String) {
            precondition(actual == expected, "\(scenario): expected \(expected), got \(actual)")
            checks += 1
        }

        let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let original = CGRect(x: 1080, y: 1, width: 24, height: 24)
        let shiftedIcon = original.offsetBy(dx: -30, dy: 0)
        let replica = original.offsetBy(dx: -1600, dy: -900)
        func click(_ point: CGPoint, _ frames: [CGRect], _ result: BarLayout.TemporaryClick) {
            precondition(BarLayout.temporaryClick(at: point, frames: frames) == result)
            checks += 1
        }
        let movedClick = CGPoint(x: shiftedIcon.midX, y: shiftedIcon.midY)
        click(movedClick, [original], .sameRow)
        click(movedClick, [shiftedIcon], .onIcon)
        click(CGPoint(x: 1078, y: 2), [original], .onIcon)
        click(CGPoint(x: 1082, y: 62), [original], .outside)
        click(CGPoint(x: replica.midX, y: replica.midY), [original, replica], .onIcon)
        click(CGPoint(x: replica.minX - 12, y: replica.midY), [original, replica], .sameRow)
        click(.zero, [.zero, .null, .infinite], .outside)
        click(CGPoint(x: CGFloat.nan, y: 9), [original], .outside)
        let upper = CGRect(x: -469, y: 982, width: 2560, height: 1440)
        func convert(_ rect: CGRect) -> CGRect {
            BarLayout.appKitRect(rect, primaryTop: main.maxY)
        }
        let laptop = convert(CGRect(x: 1268, y: 0, width: 34, height: 37))
        let external = convert(CGRect(x: 1800, y: -1440, width: 34, height: 24))
        let clock = convert(CGRect(x: 1946, y: -1440, width: 145, height: 24))
        expect(laptop, CGRect(x: 1268, y: 945, width: 34, height: 37), "primary AX button")
        expect(external, CGRect(x: 1800, y: 2398, width: 34, height: 24), "upper AX button")
        expect(clock, CGRect(x: 1946, y: 2398, width: 145, height: 24), "upper AX clock")

        func anchor(_ x: CGFloat, _ y: CGFloat, on screen: CGRect, _ frames: [CGRect]) -> CGRect {
            BarLayout.barAnchor(pointer: CGPoint(x: x, y: y), frames: frames,
                                screen: screen, barHeight: screen == main ? 37 : 24)
        }
        expect(anchor(1291, 971, on: main, [external, laptop]), laptop, "pointer on primary")
        expect(anchor(1823, 2410, on: upper, [laptop, external]), external, "pointer on upper")
        expect(anchor(2010, 2410, on: upper, [external, clock]), clock, "hit beats first slot")
        expect(anchor(907, 2407, on: upper, [external, laptop]),
               CGRect(x: 890, y: 2398, width: 34, height: 24), "stale slot from previous Space")
        expect(anchor(570, 963, on: main, [external]),
               CGRect(x: 553, y: 945, width: 34, height: 37), "other display only")
        expect(anchor(210, 1320, on: upper, [laptop, .zero, external]), external, "cursor left bar")

        let size = CGSize(width: 258, height: 54)
        func frame(_ button: CGRect, on screen: CGRect) -> CGRect {
            BarLayout.frame(for: size, below: button, on: screen)
        }
        expect(frame(laptop, on: main), CGRect(x: 1156, y: 886, width: 258, height: 54), "primary row")
        expect(frame(external, on: upper), CGRect(x: 1688, y: 2339, width: 258, height: 54), "upper row")
        expect(frame(clock, on: upper), CGRect(x: 1825, y: 2339, width: 258, height: 54), "right edge")
        expect(frame(anchor(-464, 2412, on: upper, []), on: upper),
               CGRect(x: -461, y: 2339, width: 258, height: 54), "negative left edge")
        let narrow = CGRect(x: -669, y: 982, width: 200, height: 400)
        expect(frame(anchor(-483, 1375, on: narrow, []), on: narrow),
               CGRect(x: -661, y: 1299, width: 184, height: 54), "narrow screen preserves margins")

        // Each transition starts with raw AX slots from the previous geometry.
        // Use the current primary screen's top for every conversion.
        func moved(_ pointer: CGPoint, on screen: CGRect, primary: CGRect,
                   height: CGFloat, slots: [CGRect]) -> CGRect {
            let frames = slots.map { BarLayout.appKitRect($0, primaryTop: primary.maxY) }
            return BarLayout.barAnchor(pointer: pointer, frames: frames, screen: screen, barHeight: height)
        }
        let left = CGRect(x: -1920, y: -98, width: 1920, height: 1080)
        let leftSlot = CGRect(x: -215, y: 3, width: 34, height: 18)
        let laptopSlot = CGRect(x: 1268, y: 0, width: 34, height: 37)
        let before = moved(CGPoint(x: -197, y: 970), on: left, primary: main,
                           height: 24, slots: [laptopSlot, leftSlot])
        expect(before, CGRect(x: -215, y: 958, width: 34, height: 24), "top-aligned external to the left")
        expect(frame(before, on: left), CGRect(x: -327, y: 899, width: 258, height: 54),
               "inset content still hangs below the entire bar")

        // Make the left screen primary. The old laptop slot now lands on the
        // wrong display, and its new bar is still taller than the external one.
        let primary = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let shifted = main.offsetBy(dx: 1920, dy: 98)
        let externalSlot = leftSlot.offsetBy(dx: 1920, dy: 0)
        let shiftedSlot = laptopSlot.offsetBy(dx: 1920, dy: 0)
        let duringSwitch = [leftSlot, laptopSlot, shiftedSlot, externalSlot]
        let newExternal = moved(CGPoint(x: 1724, y: 1067), on: primary, primary: primary,
                                height: 24, slots: duringSwitch)
        expect(newExternal, CGRect(x: 1705, y: 1056, width: 34, height: 24), "new primary wins over stale slots")
        expect(frame(newExternal, on: primary), CGRect(x: 1593, y: 997, width: 258, height: 54),
               "row follows primary switch")
        let newLaptop = moved(CGPoint(x: 3205, y: 1063), on: shifted, primary: primary,
                              height: 37, slots: duringSwitch)
        expect(newLaptop, CGRect(x: 3188, y: 1043, width: 34, height: 37), "shifted laptop on the right")
        expect(frame(newLaptop, on: shifted), CGRect(x: 3076, y: 984, width: 258, height: 54),
               "secondary row respects its own bar height")
        let awaitingHost = moved(CGPoint(x: 1724, y: 1067), on: primary, primary: primary,
                                 height: 24, slots: [leftSlot, laptopSlot])
        expect(awaitingHost, CGRect(x: 1707, y: 1056, width: 34, height: 24),
               "use the click while the new primary has only stale slots")

        // Disconnect the external while its copy of the bar is still cached.
        let gone = [externalSlot, shiftedSlot]
        let offscreen = moved(CGPoint(x: 3205, y: 1063), on: main, primary: main, height: 37, slots: gone)
        expect(offscreen, CGRect(x: 1297, y: 945, width: 34, height: 37),
               "disconnected pointer and slots fall back to the surviving screen")
        expect(frame(offscreen, on: main), CGRect(x: 1185, y: 886, width: 258, height: 54),
               "fallback row stays on the surviving screen")
        let edge = moved(CGPoint(x: 1509, y: 964), on: main, primary: main, height: 37, slots: gone)
        expect(frame(edge, on: main), CGRect(x: 1246, y: 886, width: 258, height: 54),
               "a fresh click at the surviving right edge stays visible")
        expect(moved(CGPoint(x: 400, y: 400), on: main, primary: main, height: 37, slots: gone + [laptopSlot]),
               laptop, "new host slot replaces the fallback even after the pointer leaves the bar")

        // Reconnect below the notebook. The secondary bar and row must both
        // use negative AppKit y coordinates, even with stale positive frames.
        let below = CGRect(x: 220, y: -1080, width: 1920, height: 1080)
        let belowSlot = CGRect(x: 1950, y: 985, width: 34, height: 18)
        let lower = moved(CGPoint(x: 1969, y: -8), on: below, primary: main,
                          height: 24, slots: duringSwitch + [belowSlot])
        expect(lower, CGRect(x: 1950, y: -24, width: 34, height: 24), "reconnected below")
        expect(frame(lower, on: below), CGRect(x: 1838, y: -83, width: 258, height: 54),
               "row below the secondary bar with negative origin")
        expect(BarLayout.frame(for: CGSize(width: 2600, height: 54), below: lower, on: below),
               CGRect(x: 228, y: -83, width: 1904, height: 54), "wide row shrinks to the new display")
        // The cached host slot may be next to the live AppKit frame.
        // A padded hit on the cache must never beat an actual hit.
        var failures: [String] = []
        let stale = laptop.offsetBy(dx: -laptop.width, dy: 0)
        if anchor(laptop.minX + 1, 962, on: main, [stale, laptop]) != laptop {
            failures.append("The stale slot's two-point padding won over the live tray")
        }
        // Both rectangles contain the opening click. The next click can
        // land in the newly expanded badge area and must still hit the tray.
        let expanded = CGRect(x: laptop.maxX - 46, y: laptop.minY, width: 46, height: laptop.height)
        let hostSlots = [laptopSlot, leftSlot]
        let live = BarLayout.anchorFrames(button: expanded, hostFrames: hostSlots, primaryTop: main.maxY)
        expect(anchor(laptop.midX, 962, on: main, live), expanded, "overlap prefers the expanded live tray")
        expect(anchor(-197, 970, on: left, live), before, "the host replica on another display remains usable")
        let smaller = BarLayout.anchorFrames(button: laptop, hostFrames: [convert(expanded)], primaryTop: main.maxY)
        expect(anchor(laptop.midX, 962, on: main, smaller), laptop, "a cleared badge shrinks the tray hit area")
        let absent = BarLayout.anchorFrames(button: nil, hostFrames: hostSlots, primaryTop: main.maxY)
        expect(anchor(laptop.midX, 962, on: main, absent), laptop, "a missing live button keeps the host slot")
        let adjacent = CGRect(x: -30, y: 954, width: 34, height: 22)
        if anchor(700, 400, on: main, [adjacent, laptop]) != laptop {
            failures.append("A slot centered on the other display displaced the real anchor")
        }
        let above = CGRect(x: 600, y: main.maxY - 2, width: 34, height: 24)
        if anchor(700, 400, on: main, [above, laptop]) != laptop {
            failures.append("A stale slot on the display above crossed the top edge")
        }
        if anchor(700, 400, on: main, [.infinite, laptop]) != laptop {
            failures.append("An invalid host slot displaced the real anchor")
        }
        for pointerX in [left.minX + 1, left.maxX - 1] {
            let fallback = anchor(pointerX, 975, on: left, [])
            if !left.contains(fallback) || !fallback.contains(CGPoint(x: pointerX, y: 975)) {
                failures.append("The fallback click area spilled on to the next display at x=\(pointerX)")
            }
        }
        for problem in failures { print("FAIL:", problem) }
        if !failures.isEmpty { exit(1) }
        checks += 6
        print("Bar geometry passed \(checks) checks.")
    }
}
