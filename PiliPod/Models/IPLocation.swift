import Foundation

enum IPLocation {
    static func displayName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return L10n.string("未知") }

        let prefixes = ["IP属地：", "IP属地:", "ip属地：", "ip属地:"]
        for prefix in prefixes where trimmed.hasPrefix(prefix) {
            let value = String(trimmed.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? L10n.string("未知") : value
        }

        return trimmed
    }
}

struct CommentLocationPage: Codable {
    struct Entry: Codable {
        struct Control: Codable {
            let location: String?
        }

        let rpid: Int64
        let reply_control: Control?
    }

    let root: Entry?
    let replies: [Entry]?

    var locations: [Int64: String] {
        var result: [Int64: String] = [:]
        for entry in [root].compactMap({ $0 }) + (replies ?? []) {
            if let location = entry.reply_control?.location, !location.isEmpty {
                result[entry.rpid] = location
            }
        }
        return result
    }
}
