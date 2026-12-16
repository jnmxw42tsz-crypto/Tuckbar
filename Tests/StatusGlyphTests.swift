import AppKit

@main
@MainActor
enum StatusGlyphTests {
    // These bundles contain only a property list and synthetic PNGs. Never
    // look up an installed app or ask it to publish a menu bar item.
    static func main() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("TuckbarGlyphs-\(UUID())")
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }

        func fixture(_ id: String) throws -> URL {
            let url = root.appendingPathComponent("\(id).app")
            let contents = url.appendingPathComponent("Contents")
            try files.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL"]
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            return url
        }

        func draw(_ name: String, in app: URL, side: Int = 24, inset: CGFloat = 4) throws {
            let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                    bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let bounds = CGRect(x: 0, y: 0, width: side, height: side)
            context.clear(bounds)
            let ink = bounds.insetBy(dx: inset, dy: inset)
            if !ink.isEmpty { context.fill(ink) }
            let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
            let data = bitmap.representation(using: .png, properties: [:])!
            try data.write(to: app.appendingPathComponent("Contents/Resources/\(name).png"))
        }

        var checks = 0
        func check(_ result: Bool, _ message: String) {
            precondition(result, message)
            checks += 1
        }
        let owner = "example.generic"
        let generic = try fixture(owner)
        try draw("StatusItemTemplate", in: generic)
        check(StatusGlyph.load(for: owner, in: generic)?.isTemplate == true, "Use a valid status silhouette")
        check(StatusGlyph.load(for: "example.other", in: generic) == nil, "Reject a mismatched owner")

        for (name, side, inset) in [("opaque", 24, 0), ("blank", 24, 12), ("oversized", 96, 8)] {
            let id = "example.\(name)"
            let app = try fixture(id)
            try draw("StatusItemTemplate", in: app, side: side, inset: CGFloat(inset))
            check(StatusGlyph.load(for: id, in: app) == nil, "Reject \(name) generic artwork")
        }

        let id = "com.openai.codex"
        let app = try fixture(id)
        try draw("StatusItemTemplate", in: app)
        try draw("chatgptTemplate", in: app, side: 18)
        let glyph = StatusGlyph.load(for: id, in: app)
        check(glyph?.isTemplate == true && glyph?.size.width == 18, "Prefer the owner's chatgptTemplate")

        let unknown = try fixture("example.other")
        try draw("AppIcon", in: unknown)
        check(StatusGlyph.load(for: "example.other", in: unknown) == nil, "Leave app icon fallback to the caller")
        print("Status glyphs passed \(checks) checks.")
    }
}
