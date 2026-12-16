import AppKit

// A custom producer can implement the scalar getter instead of the indexed
// image array. The bytes still come from the real button's synthetic image.
private final class ScalarImageCell: NSButtonCell {
    private static let key = NSAccessibility.Attribute(rawValue: "AXImageData")
    weak var source: NSCell?
    var png: Data? {
        source?.accessibilityArrayAttributeValues(Self.key, index: 0, maxCount: 1).first as? Data
    }

    @available(macOS, deprecated: 10.10)
    override func accessibilityAttributeNames() -> [NSAccessibility.Attribute] {
        let names = super.accessibilityAttributeNames()
        return names.contains(Self.key) ? names : names + [Self.key]
    }

    @available(macOS, deprecated: 10.10)
    override func accessibilityAttributeValue(_ attribute: NSAccessibility.Attribute) -> Any? {
        if attribute == Self.key { return png }
        return super.accessibilityAttributeValue(attribute)
    }
}

// Run the printed executable with a pipe open. Send one command per line.
// --defer waits for addFirst. Use addSecond and removeSecond to change the
// group, blue/red/clear to change the first button, and status to read it.
// noImage, duplicateImage, scalarImage and restoreImage vary the AXImage children.
// quit and EOF remove both items. --self-test stays offscreen.
@main
@MainActor
final class StatusFixture: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem?
    private var second: NSStatusItem?
    private let extras = NSAccessibilityElement()
    private let imageView = NSImageView(frame: CGRect(x: 0, y: 0, width: 18, height: 18))
    private let secondView = NSImageView(frame: CGRect(x: 0, y: 0, width: 18, height: 18))
    private let alternateView = NSImageView(frame: CGRect(x: 0, y: 0, width: 18, height: 18))
    private lazy var scalar = ScalarImageCell()
    private let imageKey = NSAccessibility.Attribute(rawValue: "AXImageData")

    static func main() {
        let fixture = StatusFixture()
        if CommandLine.arguments.contains("--self-test") {
            fixture.testOffscreen()
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = fixture
        withExtendedLifetime(fixture) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !CommandLine.arguments.contains("--defer") { item = makeItem(primary: true) }
        extras.setAccessibilityElement(true)
        extras.setAccessibilityRole(.menuBar)
        extras.setAccessibilityParent(NSApp)
        publishItems()
        reply("ready \(getpid())")
        DispatchQueue.global(qos: .utility).async {
            while let command = readLine() {
                DispatchQueue.main.async { self.handle(command) }
                if command == "quit" { return }
            }
            DispatchQueue.main.async { self.handle("quit") }
        }
    }

    // Expose the very same button cells through the owner's extras bar.
    // Their lifetime is independent of the host's current display or layout.
    private func publishItems() {
        let cells = [item, second].compactMap { $0?.button?.cell }
        extras.setAccessibilityChildren(cells)
        NSApp.setAccessibilityExtrasMenuBar(extras)
    }

    private func makeItem(primary: Bool) -> NSStatusItem {
        // Isolate the host-artwork comparison from the controller's layout
        // tests, which intentionally leave button placement to the system.
        let preferVisible = primary && CommandLine.arguments.contains("--visible-baseline")
        let placement = "ArtworkPrimaryQA"
        if preferVisible {
            UserDefaults.standard.register(defaults: ["NSStatusItem Preferred Position " + placement: 1])
        }
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if preferVisible { status.autosaveName = placement }
        configure(status.button!, primary: primary)
        return status
    }

    private func configure(_ button: NSStatusBarButton, primary: Bool = true) {
        let name = primary ? "primary" : "secondary"
        let view = primary ? imageView : secondView
        button.imagePosition = .imageOnly
        button.title = ""
        button.target = self
        button.action = primary ? #selector(clicked) : #selector(clickedSecond)
        button.setAccessibilityIdentifier("TuckbarStatusFixture.\(name)")
        button.setAccessibilityLabel("Tuckbar synthetic \(name) item")
        // Publish the actual image as an AXImage child of the button cell.
        // AXImageData is supplied by AppKit, with no custom payload handler.
        let child = view.cell!
        child.setAccessibilityParent(button.cell)
        button.cell?.setAccessibilityElement(true)
        button.cell?.setAccessibilityRole(.menuBarItem)
        button.cell?.setAccessibilitySubrole(NSAccessibility.Subrole(rawValue: "AXMenuExtra"))
        button.cell?.setAccessibilityParent(extras)
        button.cell?.setAccessibilityChildren([child])
        button.cell?.setAccessibilityIdentifier("TuckbarStatusFixture.\(name)")
        draw(primary ? "clear" : "red", on: button, in: view)
    }

    private func draw(_ command: String, on button: NSStatusBarButton, in view: NSImageView) {
        let image = artwork(command)
        button.image = image
        view.image = image
    }

    private func artwork(_ command: String) -> NSImage {
        let context = CGContext(data: nil, width: 36, height: 36, bitsPerComponent: 8,
                                bytesPerRow: 144, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        context.fillEllipse(in: CGRect(x: 2, y: 2, width: 28, height: 28))
        context.clear(CGRect(x: 10, y: 10, width: 12, height: 12))
        if command != "clear" {
            let blue = command == "blue"
            context.setFillColor(red: blue ? 0 : 1, green: 0.18, blue: blue ? 1 : 0, alpha: 1)
            context.fillEllipse(in: CGRect(x: 25, y: 25, width: 10, height: 10))
        }
        return NSImage(cgImage: context.makeImage()!, size: imageView.bounds.size)
    }

    // The real button keeps its image while its accessibility source changes.
    private func changeSource(_ command: String, on button: NSStatusBarButton) {
        var children = command == "noImage" ? [] : [imageView.cell!]
        if command == "duplicateImage" {
            alternateView.image = artwork("clear")
            alternateView.cell?.setAccessibilityParent(button.cell)
            children.append(alternateView.cell!)
        } else if command == "scalarImage" {
            scalar.source = imageView.cell
            scalar.setAccessibilityElement(true)
            scalar.setAccessibilityRole(.image)
            scalar.setAccessibilityParent(button.cell)
            scalar.setAccessibilityIdentifier("TuckbarStatusFixture.scalar")
            children = [scalar]
        }
        button.cell?.setAccessibilityChildren(children)
    }

    // Inspect only this fixture's synthetic pixels. The live QA separately
    // checks which getter the cross-process accessibility bridge exposes.
    private func status(_ button: NSStatusBarButton) -> String {
        guard let cell = button.cell, cell.accessibilityArrayAttributeCount(.children) > 0 else { return "unavailable" }
        guard cell.accessibilityArrayAttributeCount(.children) == 1 else { return "ambiguous" }
        guard let child = cell.accessibilityArrayAttributeValues(.children, index: 0, maxCount: 1).first as? NSCell
        else { return "unavailable" }
        let data = (child as? ScalarImageCell)?.png ??
            (child.accessibilityArrayAttributeValues(imageKey, index: 0, maxCount: 1).first as? Data)
        guard let data, let bitmap = NSBitmapImageRep(data: data) else { return "unavailable" }
        var red = 0, blue = 0
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(NSColorSpace.sRGB),
                      color.alphaComponent > 0.8 else { continue }
                if color.blueComponent > 0.8 && color.redComponent < 0.2 { blue += 1 }
                if color.redComponent > 0.8 && color.blueComponent < 0.2 { red += 1 }
            }
        }
        return "\(bitmap.pixelsWide)x\(bitmap.pixelsHigh) blue=\(blue) red=\(red)"
    }

    private func testOffscreen() {
        let button = NSStatusBarButton(frame: imageView.frame)
        configure(button)
        button.isHidden = true
        for state in ["clear", "blue", "red", "clear"] {
            draw(state, on: button, in: imageView)
            let result = status(button)
            precondition(button.window == nil && result.hasPrefix("36x36 "))
            precondition(result.contains("blue=0") == (state != "blue"))
            precondition(result.contains("red=0") == (state != "red"))
            reply("\(state) \(result)")
        }
        draw("blue", on: button, in: imageView)
        changeSource("noImage", on: button)
        draw("red", on: button, in: imageView)
        precondition(status(button) == "unavailable")
        changeSource("restoreImage", on: button)
        let restored = status(button)
        precondition(restored.hasPrefix("36x36 blue=0 red=") && !restored.hasSuffix("red=0"))
        changeSource("duplicateImage", on: button)
        precondition(status(button) == "ambiguous")
        draw("clear", on: button, in: imageView)
        changeSource("restoreImage", on: button)
        precondition(status(button) == "36x36 blue=0 red=0")
        reply("Image removal, ambiguity and recovery passed.")
        if ProcessInfo.processInfo.environment["TUCKBAR_CHECK_SCALAR_IMAGE"] == "1" {
            changeSource("scalarImage", on: button)
            precondition(scalar.accessibilityRole() == .image && scalar.accessibilityArrayAttributeCount(imageKey) == 0)
            for state in ["blue", "red", "clear"] {
                draw(state, on: button, in: imageView)
                let result = status(button)
                precondition(result.hasPrefix("36x36 ") && result.contains("blue=0") == (state != "blue") &&
                             result.contains("red=0") == (state != "red"))
            }
            reply("Offscreen scalar provider pixels verified. Cross-process availability requires live QA.")
        }
    }

    @objc private func clicked() { reply("clicked") }
    @objc private func clickedSecond() { reply("clickedSecond") }

    private func handle(_ command: String) {
        switch command {
        case "addFirst":
            if item == nil { item = makeItem(primary: true) }
            publishItems()
        case "addSecond":
            if second == nil { second = makeItem(primary: false) }
            publishItems()
        case "removeSecond":
            if let second { NSStatusBar.system.removeStatusItem(second) }
            second = nil
            publishItems()
        case "blue", "red", "clear":
            guard let button = item?.button else { reply("error no primary"); return }
            draw(command, on: button, in: imageView)
        case "noImage", "duplicateImage", "scalarImage", "restoreImage":
            guard let button = item?.button else { reply("error no primary"); return }
            changeSource(command, on: button)
        case "status":
            reply("status \(item?.button.map(status) ?? "absent")")
            return
        case "tree":
            let linked = (NSApp.accessibilityExtrasMenuBar() as AnyObject?) === extras
            let cells = extras.accessibilityChildren() as? [NSCell] ?? []
            let roles = cells.map {
                ($0.accessibilityRole()?.rawValue ?? "?") + "/" + ($0.accessibilitySubrole()?.rawValue ?? "?")
            }
            reply("tree linked=\(linked) count=\(cells.count) \(roles.joined(separator: " "))")
            return
        case "quit":
            if let second { NSStatusBar.system.removeStatusItem(second) }
            if let item { NSStatusBar.system.removeStatusItem(item) }
            second = nil
            item = nil
            reply("ok quit")
            NSApp.terminate(nil)
            return
        default:
            reply("error unknown command")
            return
        }
        reply("ok \(command)")
    }

    private func reply(_ line: String) {
        print(line)
        fflush(stdout)
    }
}
