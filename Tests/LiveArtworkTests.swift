import AppKit
import ImageIO

// Exercise the real sampler and pixel history with disposable launches, no
// menu extras or screens. Replies are synchronous unless explicitly held.
typealias AXUIElement = Int
final class NSRunningApplication: NSObject {
    static var generation = 1
    static var missing: pid_t?
    let processIdentifier: pid_t
    let bundleIdentifier: String?
    private let launch = generation
    var isTerminated: Bool { launch != Self.generation }
    init?(processIdentifier pid: pid_t) {
        guard pid != Self.missing else { return nil }
        processIdentifier = pid
        bundleIdentifier = pid == 1 ? "com.openai.chat" : "com.tencent.xinWeChat"
    }
    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? NSRunningApplication else { return false }
        return launch == other.launch && processIdentifier == other.processIdentifier
    }
    override var hash: Int { launch * 10 + Int(processIdentifier) }
}

struct MenuItemRef: DirectPressTarget {
    let pid: pid_t
    let button: AXUIElement
    let identifier: String
    let originalOwner: NSRunningApplication?
    struct Origin { let application: NSRunningApplication }
    let classic: Origin?
    var knownButtons = Set<AXUIElement>()
    var isSupplementary = false
    var bundleID: String { (originalOwner ?? classic!.application).bundleIdentifier! }

    init(_ pid: pid_t, _ button: Int, _ name: String = "item", classic: Bool = false) {
        self.pid = pid
        self.button = button
        knownButtons = [button]
        identifier = name
        let app = NSRunningApplication(processIdentifier: pid)!
        originalOwner = classic ? nil : app
        self.classic = classic ? Origin(application: app) : nil
    }

    func sameElement(as item: Self) -> Bool { pid == item.pid && button == item.button }
}

final class Drawer {
    var didClearCount: ((String) -> Void)?
    var isVisible = false
    var shown: [Int: StatusArtwork] = [:]
    func updateArtwork(_ value: StatusArtwork?, at index: Int) { shown[index] = value }
}

enum MenuAccess {
    @MainActor static var hold = false
    @MainActor static var late: (() -> Void)?
    @MainActor static func read<T>(_ body: () -> T, then complete: @escaping @MainActor (T) -> Void) {
        let value = body()
        if hold { late = { complete(value) } } else { complete(value) }
    }
}

enum ArtworkReader {
    typealias Frame = ArtworkFrame
    static var image: Data?
    static var labels: [String] = []
    static var reads = 0
    static var alternate: AXUIElement?
    static func read(_ item: MenuItemRef, previous: Frame?, deadline: DispatchTime, ticket: Progress,
                     allowAlias: Bool, extras: inout [pid_t: [MenuItemRef]],
                     disputedPixels: (ArtworkDispute) -> Void) -> Frame? {
        reads += 1
        // A lone alternate with this button's identifier. The original
        // discovery can predate the appearance of another button.
        if let alternate {
            let candidate = MenuItemRef(item.pid, alternate, item.identifier)
            guard allowAlias, !item.isSupplementary, item.replacement(in: [candidate]) != nil else { return nil }
        }
        return Frame(owner: item.bundleID, data: image, imageLabels: labels, previous: previous,
                     disputedPixels: disputedPixels)
    }
}

private extension LiveArtworkCenter {
    var isIdle: Bool { frames.isEmpty && ticket == nil && next == nil && expiry == nil }
    var isInactive: Bool { isIdle && entries.isEmpty }
    var hasNoHistory: Bool { badgeHistory.isEmpty }
    func sampleAgain() { next?.perform() }
}

@main @MainActor
enum LiveArtworkTests {
    private static func icon(_ color: CGColor) -> Data {
        let canvas = CGContext(data: nil, width: 48, height: 32, bitsPerComponent: 8, bytesPerRow: 192,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        canvas.setFillColor(CGColor(gray: 0, alpha: 1))
        canvas.fill(CGRect(x: 12, y: 8, width: 12, height: 16))
        canvas.setFillColor(color)
        canvas.fillEllipse(in: CGRect(x: 26, y: 19, width: 8, height: 8))
        let data = NSMutableData()
        let writer = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, canvas.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(writer))
        return data as Data
    }

