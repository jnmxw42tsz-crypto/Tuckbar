import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Accessibility can return a scalar or an indexed image. An empty array
/// means the control has no image here. A failed or malformed read is nil.
struct ArtworkPayload {
    let bytes: Data?

    init?(_ raw: AnyObject) {
        let data: NSData
        if let scalar = raw as? NSData {
            data = scalar
        } else if let values = raw as? NSArray {
            if values.count == 0 { bytes = nil; return }
            guard values.count == 1, let only = values.firstObject as? NSData else { return nil }
            data = only
        } else { return nil }
        guard (1...StatusBitmap.maximumBytes).contains(data.length) else { return nil }
        bytes = data as Data
    }

    /// Unavailable reads supply no evidence. A completed but conflicting
    /// response still allows the verified button to withdraw its old dot.
    static func checked(_ raw: AnyObject?, onConflict: () -> Void) -> Self? {
        guard let raw else { return nil }
        guard let image = Self(raw) else { onConflict(); return nil }
        return image
    }

    /// Never choose between siblings. When both representations supply
    /// pixels, the child's labels can describe the button only if they agree.
    static func resolve<Child>(button: Self, imageChildren: [Child], read: (Child) -> Self?,
                               onConflict: () -> Void = {}) -> Self? {
        guard imageChildren.count <= 1 else { onConflict(); return nil }
        guard let child = imageChildren.first else { return button }
        guard let image = read(child) else { return nil }
        guard button.bytes == nil || image.bytes == button.bytes else { onConflict(); return nil }
        return image
    }
}

/// A colored status carries no numeric meaning. Only an explicit label on
/// the image itself can attest to a number already drawn into its pixels.
enum ArtworkMark: Equatable {
    case blueDot, redDot, embeddedCount(String)

    private static func dotSignals(in labels: [String]) -> (blue: Bool, red: Bool, clear: Bool) {
        let values = Set(labels.filter { $0.utf16.count <= 32 }.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        })
        let blue = !values.isDisjoint(with: ["🔵", "blue dot", "蓝点", "蓝色圆点"])
        let red = !values.isDisjoint(with: ["🔴", "red dot", "红点", "红色圆点"])
        let clear = !values.isDisjoint(with: [
            "no dot", "no status dot", "no blue dot", "no red dot", "无状态点", "无红点", "无蓝点",
            "无红色圆点", "无蓝色圆点"
        ])
        return (blue, red, clear)
    }

    // A direct clear or a conflicting color must veto a stale positive
    // from another representation of this button.
    static func permitsAlternateArtwork(after labels: [String]) -> Bool {
        let signal = dotSignals(in: labels)
        return !signal.blue && !signal.red && !signal.clear
    }

    static func dot(in labels: [String], owner: String) -> Self? {
        let (blue, red, clear) = dotSignals(in: labels)
        guard blue != red, !clear else { return nil }
        switch owner {
        case "com.openai.codex", "com.openai.chat": return blue ? .blueDot : nil
        case "com.tencent.xinWeChat": return red ? .redDot : nil
        default: return nil
        }
    }

    static func embedded(in labels: [String], owner: String) -> (mark: Self?, conflict: Bool) {
        guard BadgeTotal.eligible(owner) else { return (nil, false) }
        var count: String?
        var mark: Self?
        for raw in labels where raw.utf16.count <= 40 {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            // A title or a number on the parent button is not evidence that
            // its image contains a badge. Require an explicit image label.
            guard let prefix = ["badge", "角标"].first(where: text.hasPrefix) else { continue }
            // A tab, nonbreaking space or full-width space can separate a
            // second, conflicting count from its label. Never match "badge3".
            let suffix = text.dropFirst(prefix.count)
            let field = suffix.trimmingCharacters(in: .whitespaces)
            let colon = field.first == ":" || field.first == "："
            guard colon || field.count < suffix.count else { continue }
            let value = colon ? field.dropFirst().trimmingCharacters(in: .whitespaces) : field
            // Even an unsupported stamp can contradict a second field or
            // expose a number as plain artwork after the Dock badge clears.
            let folded = value.folding(options: .widthInsensitive, locale: nil)
            let digits = folded.hasSuffix("+") ? folded.dropLast() : folded[...]
            guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { continue }
            if let count, count != folded { return (nil, true) }
            count = folded
            if value == folded, digits.count <= 2, let n = Int(digits), n > 0, String(n) == digits {
                mark = .embeddedCount(value)
            }
        }
        return (mark, mark == nil && count != nil && count != "0")
    }
}

