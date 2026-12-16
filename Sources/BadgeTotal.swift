enum BadgeTotal {
    // A task, synchronization or profile indicator in an arbitrary app is
    // not an unread message. Only messaging clients opt into this feature.
    static let messagingIDs: Set<String> = [
        "com.tencent.xinWeChat", "com.tencent.qq", "com.tencent.WeWorkMac",
        "org.telegram.desktop", "ru.keepcoder.Telegram", "org.whispersystems.signal-desktop",
        "net.whatsapp.WhatsApp", "com.tinyspeck.slackmacgap", "com.hnc.Discord",
        "com.bytedance.feishu", "com.alibaba.DingTalkMac"
    ]

    static func eligible(_ id: String) -> Bool { messagingIDs.contains(id) }

    static func counts(_ input: [String: String]) -> [String: String] {
        var good = [String: String]()
        for (id, raw) in input where eligible(id) {
            let value = raw.hasSuffix("+") ? String(raw.dropLast()) : raw
            guard !value.isEmpty, value.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  let number = Int(value), number > 0 else { continue }
            good[id] = number > 99 ? "99+" : String(number) + (raw.hasSuffix("+") ? "+" : "")
        }
        return good
    }

    static func display(_ values: [String: String]) -> String? {
        var sum = 0
        var minimum = false
        for value in counts(values).values {
            let digits = value.hasSuffix("+") ? String(value.dropLast()) : value
            guard let number = Int(digits), number > 0 else { continue }
            if number > 99 || sum + number > 99 { return "99+" }
            sum += number
            minimum = minimum || value.hasSuffix("+")
        }
        if sum > 0 { return String(sum) + (minimum ? "+" : "") }
        return nil
    }
}