    static func main() {
        let domain = "Tuckbar.Sampler.Tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let drawer = Drawer()
        let center = LiveArtworkCenter(drawer: drawer, defaults: defaults)
        var checks = 0, failures = 0
        func check(_ result: Bool, _ message: String) {
            checks += 1
            if !result { print("FAIL", message); failures += 1 }
        }
        @MainActor func show(_ items: [MenuItemRef], _ labels: [String] = []) {
            drawer.isVisible = false
            center.close()
            drawer.shown = [:]
            precondition(center.isInactive, "Closing the row must discard its frames and cancel ongoing reads")
            ArtworkReader.labels = labels
            center.watch(items)
            drawer.isVisible = true
            center.open(items)
        }
        for classic in [false, true] {
            let blue = CGColor(red: 0, green: 0, blue: 1, alpha: 1)
            let red = CGColor(red: 1, green: 0, blue: 0, alpha: 1)
            let original = MenuItemRef(1, 30, "chat", classic: classic)
            var refreshed = original
            refreshed.knownButtons.insert(31)
            ArtworkReader.image = icon(blue)
            ArtworkReader.alternate = 31
            MenuAccess.hold = true
            show([original])
            MenuAccess.hold = false
            center.watch([refreshed])
            MenuAccess.late?()
            MenuAccess.late = nil
            check(drawer.shown.isEmpty, "Late alias survived discovery of a sibling")
            center.sampleAgain()
            check(drawer.shown.isEmpty, "A known sibling supplied alternate artwork to an open row")
            center.watch([original, MenuItemRef(1, 31, "other", classic: classic)])
            check(drawer.shown.isEmpty, "A newly watched sibling inherited the original's dot")
            center.watch([original])
            check(drawer.shown.isEmpty, "Dropping a sibling from the watch list let it supply artwork")
            ArtworkReader.alternate = 32
            center.sampleAgain()
            check(drawer.shown[0]?.mark == .blueDot, "A distinct new alternate should remain usable")
            var supplementary = original
            supplementary.isSupplementary = true
            center.watch([supplementary])
            check(drawer.shown.isEmpty, "An extras-bar button looked up another alternate")
            ArtworkReader.alternate = nil
            center.sampleAgain()
            check(drawer.shown[0]?.mark == .blueDot, "The verified button lost its own direct image")
            center.stop()
            let oldButton = MenuItemRef(1, 31, "chat", classic: classic)
            NSRunningApplication.generation += 1
            let relaunched = MenuItemRef(1, 30, "chat", classic: classic)
            ArtworkReader.alternate = 31
            show([relaunched])
            center.watch([oldButton, relaunched])
            check(drawer.shown[0]?.mark == .blueDot, "An exited process blocked an alias after PID reuse")
            ArtworkReader.alternate = nil
            center.stop()
            for (pid, ink, dot, mark) in [(pid_t(1), blue, "blue dot", ArtworkMark.blueDot),
                                          (pid_t(2), red, "red dot", .redDot)] {
                let a = MenuItemRef(pid, 10, classic: classic)
                let b = MenuItemRef(pid, 11, classic: classic)
                ArtworkReader.image = icon(ink)
                show([a], [dot])
                check(drawer.shown[0]?.mark == mark, "Missing initial mark")
                show([a], ["no dot"])
                check(drawer.shown.isEmpty, "Clear lost")
                show([a])
                check(drawer.shown.isEmpty, "Reopening revived old \(dot)")
                // PID lookup fails once on open. Restore it before the next
                // sample without changing the watched button or its launch.
                let reads = ArtworkReader.reads
                NSRunningApplication.missing = pid
                show([a])
                check(drawer.shown.isEmpty && reads == ArtworkReader.reads, "Unverified owner was read")
                NSRunningApplication.missing = nil
                center.sampleAgain()
                check(ArtworkReader.reads == reads + 1, "One missed PID lookup disabled live reads for the open row")
                check(drawer.shown.isEmpty && !center.hasNoHistory, "Transient lookup erased a dot clear")
                show([a])
                check(drawer.shown.isEmpty, "Reopening after a missed PID lookup revived the old dot")
                show([b, a])
                check(drawer.shown[0]?.mark == mark && drawer.shown[1] == nil,
                      "Reordering transferred a stale \(dot) to its sibling")
                center.watch([a])
                check(drawer.shown.isEmpty, "A watch update must drop the sibling and preserve the rejection")
                show([a], [dot])
                check(drawer.shown[0]?.mark == mark, "Fresh confirmation did not recover")
                show([a], ["no dot"])
                let changed = MenuItemRef(pid, 10, "changed", classic: classic)
                show([changed])
                check(drawer.shown[0]?.mark == mark, "New identity inherited an old rejection")
                show([a], ["no dot"])
                center.watch([])
                check(center.hasNoHistory && center.isIdle, "Removing the button must discard its history")
                show([a])
                check(drawer.shown[0]?.mark == mark, "Re-adding an unwatched button inherited old evidence")
                show([a], ["no dot"])
                NSRunningApplication.generation += 1
                let launched = MenuItemRef(pid, 10, classic: classic)
                show([launched])
                check(drawer.shown[0]?.mark == mark, "Replacement inherited the old PID's rejection")
                MenuAccess.hold = true
                show([launched], ["no dot"])
                MenuAccess.hold = false
                show([launched], [dot])
                MenuAccess.late?()
                MenuAccess.late = nil
                check(drawer.shown[0]?.mark == mark, "Late reply touched a reopened row")
                show([launched], ["no dot"])
                center.enabled = false
                let count = ArtworkReader.reads
                show([launched])
                check(ArtworkReader.reads == count && drawer.shown.isEmpty && center.hasNoHistory,
                      "Disabling live icons must forget history and stop reading")
                center.enabled = true
                check(drawer.shown[0]?.mark == mark, "Enabling live icons did not start cleanly")
                center.stop()
                check(center.hasNoHistory, "Stopping must forget the last session")
            }
            let chat = MenuItemRef(2, 20, classic: classic)
            ArtworkReader.image = icon(CGColor(gray: 0.5, alpha: 1))
            show([chat], ["badge 3"])
            check(drawer.shown[0]?.mark == .embeddedCount("3"), "Missing initial stamp")
            show([chat])
            check(drawer.shown.isEmpty, "Losing the image label exposed old digits across a close")
            show([chat], ["badge 4"])
            check(drawer.shown.isEmpty, "Relabeling unchanged digits bypassed the dispute on reopen")
            ArtworkReader.image = icon(CGColor(gray: 0, alpha: 1))
            show([chat])
            check(drawer.shown[0]?.image != nil, "A clean redraw was rejected")
            center.stop()
        }
        if failures > 0 { exit(1) }
        print("Live artwork lifecycle passed \(checks) checks.")
    }
}