/// Validated small raster only. Never ask AppKit to open arbitrary file types
/// or keep a reference to the producing app's accessibility element here.
struct StatusBitmap {
    static let maximumBytes = 512 * 1024
    let pixels: CGImage
    let template: Bool
    let coloredDot: ArtworkMark?
    fileprivate let neutralGlyph: Bool
    fileprivate let dotCandidate: Bool
    fileprivate let badgeFingerprint: Int?

    init?(_ bytes: Data, owner: String) {
        guard !bytes.isEmpty, bytes.count <= Self.maximumBytes,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              type == UTType.png.identifier || type == UTType.tiff.identifier,
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int,
              let h = info[kCGImagePropertyPixelHeight] as? Int,
              (8...512).contains(w), (8...256).contains(h), w <= h * 6, h <= w * 3,
              (info[kCGImagePropertyOrientation] as? Int ?? 1) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width == w, image.height == h,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                     bytesPerRow: w * 4, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        defer { withExtendedLifetime(bitmap) {} }
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var dark = true, light = true, clear = false, visible = false, grayscale = true
        var minX = w, maxX = -1, minY = h, maxY = -1, ink = 0, spot = 0, otherColor = 0
        var darkestInk = 255, lightestInk = 0
        var weight = 0, weightedX = 0, weightedY = 0, leastAlpha = 255, peakAlpha = 0
        let chat = owner == "com.openai.codex" || owner == "com.openai.chat"
        let weChat = owner == "com.tencent.xinWeChat"
        func isSpot(at offset: Int, fadedEdge: Bool = false) -> Bool {
            let alpha = Int(data[offset + 3])
            guard alpha >= 96 else { return false }
            // The bitmap stores premultiplied RGB. Compare the original
            // color so antialiased edges agree with the center of the dot.
            let r = (Int(data[offset]) * 255 + alpha / 2) / alpha
            let g = (Int(data[offset + 1]) * 255 + alpha / 2) / alpha
            let b = (Int(data[offset + 2]) * 255 + alpha / 2) / alpha
            // ChatGPT can use a cyan-blue disk beside the glyph. Require
            // the near-equal green and blue channels for that variant.
            let contrast = fadedEdge ? 24 : 56
            let cyanBlue = abs(b - g) <= 12 && min(b, g) - r >= (fadedEdge ? 24 : 86)
            return (chat && ((b - max(r, g) >= contrast && r - g <= 20) || cyanBlue)) ||
                (weChat && r - max(g, b) >= contrast && abs(g - b) <= max(30, r / 4))
        }
        for offset in stride(from: 0, to: w * h * 4, by: 4) {
            let a = Int(data[offset + 3])
            // Even a faint colored accent may already be the app's indicator.
            if a > 0 && grayscale {
                grayscale = data[offset] == data[offset + 1] && data[offset] == data[offset + 2]
            }
            if a < 32 { clear = true; continue }
            let r = Int(data[offset]), g = Int(data[offset + 1]), b = Int(data[offset + 2])
            dark = dark && max(r, g, b) <= 4
            light = light && min(r, g, b) >= a - 4
            if a < 96 { continue }
            visible = true
            guard chat || weChat else { continue }
            if (max(r, g, b) - min(r, g, b)) * 255 < 24 * a {
                ink += 1
                darkestInk = min(darkestInk, r)
                lightestInk = max(lightestInk, r)
                continue
            }
            if isSpot(at: offset) {
                let x = (offset / 4) % w, y = (offset / 4) / w
                minX = min(minX, x); minY = min(minY, y)
                maxX = max(maxX, x); maxY = max(maxY, y)
                weight += a
                weightedX += x * a
                weightedY += y * a
                leastAlpha = min(leastAlpha, a)
                peakAlpha = max(peakAlpha, a)
                spot += 1
            } else {
                otherColor += 1
            }
        }
        guard visible else { return nil }
        self.pixels = image
        self.template = clear && (dark || light)
        // Opaque grayscale artwork also needs the app's explicit color dot.
        // Only transparent black or white glyphs should use template tinting.
        self.neutralGlyph = grayscale
        // Describe an existing small round area against an otherwise neutral
        // glyph. This classification never paints pixels or invents a count.
        let dx = maxX - minX + 1, dy = maxY - minY + 1
        func filledSpot() -> Bool {
            // Fractional edges can add a row or column. Small hard disks
            // can also gain an entire row from a single pixel on each axis.
            let soft = peakAlpha - leastAlpha > 16
            let area = dx * dy
            guard spot * 100 >= area * 50, spot * 100 <= area * 95 else { return false }
            let cx = Double(weightedX) / Double(weight)
            let cy = Double(weightedY) / Double(weight)
            // A filled disk has no gaps closer to its center than its rim.
            // Compare both axes together to reject crosses and hollow marks.
            var outer = 0.0, gap = Double.infinity
            var unrelated = otherColor
            for y in minY...maxY {
                for x in minX...maxX {
                    let u = Double(x) - cx, v = Double(y) - cy
                    let distance = u * u + v * v
                    let offset = (y * w + x) * 4
                    if isSpot(at: offset) {
                        outer = max(outer, distance)
                    } else {
                        gap = min(gap, distance)
                        // On an opaque background, a soft rim can blend into
                        // pale pixels of the same hue. Ignore them only inside
                        // the disk bounds. They never contribute to its shape.
                        if !clear, data[offset + 3] == 255, isSpot(at: offset, fadedEdge: true) {
                            unrelated -= 1
                        }
                    }
                }
            }
            guard unrelated <= 2 else { return false }
            if !soft && (spot * 100 < area * 60 || spot * 100 > area * 90) {
                // Require exact symmetry and radial separation for sparse
                // or nearly solid masks. Include the first outside row in
                // the gap test so clipped square corners do not suffice.
                let outside = Double(dx + 1) / 2
                return dx == dy && dx >= 5 && 2 * weightedX == (minX + maxX) * weight &&
                    2 * weightedY == (minY + maxY) * weight && outer < min(gap, outside * outside)
            }
            // Sampling also shifts the centroid of an opaque disk when it
            // falls between pixels. Keep exact ties out of symmetric masks.
            let offGrid = (2 * weightedX) % weight != 0 || (2 * weightedY) % weight != 0
            return soft || offGrid ? outer.squareRoot() <= gap.squareRoot() + 0.125 : outer < gap
        }
        let candidate = ink > spot && (!clear || otherColor <= 2) && spot >= 4 && minX * 2 >= w &&
            abs(dx - dy) <= max(1, dy / 4) && max(dx, dy) * 2 <= h && (minY + maxY) * 2 <= h * 3
        // A clear can contradict a disk on an opaque glyph. Require distinct
        // neutral tones there so a flat background alone cannot pass as ink.
        // Only a transparent image can establish a dot without a label.
        let disk = candidate && (clear || lightestInk - darkestInk >= 24) && filledSpot()
        coloredDot = clear && disk ? (chat ? .blueDot : .redDot) : nil
        // A tiny disk can rasterize to a solid block. Keep this weaker
        // shape restricted to transparent artwork with an explicit label.
        dotCandidate = disk ||
            (clear && candidate && min(dx, dy) >= 3 && max(dx, dy) <= 4 && spot == dx * dy)
        if BadgeTotal.eligible(owner) || dotCandidate {
            // A different encoding of the same pixels is not a redraw.
            var hasher = Hasher()
            hasher.combine(owner)
            hasher.combine(w)
            hasher.combine(h)
            hasher.combine(bytes: UnsafeRawBufferPointer(start: data, count: w * h * 4))
            badgeFingerprint = hasher.finalize()
        } else {
            badgeFingerprint = nil
        }
    }

