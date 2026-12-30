import AppKit
import ImageIO
import UniformTypeIdentifiers

// All frames are generated in memory. No installed apps, screen content,
// Accessibility objects or preference domains participate in these checks.
@main
@MainActor
enum StatusArtworkTests {
    private static let chat = "com.openai.chat"
    private static let codex = "com.openai.codex"
    private static let weChat = "com.tencent.xinWeChat"
    private static let other = "example.editor"
    private static let meter = "com.bjango.istatmenus.status"
    private static var checks = 0
    private static var failures: [String] = []

    private static func check(_ ok: Bool, _ message: String) {
        checks += 1
        if !ok { failures.append(message) }
    }

    private typealias Pixel = (UInt8, UInt8, UInt8, UInt8)
    private static let clear: Pixel = (0, 0, 0, 0)
    private static let black: Pixel = (0, 0, 0, 255)
    private static let white: Pixel = (255, 255, 255, 255)
    private static let gray: Pixel = (128, 128, 128, 255)
    private static let blue: Pixel = (0, 110, 240, 255)
    private static let red: Pixel = (230, 45, 53, 255)

    private static func raster(_ type: UTType, width: Int = 32, height: Int = 32,
                               frames: Int = 1, orientation: Int = 1,
                               pixel: (Int, Int) -> Pixel) -> Data {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let (r, g, b, a) = pixel(x, y)
                bytes[i] = r
                bytes[i + 1] = g
                bytes[i + 2] = b
                bytes[i + 3] = a
            }
        }
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
                                .union(.byteOrder32Big),
                            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent)!
        let result = NSMutableData()
        let writer = CGImageDestinationCreateWithData(result, type.identifier as CFString, frames, nil)!
        let properties = [kCGImagePropertyOrientation: orientation] as CFDictionary
        for _ in 0..<frames { CGImageDestinationAddImage(writer, image, properties) }
        precondition(CGImageDestinationFinalize(writer), "Could not encode synthetic status image.")
        return result as Data
    }

    private static func checkImageSources() {
        let empty = [] as NSArray
        let pixels = raster(.png) { x, y in x == y ? black : clear }
        let otherPixels = raster(.png) { x, y in x == 2 * y ? black : clear }
        let scalar = pixels as NSData, indexed = [pixels] as NSArray
        let oversized = Data(repeating: 0, count: StatusBitmap.maximumBytes + 1) as NSData
        let maximum = Data(repeating: 1, count: StatusBitmap.maximumBytes) as NSData
        check(ArtworkPayload(empty) != nil && ArtworkPayload(empty)?.bytes == nil,
              "A valid empty image array is distinct from a failed read.")
        check(ArtworkPayload(scalar)?.bytes == pixels && ArtworkPayload(indexed)?.bytes == pixels,
              "Scalar and indexed image bytes must agree.")
        check(ArtworkPayload(maximum)?.bytes?.count == StatusBitmap.maximumBytes,
              "The encoded byte limit is inclusive.")
        let malformed: [AnyObject] = [NSNull(), "image" as NSString, Data() as NSData, [Data()] as NSArray,
                                      [NSNull()] as NSArray, [indexed] as NSArray, [pixels, pixels] as NSArray,
                                      [pixels, otherPixels] as NSArray, oversized, [oversized] as NSArray]
        for value in malformed {
            check(ArtworkPayload(value) == nil, "Malformed, multiple or excessive image values must fail closed.")
        }

        func resolve(_ raw: AnyObject, _ children: [AnyObject]) -> ArtworkPayload? {
            guard let button = ArtworkPayload(raw) else { return nil }
            return ArtworkPayload.resolve(button: button, imageChildren: children, read: ArtworkPayload.init)
        }
        check(resolve(empty, []) != nil && resolve(empty, [empty])?.bytes == nil,
              "An absent image should still permit an independent explicit dot label.")
        check(resolve(scalar, [])?.bytes == pixels && resolve(indexed, [])?.bytes == pixels,
              "A button can supply artwork without a child.")
        check(resolve(empty, [scalar])?.bytes == pixels && resolve(empty, [indexed])?.bytes == pixels,
              "An empty direct array must allow one valid image child.")
        check(resolve(scalar, [indexed])?.bytes == pixels && resolve(indexed, [scalar])?.bytes == pixels,
              "The same image on one button and one child must be accepted once.")
        check(resolve(scalar, [otherPixels as NSData]) == nil && resolve(scalar, [empty]) == nil,
              "Do not combine parent pixels with conflicting or unverified child labels.")
        check(resolve(scalar, [indexed, indexed]) == nil && resolve(empty, [scalar, otherPixels as NSData]) == nil,
              "Two image children are ambiguous even when their bytes agree.")
        for value in malformed {
            check(resolve(value, [indexed]) == nil && resolve(scalar, [value]) == nil,
                  "A valid source cannot override a malformed competing source.")
        }
        var conflicts = 0
        func observe(_ raw: AnyObject?, _ children: [AnyObject?]) -> ArtworkPayload? {
            func reject() { conflicts += 1 }
            guard let button = ArtworkPayload.checked(raw, onConflict: reject) else { return nil }
            return ArtworkPayload.resolve(button: button, imageChildren: children,
                                          read: { ArtworkPayload.checked($0, onConflict: reject) },
                                          onConflict: reject)
        }
        check(observe(nil, [indexed]) == nil && observe(scalar, [nil]) == nil &&
              observe(scalar, [indexed])?.bytes == pixels && conflicts == 0,
              "A failed read or matching pixels cannot dispute the last dot.")
        for (button, children) in [(scalar, [empty]), (scalar, [otherPixels as NSData]),
                                   (scalar, [indexed, indexed]), (Data() as NSData, [indexed]),
                                   (scalar, [Data() as NSData])] as [(AnyObject, [AnyObject?])] {
            let before = conflicts
            check(observe(button, children) == nil && conflicts == before + 1,
                  "A malformed or conflicting image must allow exactly one check for a button clear.")
        }
        let shared = resolve(scalar, [indexed])?.bytes
        let fresh = ArtworkFrame(owner: weChat, data: shared, imageLabels: ["red dot"])
        check(fresh?.mark == .redDot && fresh?.presentation().needsDot == true,
              "A verified monochrome image still supports an explicit status label.")
        let cleared = ArtworkFrame(owner: weChat, data: shared, buttonLabels: ["no dot"],
                                   imageLabels: ["red dot"], previous: fresh)
        check(cleared?.bitmap != nil && cleared?.mark == nil && cleared?.presentation().needsDot == false,
              "Reused image bytes must not override an explicit clear.")
        check(ArtworkFrame(owner: weChat, data: shared, buttonLabels: ["badge 5"], previous: fresh)?.mark == nil,
              "A duplicate image does not turn a parent title into an embedded badge.")
    }

    private static func checkDecoding() {
        for bytes in [Data(), Data("invalid raster".utf8), Data([0x89, 0x50, 0x4e, 0x47])] {
            check(StatusBitmap(bytes, owner: chat) == nil, "Empty or invalid data should clear the frame.")
        }
        let pages = raster(.tiff, frames: 2) { _, _ in black }
        let rotated = raster(.tiff, orientation: 6) { _, _ in black }
        check(StatusBitmap(pages, owner: chat) == nil, "A TIFF with two pages is ambiguous.")
        check(StatusBitmap(rotated, owner: chat) == nil, "A rotated TIFF needs an explicit orientation policy.")
        var oversized = raster(.png) { _, _ in black }
        oversized.append(Data(repeating: 0, count: 512 * 1024 + 1 - oversized.count))
        check(StatusBitmap(oversized, owner: chat) == nil, "Encoded input over 512 KiB should be discarded.")

        for type in [UTType.png, .tiff] {
            let sizes = [(8, 8, true), (7, 8, false), (8, 7, false), (512, 86, true),
                         (513, 86, false), (86, 256, true), (86, 257, false), (48, 8, true), (49, 8, false),
                         (8, 24, true), (8, 25, false)]
            for (width, height, valid) in sizes {
                let raw = raster(type, width: width, height: height) { x, y in x == y ? black : clear }
                let result = StatusBitmap(raw, owner: chat)
                check((result != nil) == valid, "Unexpected \(type.identifier) dimensions \(width) x \(height).")
            }
            for alpha: UInt8 in [0, 31, 95] {
                let faint = raster(type) { _, _ in (0, 0, 0, alpha) }
                check(StatusBitmap(faint, owner: chat) == nil, "No visible ink at alpha \(alpha).")
            }
            for (color, isTemplate) in [(black, true), (white, true), (gray, false)] {
                let raw = raster(type) { x, y in x == y ? color : clear }
                let result = StatusBitmap(raw, owner: chat)
                check(result?.template == isTemplate && result?.image().isTemplate == isTemplate,
                      "Template flag changed when creating an NSImage.")
                check(result?.image().size == NSSize(width: 32, height: 32), "Image dimensions changed.")
                check(result?.coloredDot == nil, "A neutral symbol carried a colored dot.")
                let symbol = result?.image()
                check(!StatusArtwork(image: symbol, mark: nil).needsDot, "An unlabeled symbol requested a dot.")
                for mark in [ArtworkMark.blueDot, .redDot] {
                    check(StatusArtwork(image: symbol, mark: mark).needsDot == isTemplate,
                          "Without a verified pixel analysis, only template icons may receive a dot.")
                }
            }
            let opaque = raster(type) { _, _ in black }
            check(StatusBitmap(opaque, owner: weChat)?.template == false, "Opaque backgrounds cannot be templates.")
        }
    }

    private static func checkGrayLabels() {
        for type in [UTType.png, .tiff] {
            let neutral = raster(type) { x, y in (5...20).contains(x) && (6...25).contains(y) ? gray : clear }
            let opaque = raster(type) { x, y in (5...20).contains(x) && (6...25).contains(y) ? gray : white }
            for (owner, label, expected, opposite) in [(chat, "blue dot", ArtworkMark.blueDot, "red dot"),
                                                       (codex, "蓝点", .blueDot, "红点"),
                                                       (weChat, "红点", .redDot, "蓝点")] {
                let plain = ArtworkFrame(owner: owner, data: neutral)
                check(plain?.mark == nil && plain?.presentation().needsDot == false,
                      "A gray glyph alone cannot establish a status.")
                let active = ArtworkFrame(owner: owner, data: neutral, buttonLabels: [label], previous: plain)
                let shown = active?.presentation()
                check(shown?.mark == expected && shown?.needsDot == true && shown?.image?.isTemplate == false,
                      "Show a verified dot on a gray glyph without changing its tint.")
                let solid = ArtworkFrame(owner: owner, data: opaque, buttonLabels: [label])?.presentation()
                check(solid?.needsDot == true && solid?.image?.isTemplate == false,
                      "A verified dot was lost on an opaque grayscale glyph for \(owner).")
                let fromImage = ArtworkFrame(owner: owner, data: neutral, imageLabels: [label], previous: active)
                check(fromImage?.presentation().needsDot == true, "The image can supply the explicit dot label.")
                for labels in [[], [opposite], [label, "no dot"], [label, opposite]] {
                    let reset = ArtworkFrame(owner: owner, data: neutral, buttonLabels: labels, previous: active)
                    check(reset?.mark == nil && reset?.presentation().needsDot == false,
                          "Repeated gray pixels cannot preserve a cleared or conflicting label.")
                }
                let accent = glyph(expected == .blueDot ? blue : red, .isolatedPixel, type: type)
                let colored = ArtworkFrame(owner: owner, data: accent, buttonLabels: [label])
                check(colored?.mark == expected && colored?.presentation().needsDot == false &&
                      colored?.presentation().image?.isTemplate == false,
                      "Even a small colored detail rules out a separate dot.")
                let quiet = ArtworkFrame(owner: owner, data: accent, previous: colored)
                check(quiet?.mark == nil && quiet?.presentation().needsDot == false,
                      "Colored detail alone cannot establish a status.")
            }
        }
    }

    private enum Shape: CaseIterable {
        case disk, smallDisk, softDisk, square, stripe, isolatedPixel, outline, left, low, large, noGlyph, multicolor
        // Both have a square 8 x 8 bounding box and 75% coverage, but no filled center.
        case divided, hollow
        // Single runs can also describe a slanted bar or a narrow waist.
        case slanted, pinched, cross, tallCross, wideCross, hourglass
    }

    private static func glyph(_ color: Pixel, _ shape: Shape, type: UTType, opaque: Bool = false) -> Data {
        let side = shape == .large ? 18 : (shape == .smallDisk ? 4 : 8)
        let left = shape == .left ? 2 : 26
        let top = shape == .low ? 24 : 6
        return raster(type, width: 48) { x, y in
            if shape == .multicolor && x == 2 && (3...8).contains(y) { return (0, 255, 0, 255) }
            let u = x - left, v = y - top
            if (0..<side).contains(u), (0..<side).contains(v) {
                let dx = 2 * u + 1 - side, dy = 2 * v + 1 - side
                let filled: Bool
                switch shape {
                case .square: filled = true
                case .stripe: filled = v < 2
                case .isolatedPixel: filled = u == 0 && v == 0
                case .outline: filled = u == 0 || v == 0 || u == 7 || v == 7
                case .divided: filled = u < 3 || u > 4
                case .hollow: filled = !(2...5).contains(u) || !(2...5).contains(v)
                case .slanted: filled = (0..<6).contains(u - v / 3)
                case .pinched: filled = !(3...4).contains(v) || (3...4).contains(u)
                case .cross: filled = (2...5).contains(u) || (2...5).contains(v)
                case .tallCross: filled = (1...6).contains(u) || (3...4).contains(v)
                case .wideCross: filled = (3...4).contains(u) || (1...6).contains(v)
                case .hourglass: filled = v == 0 || v == 7 || (1...6).contains(u)
                default: filled = dx * dx + dy * dy <= side * side
                }
                if opaque, shape == .softDisk, dx * dx + dy * dy == 74 {
                    // Antialiasing against a white background leaves a pale rim.
                    return color.0 > color.2 ? (255, 222, 217, 255) : (217, 224, 255, 255)
                }
                if filled, !opaque, shape == .softDisk, abs(dx) == 7 || abs(dy) == 7 {
                    func fade(_ channel: UInt8) -> UInt8 { UInt8(Int(channel) * 100 / 255) }
                    return (fade(color.0), fade(color.1), fade(color.2), 100)
                }
                if filled { return color }
            }
            if shape != .noGlyph && (12..<24).contains(x) && (8..<24).contains(y) { return gray }
            return opaque ? white : clear
        }
    }

    private static func checkDots() {
        for type in [UTType.png, .tiff] {
            // A neutral symbol with a cyan-blue status disk at its right,
            // centered vertically. No app assets participate in this test.
            for diameter in 4...16 {
                let sample = raster(type, width: 6 * diameter, height: 4 * diameter) { x, y in
                    let offset = diameter.isMultiple(of: 2) ? 1 : 0
                    let u = (x - 5 * diameter) * 2 + offset, v = (y - 2 * diameter) * 2 + offset
                    if u * u + v * v <= diameter * diameter { return (26, 220, 222, 255) }
                    return x >= diameter && x < diameter * 4 && y > diameter && y < diameter * 3 ? black : clear
                }
                let current = ArtworkFrame(owner: codex, data: sample)
                check(current?.mark == .blueDot && current?.presentation().needsDot == false,
                      "Centered cyan-blue status disk lost at diameter \(diameter).")
                check(ArtworkFrame(owner: weChat, data: sample, previous: current)?.mark == nil,
                      "Identical pictures across owners must not reuse a color classification.")
            }
            for (owner, color, expected) in [
                (codex, (0, 0, 255, 255), ArtworkMark.blueDot),
                (chat, (0, 200, 255, 255), nil),
                (codex, (0, 230, 255, 255), nil),
                (codex, (155, 10, 250, 255), nil),
                (weChat, (255, 0, 0, 255), .redDot),
                (weChat, (255, 160, 0, 255), nil),
                (weChat, (240, 30, 135, 255), nil)
            ] as [(String, Pixel, ArtworkMark?)] {
                let image = StatusBitmap(glyph(color, .disk, type: type), owner: owner)
                check(image != nil && image?.coloredDot == expected,
                      "Misidentified status color \(color) from \(owner).")
            }
        }
        for type in [UTType.png, .tiff] {
            for (color, owners, mark) in [(blue, [chat, codex], ArtworkMark.blueDot), (red, [weChat], .redDot)] {
                for shape in Shape.allCases {
                    let raw = glyph(color, shape, type: type)
                    for owner in owners {
                        let decoded = StatusBitmap(raw, owner: owner)
                        check(decoded != nil && decoded?.template == false, "Lost visible \(shape) glyph.")
                        let disk = [.disk, .smallDisk, .softDisk].contains(shape)
                        check(decoded?.coloredDot == (disk ? mark : nil),
                              "\(type.identifier) \(owner) \(shape) misclassified as \(String(describing: decoded?.coloredDot)).")
                    }
                }
                let bytes = glyph(color, .disk, type: type)
                let unrelated = [other, meter, "com.tencent.qq", chat + ".helper", weChat + ".share"]
                for owner in [chat, codex, weChat] + unrelated where !owners.contains(owner) {
                    let decoded = StatusBitmap(bytes, owner: owner)
                    check(decoded != nil && decoded?.coloredDot == nil, "Wrong owner accepted \(mark) for \(owner).")
                }
                for owner in owners {
                    let image = StatusBitmap(bytes, owner: owner)?.image()
                    check(!StatusArtwork(image: image, mark: mark).needsDot, "A complete frame must not receive another dot.")
                    check(StatusArtwork(image: nil, mark: mark).needsDot, "An explicit label needs a dot after image loss.")
                    check(StatusBitmap(Data(), owner: owner) == nil, "A missing source retained the last frame.")
                    let cleared = StatusBitmap(glyph(gray, .disk, type: type), owner: owner)
                    check(cleared != nil && cleared?.coloredDot == nil, "A neutral replacement retained \(mark).")
                    check(StatusBitmap(bytes, owner: owner)?.coloredDot == mark, "The signal failed to recover.")
                }
            }
        }
        check(!StatusArtwork(image: nil, mark: nil).needsDot, "An absent source invented a dot.")
    }

    // Sample a circle at fractional coordinates. At small sizes the faint
    // pixels around the rim can span an extra row or column.
    private static func checkFractionalDots() {
        for type in [UTType.png, .tiff] {
            for (owner, color, expected) in [(chat, blue, ArtworkMark.blueDot), (codex, blue, .blueDot),
                                              (weChat, red, .redDot)] {
                // An 8×8 sample grid antialiases each pixel. A single
                // center sample keeps the disk fully opaque at its edges.
                for (radius, xOffset, yOffset, grid) in [
                    (2.0, 0.5, 0.5, 8), (2.5, 0.0, 0.5, 8), (3.0, 0.0, 0.375, 8),
                    (3.0, 0.5, 0.5, 8), (4.0, 0.25, 0.5, 8),
                    (5.0, 0.625, 0.625, 1), (5.5, 0.25, 0.125, 1),
                    (2.0, 0.5, 0.5, 1), (3.0, 0.5, 0.5, 1), (4.5, 0.0, 0.0, 1)
                ] {
                    let raw = raster(type, width: 48) { x, y in
                        if (12..<24).contains(x) && (8..<24).contains(y) { return gray }
                        let dx = Double(x - 32) - xOffset, dy = Double(y - 10) - yOffset
                        guard abs(dx) <= radius + 1, abs(dy) <= radius + 1 else { return clear }
                        var covered = 0
                        for row in 0..<grid {
                            for column in 0..<grid {
                                let u = dx + (Double(column) + 0.5) / Double(grid)
                                let v = dy + (Double(row) + 0.5) / Double(grid)
                                if u * u + v * v <= radius * radius { covered += 1 }
                            }
                        }
                        let total = grid * grid
                        func shade(_ value: UInt8) -> UInt8 { UInt8((Int(value) * covered + total / 2) / total) }
                        return (shade(color.0), shade(color.1), shade(color.2), shade(color.3))
                    }
                    let frame = ArtworkFrame(owner: owner, data: raw)
                    check(frame?.mark == expected && frame?.presentation().needsDot == false,
                          "Lost a fractional \(expected) of radius \(radius) at \(xOffset),\(yOffset).")
                    check(ArtworkFrame(owner: owner, data: raw, buttonLabels: ["no dot"], previous: frame) == nil,
                          "A fractional \(expected) of radius \(radius) survived an explicit clear.")
                }
            }
        }
    }

    // A tiny hard-edged disk can fill its entire rectangle. The same
    // pixels can be an accent. They cannot establish a status on their own.
    private static func checkTinyBlocks() {
        for (owner, color, positive, mark) in [(chat, blue, "蓝点", ArtworkMark.blueDot),
                                               (codex, blue, "blue dot", .blueDot),
                                               (weChat, red, "红点", .redDot)] {
            for (width, height) in [(3, 4), (4, 3), (4, 4)] {
                func block(_ type: UTType) -> Data {
                    raster(type, width: 48) { x, y in
                        if (12..<24).contains(x) && (8..<24).contains(y) { return gray }
                        return (30..<(30 + width)).contains(x) && (8..<(8 + height)).contains(y) ? color : clear
                    }
                }
                let png = block(.png), tiff = block(.tiff)
                var history = EmbeddedBadgeHistory()
                func read(_ bytes: Data?, _ labels: [String] = [], stamp: [String] = []) -> ArtworkFrame? {
                    var dispute: ArtworkDispute?
                    let frame = ArtworkFrame(owner: owner, data: bytes, buttonLabels: labels, imageLabels: stamp,
                                             disputedPixels: { dispute = $0 })
                    return history.verified(frame, disputedPixels: dispute)
                }
                let plain = read(png)
                check(plain?.bitmap != nil && plain?.mark == nil, "A plain accent became a dot.")
                check(read(png, [positive])?.mark == mark, "The button may confirm a tiny status.")
                check(read(nil, ["no dot"]) == nil && read(tiff) == nil, "A missing image lost the clear.")
                check(read(png, [positive])?.mark == mark && read(png, ["no dot"]) == nil &&
                      read(tiff) == nil, "Unchanged tiny pixels overrode an explicit clear.")
                if owner == weChat {
                    history = EmbeddedBadgeHistory()
                    check(read(png, [positive], stamp: ["badge 2"])?.mark == mark,
                          "A confirmed tiny red dot suppressed the separate unread number.")
                    history = EmbeddedBadgeHistory()
                    check(read(png, stamp: ["badge 2"])?.mark == .embeddedCount("2") &&
                          read(tiff, ["no dot"]) == nil && read(png, [positive]) == nil,
                          "A dot label exposed a disputed numeric image.")
                }
            }
        }
    }

    private static func checkEmbeddedDots() {
        for type in [UTType.png, .tiff] {
            for (owner, color, mark, label, conflict) in [
                (chat, blue, ArtworkMark.blueDot, "blue dot", "red dot"),
                (codex, blue, .blueDot, "蓝点", "红点"),
                (weChat, red, .redDot, "红色圆点", "蓝色圆点")
            ] {
                let bytes = glyph(color, .disk, type: type)
                let original = ArtworkFrame(owner: owner, data: bytes)
                let soft = glyph(color, .softDisk, type: type)
                let active = ArtworkFrame(owner: owner, data: soft)
                check(active?.mark == mark && ArtworkFrame(owner: owner, data: soft,
                      buttonLabels: ["no dot"], previous: active) == nil,
                      "A soft-edged \(mark) must disappear on a clear, including with cached pixels.")
                let matching = ArtworkFrame(owner: owner, data: bytes, buttonLabels: [label],
                                            imageLabels: [label], previous: original)
                check(original?.mark == mark && matching?.mark == mark &&
                      matching?.bitmap?.pixels === original?.bitmap?.pixels &&
                      matching?.presentation().image?.isTemplate == false && matching?.presentation().needsDot == false,
                      "Preserve the original colored disk once, with or without matching labels.")
                for (button, child) in [(["no dot"], []), ([], ["无状态点"]), ([conflict], []),
                                        ([label], [mark == .redDot ? "无红色圆点" : "无蓝色圆点"]),
                                        ([label], ["No status dot"]), (["无状态点"], [label]),
                                        ([label], [conflict]), ([conflict], [label])] {
                    for previous in [nil, matching] {
                        let frame = ArtworkFrame(owner: owner, data: bytes, buttonLabels: button,
                                                 imageLabels: child, previous: previous)
                        check(frame?.mark == nil && frame?.presentation().image == nil,
                              "Stale \(mark) survived button \(button), image \(child), cached \(previous != nil).")
                    }
                }
                let accent = glyph(color, .square, type: type)
                let quiet = ArtworkFrame(owner: owner, data: accent, imageLabels: ["no dot"])
                check(quiet?.data == accent && quiet?.mark == nil && quiet?.presentation().image?.isTemplate == false,
                      "A clear must preserve unrelated colored details.")
            }
        }
        let count = ArtworkFrame(owner: weChat, data: glyph(red, .hollow, type: .png),
                                 buttonLabels: ["no red dot"], imageLabels: ["badge 4"])
        check(count?.mark == .embeddedCount("4") && count?.presentation().image != nil,
              "Clearing a dot must leave an independently verified number intact.")
    }

    private static func checkDotHistory() {
        for (owner, color, mark, label, contrary) in [
            (chat, blue, ArtworkMark.blueDot, "blue dot", "red dot"),
            (codex, blue, .blueDot, "蓝点", "红点"),
            (weChat, red, .redDot, "红点", "蓝点")
        ] {
            let disk = glyph(color, .disk, type: .png)
            let reencoded = glyph(color, .disk, type: .tiff)
            let accent = glyph(color, .square, type: .png)
            var history = EmbeddedBadgeHistory()
            var previous: ArtworkFrame?
            func sample(_ data: Data?, button: [String] = [], image: [String] = []) -> ArtworkFrame? {
                var disputed: ArtworkDispute?
                let frame = ArtworkFrame(owner: owner, data: data, buttonLabels: button, imageLabels: image,
                                         previous: previous, disputedPixels: { disputed = $0 })
                previous = history.verified(frame, disputedPixels: disputed)
                return previous
            }
            let opaque = glyph(color, .disk, type: .png, opaque: true)
            let alternate = glyph(color, .disk, type: .tiff, opaque: true)
            let unknown = sample(opaque)
            check(unknown?.data == opaque && unknown?.mark == nil,
                  "Opaque artwork alone established a status for \(owner).")
            check(sample(opaque, button: [label])?.mark == mark && sample(opaque, image: ["no dot"]) == nil,
                  "A labeled disk on opaque artwork survived a clear for \(owner).")
            previous = nil
            check(sample(alternate) == nil && sample(opaque, button: [label])?.mark == mark,
                  "Reopening must respect a clear until the app confirms the disk for \(owner).")
            check(sample(nil, button: ["无状态点"]) == nil && sample(opaque) == nil,
                  "A label-only clear lost the last opaque disk for \(owner).")
            let soft = glyph(color, .softDisk, type: .png, opaque: true)
            check(sample(soft, button: [label])?.mark == mark && sample(soft, button: ["no dot"]) == nil &&
                  sample(soft) == nil, "A faint rim on an opaque disk defeated the clear for \(owner).")
            for shape in [Shape.square, .isolatedPixel, .outline, .hollow, .noGlyph, .multicolor] {
                let art = glyph(color, shape, type: .png, opaque: true)
                check(sample(art, button: ["no dot"])?.data == art,
                      "A clear removed ordinary opaque \(shape) artwork for \(owner).")
            }
            history = EmbeddedBadgeHistory()
            previous = nil
            check(!history.hasEvidence && sample(disk)?.mark == mark && history.hasEvidence,
                  "Only a sampled disk should establish initial history for \(owner).")
            check(sample(disk, button: ["no dot"]) == nil && history.hasEvidence,
                  "A clear must reject the cached disk for \(owner).")
            check(sample(disk) == nil && sample(nil) == nil && sample(reencoded) == nil,
                  "Lost labels or re-encoding revived a cleared disk for \(owner).")
            check(sample(disk, image: [label])?.mark == mark && sample(disk)?.mark == mark,
                  "A new matching label must restore even identical pixels for \(owner).")
            check(sample(nil, button: ["no dot"]) == nil && sample(disk) == nil,
                  "A label-only clear must veto the last sampled disk for \(owner).")
            check(sample(accent)?.data == accent && sample(disk)?.mark == mark,
                  "Preserve unrelated colors and allow a new disk after a redraw for \(owner).")
            check(sample(nil) == nil && sample(nil, image: ["无状态点"]) == nil && sample(reencoded) == nil,
                  "An image gap before a label-only clear revived the old disk for \(owner).")
            check(sample(disk, image: ["no dot"]) == nil && sample(nil, button: [label])?.mark == mark &&
                  sample(reencoded)?.mark == mark,
                  "An explicit positive without pixels must confirm the next identical disk for \(owner).")
            check(sample(disk, button: [label])?.mark == mark && sample(Data([0]), button: ["no dot"]) == nil &&
                  sample(disk) == nil,
                  "An unreadable image must not erase a clear for \(owner).")
            let plain = raster(.png) { x, y in x == y ? black : clear }
            check(sample(plain, button: ["no dot"])?.data == plain && history.hasEvidence == (owner == weChat),
                  "Only a count-eligible plain glyph needs a digest for \(owner).")
            check(sample(disk)?.mark == mark,
                  "A fresh monochrome glyph must allow a later disk for \(owner).")
            history = EmbeddedBadgeHistory()
            previous = nil
            check(sample(disk, button: [label], image: [contrary]) == nil && sample(disk) == nil,
                  "Losing conflicting labels revived a disputed first disk for \(owner).")
            check(sample(glyph(color, .softDisk, type: .png))?.mark == mark,
                  "A different disk must recover without an explicit label for \(owner).")
            if owner == weChat {
                check(sample(disk, button: ["no dot"]) == nil && sample(disk, image: ["badge 4"]) == nil,
                      "A numeric label must not confirm a cleared red dot.")
                let stamp = glyph(red, .hollow, type: .png)
                check(sample(stamp, button: ["no dot"], image: ["badge 4"])?.mark == .embeddedCount("4"),
                      "A verified number must replace a cleared dot.")
                check(sample(nil, button: ["no dot"]) == nil &&
                      sample(stamp, image: ["badge 4"])?.mark == .embeddedCount("4"),
                      "Clearing a dot without pixels must leave a verified number intact.")
                check(sample(stamp, image: ["badge 5"]) == nil && sample(nil, image: [label])?.mark == mark &&
                      sample(stamp, image: [label, "badge 5"]) == nil && sample(stamp) == nil,
                      "A dot label cannot resolve a dispute about unchanged digits.")
            }
        }
    }

    private static func checkLabels() {
        for labels in [[], [""], ["WeChat"], ["ChatGPT", "0"], ["●"], ["syncing"]] {
            check(ArtworkMark.permitsAlternateArtwork(after: labels), "A neutral label blocked verified artwork.")
        }
        for (owner, labels) in [(codex, [" No Blue Dot\n"]), (weChat, ["无红点"]), (chat, ["No status dot"]),
                                (weChat, ["红点", "No dot"]), (codex, ["🔵", "红色圆点"]),
                                (codex, ["red dot"]), (weChat, ["蓝点"])] {
            check(ArtworkFrame(owner: owner, data: nil, buttonLabels: labels) == nil &&
                  !ArtworkMark.permitsAlternateArtwork(after: labels),
                  "An explicit clear, conflict or wrong color could be replaced by an alternate dot.")
        }
        for owner in [chat, codex, weChat, other, "com.tencent.qq"] {
            for text in ["🔵", "  Blue Dot\n", "蓝色圆点", "蓝点"] {
                let expected: ArtworkMark? = owner == chat || owner == codex ? .blueDot : nil
                check(ArtworkMark.dot(in: [text], owner: owner) == expected, "Wrong blue label owner.")
            }
            for text in ["🔴", " RED DOT ", "红点", "红色圆点"] {
                check(ArtworkMark.dot(in: [text], owner: owner) == (owner == weChat ? .redDot : nil), "Wrong red label owner.")
            }
            for ambiguous in [[], [""], ["●"], ["•"], ["7"], ["syncing"], ["blue dot", "红点"],
                              ["blue dot", "No blue dot"], ["红点", "无红点"], ["红色圆点", "No dot"],
                              ["blue dot", "无状态点"], ["red dot", "No status dot"],
                              ["red dot 4"], ["not a blue dot"], [String(repeating: " ", count: 33) + "🔵"]] {
                check(ArtworkMark.dot(in: ambiguous, owner: owner) == nil, "Accepted an ambiguous label.")
            }
        }
        check(ArtworkMark.dot(in: ["0", "blue dot"], owner: codex) == .blueDot,
              "A numeric field says nothing about an independent blue status.")
        check(ArtworkMark.dot(in: ["0", "red dot"], owner: weChat) == .redDot,
              "A red dot can coexist with zero countable messages.")
        let plain = glyph(gray, .disk, type: .png)
        func imageMark(_ labels: [String], owner: String) -> ArtworkMark? {
            ArtworkFrame(owner: owner, data: plain, imageLabels: labels)?.mark
        }
        for raw in ["3", "0", "badge 0", "badge 00", "badge 01", "badge 100", "badge 4++", "badge: -2",
                    "badge: 1.5", "badge ９", "badge: +4", "badge 7 tasks", "角标：•", "  ",
                    "badge 8" + String(repeating: " ", count: 41)] {
            check(imageMark([raw], owner: weChat) == nil, "Accepted invalid embedded text \(raw).")
        }
        for (labels, count) in [(["badge 1"], "1"), (["Badge: 5", "角标 5"], "5"),
                                (["  角标：99+  ", "red dot"], "99+"), (["Badge 4+"], "4+")] {
            let mark = imageMark(labels, owner: weChat)
            check(mark == .embeddedCount(count), "Explicit embedded badge lost in mixed labels.")
            check(!StatusArtwork(image: nil, mark: mark).needsDot, "An embedded count was mistaken for a separate dot.")
            for owner in [chat, codex, other, meter] {
                check(imageMark(labels, owner: owner) == nil, "Ineligible embedded count.")
            }
        }
        let mixed = ["red dot", "badge 7"]
        let redPixels = glyph(red, .disk, type: .png)
        let frame = ArtworkFrame(owner: weChat, data: redPixels, imageLabels: mixed)
        check(frame?.bitmap?.coloredDot == .redDot && ArtworkMark.dot(in: mixed, owner: weChat) == .redDot,
              "Expected a visible dot and an explicit text signal in the mixed frame.")
        check(frame?.mark == .redDot && frame?.presentation().needsDot == false,
              "A solid dot cannot stand in for a number even if a label still says badge 7.")
        let stamped = ArtworkFrame(owner: weChat, data: plain, imageLabels: ["badge 2"])
        check(stamped?.mark == .embeddedCount("2"), "Trust explicit image badge labels.")
        let relabeled = ArtworkFrame(owner: weChat, data: plain, buttonLabels: ["badge 2"], previous: stamped)
        check(relabeled != nil && relabeled?.mark == nil,
              "New signal must replace an old mark even when the raster is unchanged.")
        check(ArtworkFrame(owner: weChat, data: nil, imageLabels: ["badge 2"]) == nil,
              "No image means no embedded badge.")
        check(ArtworkFrame(owner: weChat, data: nil, buttonLabels: ["红点"])?.presentation().needsDot == true,
              "Explicit status without pixels still needs its own dot.")
        check(ArtworkFrame(owner: codex, data: nil, buttonLabels: ["红点", "99"]) == nil,
              "ChatGPT can never acquire a synthesized red dot from text or a number.")
        check(ArtworkFrame(owner: weChat, data: Data(), imageLabels: ["红点"]) == nil,
              "A malformed image response must fall back without a stale mark.")
        for pair in [["badge 3", "badge 4"], ["badge 3", "badge 3+"],
                     ["badge 3", "角标：0"], ["Badge: 0", "badge 3"],
                     ["badge 3", "角标：０"], ["badge 3", "badge 100"],
                     ["badge 3", "角标： ０"], ["Badge:  4", "badge 3"],
                     ["badge 3", "Badge:0"], ["Badge:\t0", "badge 3"], ["badge 3", "角标: 0"],
                     ["Badge：０", "badge 3"], ["badge 3", "Badge:\u{a0}0"],
                     ["badge 3", "Badge\t0"], ["角标　０", "badge 3"],
                     ["badge 3", "Badge\u{a0}4"], ["角标  ： 0", "badge 3"]] {
            for previous in [nil, stamped] {
                check(ArtworkFrame(owner: weChat, data: plain, imageLabels: pair, previous: previous) == nil,
                      "Do not show disputed numeric artwork as a plain glyph or a confirmed count: \(pair).")
            }
            check(ArtworkFrame(owner: weChat, data: redPixels, imageLabels: pair)?.mark == .redDot,
                  "Conflicting counts cannot override a verified solid disk.")
        }
        check(imageMark(["badge 3", "角标：３"], owner: weChat) == .embeddedCount("3"),
              "A duplicate field in full-width characters agrees with an explicit count.")
        check(imageMark(["badge 3", "badges 0", "角标数 0", "badge0"], owner: weChat) == .embeddedCount("3"),
              "Only a complete badge prefix with a separator can contradict a numeric stamp.")
        for raw in ["badge 100", "角标：９"] {
            check(ArtworkFrame(owner: weChat, data: plain, imageLabels: [raw]) == nil,
                  "An unsupported numeric stamp must not pass through as plain artwork.")
        }
        check(ArtworkFrame(owner: weChat, data: plain, imageLabels: ["badge 0"])?.bitmap != nil,
              "An explicit zero alone should preserve the plain glyph.")
        for label in ["blue dot", "🔴", "0", "5++", "-1", "4%", String(repeating: "9", count: 80)] {
            check(BadgeTotal.display([weChat: label, chat: "12", codex: "8"]) == nil, "Invalid unread total.")
        }
        check(BadgeTotal.display([weChat: "9+", "com.tencent.qq": "8", chat: "42"]) == "17+", "Lower bound lost.")
        check(BadgeTotal.display([weChat: "99", "com.tencent.qq": "1"]) == "99+", "Total did not saturate.")
    }

    private static func checkBadgeHistory() {
        let bytes = glyph(gray, .disk, type: .png)
        let alternate = glyph(gray, .disk, type: .tiff)
        func stamp(_ value: String?, data: Data = bytes, owner: String? = nil) -> ArtworkFrame? {
            ArtworkFrame(owner: owner ?? weChat, data: data, imageLabels: value.map { ["badge \($0)"] } ?? [])
        }
        var history = EmbeddedBadgeHistory()
        let two = stamp("2"), three = stamp("3")
        check(history.verified(two)?.mark == .embeddedCount("2") && history.hasEvidence,
              "Lost a fresh stamped image or its digest.")
        check(history.verified(two)?.mark == .embeddedCount("2"), "An identical reading must stay usable.")
        check(history.verified(three) == nil && history.hasEvidence, "Reused earlier pixels for a changed count.")
        check(history.verified(nil) == nil && history.verified(three) == nil,
              "One missed sample let a stale stamp return.")
        check(history.verified(two) == nil, "Returning to an earlier label cannot resolve conflicting pixels.")
        check(history.verified(stamp("3", data: alternate)) == nil, "Re-encoding is not a redraw.")
        let fresh = glyph(gray, .square, type: .png)
        check(history.verified(stamp("3", data: fresh))?.mark == .embeddedCount("3"),
              "Fresh pixels should restore the live number.")
        check(history.verified(stamp(nil, data: fresh)) == nil, "Removing a label exposed the old number.")
        check(history.verified(stamp(nil, data: fresh)) == nil, "Repeated missing labels exposed the old number.")
        check(history.verified(stamp(nil))?.bitmap != nil, "Fresh plain artwork failed to recover.")
        check(history.verified(stamp("99+")) == nil, "Changing metadata alone cannot stamp a plain image.")
        check(history.verified(stamp("3", owner: "com.tencent.qq"))?.mark == .embeddedCount("3"),
              "One owner's history leaked to another owner.")
        history = EmbeddedBadgeHistory()
        check(history.verified(three)?.mark == .embeddedCount("3"), "A new session inherited old evidence.")
        for labels in [["badge 3", "badge 0"], ["角标：３"]] {
            history = EmbeddedBadgeHistory()
            var disputed: ArtworkDispute?
            let first = ArtworkFrame(owner: weChat, data: bytes, imageLabels: labels,
                                     disputedPixels: { disputed = $0 })
            check(history.verified(first, disputedPixels: disputed) == nil, "Displayed a disputed first stamp.")
            check(history.verified(nil) == nil && history.verified(stamp(nil)) == nil,
                  "Losing the first stamp's labels exposed the disputed pixels.")
            check(history.verified(stamp(nil, data: alternate)) == nil && history.verified(three) == nil,
                  "Re-encoding or relabeling cleared the dispute without a redraw.")
            check(history.verified(stamp(nil, data: fresh))?.bitmap != nil,
                  "Changed plain artwork stayed hidden after an initial dispute.")
        }
    }

    private static func checkPins() {
        let own = "local.tuckbar.MenuDrawer"
        var pins = MenuBarPins(saved: ["", "bad id", own, other, other, meter, "com.apple.example",
                                        "com.surteesstudios.Bartender", chat])
        check(pins.saved == [chat, other] && pins.groupState == .mixed, "Sanitize saved pin identifiers.")
        pins.toggleLiveApps()
        check(pins.groupState == .on && pins.identifiers == [chat, codex, weChat, other], "Complete mixed group.")
        let running: Set<String> = [chat, weChat, other, meter, own, "example.hide", "com.apple.test"]
        let plan = pins.filter(requested: running.union(["example.gone"]), running: running, ownID: own)
        check(plan.hidden == ["example.hide"] && plan.allowed.isDisjoint(with: plan.hidden), "Wrong hidden set.")
        check(plan.allowed.isSuperset(of: [chat, codex, weChat, other, meter, own]), "Lost a native or relaunch exception.")
        pins = MenuBarPins(saved: pins.saved)
        pins.toggleLiveApps()
        check(pins.saved == [other] && pins.groupState == .off, "Clearing the group removed an independent pin.")
        pins.toggle(meter)
        check(pins.keepsVisible(meter) && pins.saved == [other], "iStat must stay native without saving a pin.")
        pins.toggle(other)
        check(pins.saved.isEmpty, "Last pin failed to clear.")
    }

    static func main() {
        checkImageSources()
        checkDecoding()
        checkGrayLabels()
        checkDots()
        checkFractionalDots()
        checkTinyBlocks()
        checkEmbeddedDots()
        checkDotHistory()
        checkLabels()
        checkBadgeHistory()
        checkPins()
        for failure in failures { print("FAIL \(failure)") }
        if !failures.isEmpty { exit(1) }
        print("Status artwork passed \(checks) checks.")
    }
}
