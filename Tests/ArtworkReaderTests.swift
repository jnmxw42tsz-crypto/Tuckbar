import AppKit
import ApplicationServices
import ImageIO

// The real ArtworkReader and replacement policy run against numeric handles.
// All AX operations are local functions. No application, permission or screen
// participates. Handle 1 is the button, 2 its image, and 3 a possible alias.
typealias AXUIElement = NSNumber

struct MenuItemRef: DirectPressTarget {
    let pid: pid_t = 11
    let button: AXUIElement
    let bundleID: String
    let identifier = "status"
    var knownButtons = Set<AXUIElement>()
    var isSupplementary = false

    func sameElement(as other: Self) -> Bool { pid == other.pid && button == other.button }
}

enum ClassicMenu {
    static func optionalField(_ raw: AnyObject, as: Bool.Type) -> Bool { raw is Bool }
}

enum MenuItems {
    static func artworkButton(_ item: MenuItemRef) -> AXUIElement? { item.button }

    static func supplementaryItems(for owners: [pid_t: String], skipping: Set<pid_t>, budget: Double,
                                   requireComplete: Bool) -> [MenuItemRef] {
        precondition(requireComplete)
        return [MenuItemRef(button: 3, bundleID: owners[11]!, isSupplementary: true)]
    }
}

private enum Sample: CaseIterable {
    case direct, alternate, unavailable, malformed, multiple, shortList, multipleOnChild
    case hidden, invalidChild, invalidRole, busyChild, tooManyChildren
    static var current = Self.direct
    static var label = ""
    static var pixels = Data()
}

func AXUIElementGetPid(_ element: AXUIElement, _ pid: inout pid_t) -> AXError { pid = 11; return .success }
func AXUIElementSetMessagingTimeout(_ element: AXUIElement, _ time: Float) -> AXError { .success }
func AXUIElementGetTypeID() -> CFTypeID { CFNumberGetTypeID() }

func AXUIElementCopyMultipleAttributeValues(_ element: AXUIElement, _ keys: CFArray,
                                            _ options: AXCopyMultipleAttributeOptions,
                                            _ result: inout CFArray?) -> AXError {
    if element == 2 {
        if Sample.current == .busyChild { return .cannotComplete }
        result = Sample.current == .invalidRole ? [NSNull(), false] as CFArray :
            [kAXImageRole, Sample.current == .hidden] as CFArray
    } else {
        result = [Sample.label, "", "", "", ""] as CFArray
    }
    return .success
}

func AXUIElementGetAttributeValueCount(_ element: AXUIElement, _ key: CFString, _ count: inout Int) -> AXError {
    if (key as String) == "AXImageData" {
        if element == 3 { count = 1; return .success }
        switch Sample.current {
        case .direct, .malformed, .shortList: count = 1
        case .multiple: count = 2
        case .multipleOnChild where element == 2: count = 2
        case .unavailable: return .cannotComplete
        default: return .attributeUnsupported
        }
    } else {
        switch Sample.current {
        case .multipleOnChild, .invalidChild, .hidden, .invalidRole, .busyChild: count = 1
        case .tooManyChildren: count = 9
        default: count = 0
        }
    }
    return .success
}

func AXUIElementCopyAttributeValue(_ element: AXUIElement, _ key: CFString,
                                   _ result: inout CFTypeRef?) -> AXError { .attributeUnsupported }

func AXUIElementCopyAttributeValues(_ element: AXUIElement, _ key: CFString, _ start: Int, _ count: Int,
                                    _ result: inout CFArray?) -> AXError {
    precondition(count == 1, "Never copy an oversized image or child list")
    if Sample.current == .shortList {
        result = [] as CFArray
    } else if (key as String) == "AXImageData" {
        result = [Sample.current == .malformed ? Data() : Sample.pixels] as CFArray
    } else {
        result = Sample.current == .invalidChild ? [NSNull()] as CFArray : [NSNumber(value: 2)] as CFArray
    }
    return .success
}

@main
enum ArtworkReaderTests {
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
        let blue = CGColor(red: 0, green: 0, blue: 1, alpha: 1)
        let red = CGColor(red: 1, green: 0, blue: 0, alpha: 1)
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ message: String) {
            checks += 1
            if !ok { failures += 1; print("FAIL", message) }
        }
        for (owner, color, label, dot) in [("com.openai.chat", blue, "blue dot", ArtworkMark.blueDot),
                                           ("com.openai.codex", blue, "蓝点", .blueDot),
                                           ("com.tencent.xinWeChat", red, "红点", .redDot)] {
            var item = MenuItemRef(button: 1, bundleID: owner)
            Sample.pixels = icon(color)
            var history = EmbeddedBadgeHistory()
            func read(_ sample: Sample, _ text: String = "") -> ArtworkFrame? {
                Sample.current = sample
                Sample.label = text
                var disputed: ArtworkDispute?
                var extras: [pid_t: [MenuItemRef]] = [:]
                let frame = ArtworkReader.read(item, previous: nil, deadline: .now() + 2,
                                               ticket: Progress(totalUnitCount: 1), allowAlias: true,
                                               extras: &extras, disputedPixels: { disputed = $0 })
                return history.verified(frame, disputedPixels: disputed)
            }
            for sample in Sample.allCases where sample != .direct && sample != .alternate {
                history = EmbeddedBadgeHistory()
                check(read(.direct)?.mark == dot, "Lost initial \(owner) dot")
                check(read(sample) == nil && read(.direct)?.mark == dot, "An image issue alone cleared \(owner)")
                check(read(sample, "no dot") == nil, "Displayed rejected \(owner) image for \(sample)")
                // A completed conflict allows a button clear. A timeout
                // cannot attest to either a clear or a new positive label.
                let next = read(.direct)
                let timedOut = sample == .unavailable || sample == .busyChild
                check(timedOut ? next?.mark == dot : next == nil,
                      "Incorrect \(owner) clear after \(sample)")
                check(read(.direct, label)?.mark == dot, "Fresh \(owner) confirmation failed after \(sample)")
            }
            item.knownButtons = [1, 3]
            check(read(.alternate) == nil, "A known sibling supplied \(owner) artwork")
            item.knownButtons = [1, 4]
            check(read(.alternate)?.mark == dot, "Rejected a distinct new \(owner) alternate")
        }
        if failures > 0 { exit(1) }
        print("Artwork reader passed \(checks) checks.")
    }
}