    @MainActor func image() -> NSImage {
        let size = NSSize(width: pixels.width, height: pixels.height)
        let result = NSImage(cgImage: pixels, size: size)
        result.isTemplate = template
        return result
    }
}

struct StatusArtwork {
    let image: NSImage?
    let mark: ArtworkMark?
    private let neutralGlyph: Bool

    init(image: NSImage?, mark: ArtworkMark?, neutralGlyph: Bool = false) {
        self.image = image
        self.mark = mark
        self.neutralGlyph = neutralGlyph
    }

    /// A gray glyph can carry an explicit dot while retaining its original
    /// shading. Only the original black or white templates get tinted.
    var needsDot: Bool {
        (image == nil || image?.isTemplate == true || neutralGlyph) && (mark == .redDot || mark == .blueDot)
    }
}

/// A clear or a conflicting color can arrive while an image is unavailable.
/// Only the last disk on that button can be disputed without new pixels.
enum ArtworkDispute {
    case dot(Int?)
    case number(Int)
}

/// A single, verified button sample. Identical bytes may reuse a decoded
/// bitmap, but labels and status are evaluated anew on every reading.
struct ArtworkFrame {
    private let owner: String
    fileprivate let confirmsDot: Bool
    let data: Data?
    let bitmap: StatusBitmap?
    let mark: ArtworkMark?

