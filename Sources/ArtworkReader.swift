import AppKit
import ApplicationServices

/// Read just the verified extra and its own immediate image. Menus, windows,
/// documents and screen content are outside this reader's scope.
enum ArtworkReader {
    typealias Frame = ArtworkFrame

    static func read(_ item: MenuItemRef, previous: Frame?, deadline: DispatchTime,
                     ticket: Progress, allowAlias: Bool, extras: inout [pid_t: [MenuItemRef]],
                     disputedPixels: (ArtworkDispute) -> Void = { _ in }) -> Frame? {
        func current() -> Bool { !ticket.isCancelled && DispatchTime.now() < deadline }
        func valid(_ element: AXUIElement) -> Bool {
            var pid: pid_t = 0
            return current() && AXUIElementGetPid(element, &pid) == .success && pid == item.pid &&
                AXUIElementSetMessagingTimeout(element, 0.065) == .success
        }
        func fields(_ el: AXUIElement, _ keys: [String]) -> [AnyObject]? {
            var raw: CFArray?
            guard valid(el), AXUIElementCopyMultipleAttributeValues(el, keys as CFArray, [], &raw) == .success,
                  let values = raw as? [AnyObject], values.count == keys.count else { return nil }
            return values
        }
        func attribute(_ el: AXUIElement, _ name: String, limit: Int, onConflict: () -> Void) -> AnyObject? {
            var count = 0, values: CFArray?
            guard valid(el) else { return nil }
            let status = AXUIElementGetAttributeValueCount(el, name as CFString, &count)
            if status == .attributeUnsupported || status == .noValue { return [] as NSArray }
            // A custom control can expose one scalar Data value instead of
            // AppKit's one-element array. Never retry a busy or stale owner.
            if name == "AXImageData", status == .illegalArgument || (status == .success && count == 0) {
                guard current() else { return nil }
                var scalar: CFTypeRef?
                let result = AXUIElementCopyAttributeValue(el, name as CFString, &scalar)
                if result == .noValue || result == .attributeUnsupported { return [] as NSArray }
                guard result == .success, let scalar else { return nil }
                return scalar
            }
            guard status == .success else { return nil }
            // A reported oversized list is already a conflict. Do not
            // copy it, but still honor a clear on the verified button.
            guard (0...limit).contains(count) else { onConflict(); return nil }
            if count == 0 { return [] as NSArray }
            guard current(), AXUIElementCopyAttributeValues(el, name as CFString, 0, count, &values) == .success
            else { return nil }
            guard let values, CFArrayGetCount(values) == count else { onConflict(); return nil }
            return values
        }
        guard current(), let button = MenuItems.artworkButton(item) else { return nil }
        let id = item.bundleID
        let acceptsDot = MenuBarPins.liveApps.contains(id)
        let keys = [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute, kAXHelpAttribute, "AXStatusLabel"]
        func readButtonLabels() -> [String] {
            acceptsDot ? (fields(button, keys) ?? []).compactMap { $0 as? String } : []
        }
        // A malformed or conflicting image cannot provide artwork. An
        // explicit clear on the verified button still applies to its last disk.
        func rejectImage() {
            guard current(), acceptsDot else { return }
            let labels = readButtonLabels()
            guard current(), !ArtworkMark.permitsAlternateArtwork(after: labels),
                  ArtworkMark.dot(in: labels, owner: id) == nil else { return }
            disputedPixels(.dot(nil))
        }
        func image(_ element: AXUIElement) -> ArtworkPayload? {
            let raw = attribute(element, "AXImageData", limit: 1, onConflict: rejectImage)
            return ArtworkPayload.checked(raw, onConflict: rejectImage)
        }

        guard let direct = image(button),
              let children = attribute(button, kAXChildrenAttribute, limit: 8,
                                       onConflict: rejectImage) as? [AnyObject] else { return nil }
        var images: [AXUIElement] = []
        for raw in children {
            guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { rejectImage(); return nil }
            let child = raw as! AXUIElement
            guard let info = fields(child, [kAXRoleAttribute, kAXHiddenAttribute]) else { return nil }
            guard let role = info[0] as? String else { rejectImage(); return nil }
            if role == kAXImageRole {
                guard !CFEqual(child, button), ClassicMenu.optionalField(info[1], as: Bool.self),
                      info[1] as? Bool != true else { rejectImage(); return nil }
                images.append(child)
            }
        }
        guard let payload = ArtworkPayload.resolve(button: direct, imageChildren: images, read: image,
                                                  onConflict: rejectImage) else { return nil }
        let source = images.first
        let bytes = payload.bytes
        let buttonLabels = readButtonLabels()
        let imageLabels: [String]
        if let source {
            imageLabels = (acceptsDot || BadgeTotal.eligible(id))
                ? (fields(source, keys) ?? []).compactMap { $0 as? String } : []
        } else {
            imageLabels = []
        }
        guard current() else { return nil }
        var disputed: ArtworkDispute?
        let frame = Frame(owner: id, data: bytes, buttonLabels: buttonLabels,
                          imageLabels: imageLabels, previous: previous, disputedPixels: { disputed = $0 })
        guard current() else { return nil }
        if let disputed { disputedPixels(disputed) }
        if bytes == nil && frame == nil {
            // An app can expose a second AX representation of its native
            // button. A single matching stable ID on BOTH sides is required.
            // Never replace the click handle or guess by order or app name.
            guard allowAlias, source == nil, !item.isSupplementary, !item.identifier.isEmpty,
                  ArtworkMark.permitsAlternateArtwork(after: buttonLabels) else { return nil }
            if extras[item.pid] == nil {
                let remaining = Double(deadline.uptimeNanoseconds - min(deadline.uptimeNanoseconds,
                                                                       DispatchTime.now().uptimeNanoseconds)) / 1e9
                extras[item.pid] = MenuItems.supplementaryItems(for: [item.pid: id], skipping: [],
                                                               budget: min(0.12, remaining), requireComplete: true)
            }
            guard current(), let match = item.replacement(in: extras[item.pid] ?? []) else { return nil }
            return read(match, previous: previous, deadline: deadline, ticket: ticket,
                        allowAlias: false, extras: &extras, disputedPixels: disputedPixels)
        }
        return frame
    }
}
