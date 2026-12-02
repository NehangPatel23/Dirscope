import Foundation

enum MailboxPreview {
    static let maxMessages = 200
    static let maxBytes = 8 * 1024 * 1024

    static func isMailbox(fileName: String, isDirectory: Bool) -> Bool {
        guard isDirectory else { return false }
        return URL(fileURLWithPath: fileName).lastPathComponent.lowercased().hasSuffix(".mbox")
            || fileName.lowercased().hasSuffix(".mbox")
    }

    static func isMboxFile(fileName: String) -> Bool {
        let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        return ext == "mbox"
    }

    struct ParsedMailbox: Equatable {
        let messages: [Data]
        let truncated: Bool
    }

    static func parseMessages(from data: Data) -> ParsedMailbox? {
        guard let text = String(data: data.prefix(maxBytes), encoding: .utf8)
            ?? String(data: data.prefix(maxBytes), encoding: .isoLatin1) else {
            return nil
        }

        let pattern = #"(?m)^From "#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return nil }

        var messages: [Data] = []
        messages.reserveCapacity(min(matches.count, maxMessages))
        for index in 0..<matches.count {
            guard messages.count < maxMessages else { break }
            let start = matches[index].range.location
            let end = index + 1 < matches.count ? matches[index + 1].range.location : nsText.length
            let slice = nsText.substring(with: NSRange(location: start, length: end - start))
            if let messageData = slice.data(using: .utf8) ?? slice.data(using: .isoLatin1) {
                messages.append(messageData)
            }
        }

        let truncated = data.count > maxBytes || matches.count > maxMessages
        return ParsedMailbox(messages: messages, truncated: truncated)
    }

    static func summary(from parsed: ParsedMailbox, fileName: String) -> String {
        var lines = [fileName, "", "\(parsed.messages.count) message\(parsed.messages.count == 1 ? "" : "s")"]
        if parsed.truncated {
            lines.append("(mailbox truncated at \(maxMessages) messages / \(maxBytes / 1024 / 1024) MB)")
        }
        return lines.joined(separator: "\n")
    }
}