    init?(owner: String, data: Data?, buttonLabels: [String] = [], imageLabels: [String] = [],
          previous: ArtworkFrame? = nil, disputedPixels: (ArtworkDispute) -> Void = { _ in }) {
        self.owner = owner
        self.data = data
        let labels = buttonLabels + imageLabels
        let label = ArtworkMark.dot(in: labels, owner: owner)
        confirmsDot = label != nil
        let cached = previous?.owner == owner && previous?.data == data
        let decoded = cached ? previous?.bitmap : data.flatMap { StatusBitmap($0, owner: owner) }
        // Hiding just the mark would leave the disputed disk in the image.
        // Preserve unrelated artwork, including verified numeric badges.
        if label == nil, decoded == nil || decoded?.dotCandidate == true,
           !ArtworkMark.permitsAlternateArtwork(after: labels) {
            disputedPixels(.dot(decoded?.badgeFingerprint))
            return nil
        }
        guard let decoded else {
            // A malformed image cannot establish a positive status.
            guard data == nil, let label else { return nil }
            bitmap = nil
            mark = label
            return
        }
        bitmap = decoded
        // A filled disk contains no digits. A newer positive count must
        // replace it even if the image label has not caught up yet.
        let dot = decoded.coloredDot ?? (decoded.dotCandidate ? label : nil)
        let embedded = ArtworkMark.embedded(in: imageLabels, owner: owner)
        // A disputed number must not slip through as unmarked artwork when
        // the Dock count clears. A verified solid dot has no number to hide.
        guard !embedded.conflict || dot != nil else {
            if let fingerprint = decoded.badgeFingerprint { disputedPixels(.number(fingerprint)) }
            return nil
        }
        mark = dot ?? embedded.mark ?? label
    }

    @MainActor func presentation() -> StatusArtwork {
        StatusArtwork(image: bitmap?.image(), mark: mark, neutralGlyph: bitmap?.neutralGlyph == true)
    }
}

/// Labels can change before an app redraws. Retain only digests per button,
/// even through missing samples and a Dock count clearing.
enum EmbeddedBadgeHistory {
    case empty
    case dot(Int, cleared: Bool)
    case image(Int, count: Int?)
    case disputedNumber(Int)

    init() { self = .empty }

    var hasEvidence: Bool {
        if case .empty = self { return false }
        return true
    }

    mutating func verified(_ frame: ArtworkFrame?, disputedPixels: ArtworkDispute? = nil) -> ArtworkFrame? {
        switch disputedPixels {
        case .number(let pixels):
            self = .disputedNumber(pixels)
            return nil
        case .dot(let pixels):
            if let pixels {
                switch self {
                case .disputedNumber(pixels), .image(pixels, .some): self = .disputedNumber(pixels)
                default: self = .dot(pixels, cleared: true)
                }
            } else if case .dot(let last, _) = self {
                self = .dot(last, cleared: true)
            }
            return nil
        case nil: break
        }
        guard let frame else { return nil }
        guard let bitmap = frame.bitmap else {
            if frame.confirmsDot, case .dot(let last, _) = self { self = .dot(last, cleared: false) }
            return frame
        }
        guard let pixels = bitmap.badgeFingerprint else {
            // A plain ChatGPT or Codex glyph is itself a verified redraw.
            self = .empty
            return frame
        }
        // A label alone cannot prove that digits were redrawn.
        let label: Int?
        if case let .embeddedCount(value) = frame.mark { label = value.hashValue } else { label = nil }
        switch self {
        case .disputedNumber(pixels): return nil
        case .dot(pixels, _) where label != nil:
            self = .disputedNumber(pixels)
            return nil
        case .dot(pixels, cleared: true) where !frame.confirmsDot: return nil
        case .image(pixels, let old) where old != label:
            self = .disputedNumber(pixels)
            return nil
        default:
            self = bitmap.dotCandidate && label == nil ? .dot(pixels, cleared: false) : .image(pixels, count: label)
            return frame
        }
    }
}
