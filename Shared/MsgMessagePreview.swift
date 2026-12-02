import Foundation

enum MsgMessagePreview {
    static let maxSourceStrings = 64
    static let maxBodyChars = 120_000

    static func isMsg(fileName: String) -> Bool {
        URL(fileURLWithPath: fileName).pathExtension.lowercased() == "msg"
    }

    struct Rendered: Equatable {
        let sourceStrings: [String]
        let formattedPlain: String
        let subject: String?
        let from: String?
        let to: String?
    }

    static func render(from data: Data, fileName: String) -> Rendered {
        let strings = harvestStrings(from: data)
        let subject = pickField(strings, prefixes: ["Subject", "Betreff", "Onderwerp"])
        let from = pickField(strings, prefixes: ["From", "Sender", "Von", "De"])
        let to = pickField(strings, prefixes: ["To", "An", "À", "Recipients"])

        var lines: [String] = [fileName, ""]
        if let subject { lines.append("Subject: \(subject)") }
        if let from { lines.append("From: \(from)") }
        if let to { lines.append("To: \(to)") }
        lines.append("")

        let body = pickBody(strings, excluding: [subject, from, to].compactMap { $0 })
        if body.isEmpty {
            lines.append(strings.prefix(12).joined(separator: "\n"))
            if strings.count > 12 {
                lines.append("")
                lines.append("… \(strings.count - 12) more extracted strings …")
            }
        } else {
            let capped = body.count > maxBodyChars
                ? String(body.prefix(maxBodyChars)) + "\n\n… body truncated …"
                : body
            lines.append(capped)
        }

        return Rendered(
            sourceStrings: Array(strings.prefix(maxSourceStrings)),
            formattedPlain: lines.joined(separator: "\n"),
            subject: subject,
            from: from,
            to: to
        )
    }

    private static func harvestStrings(from data: Data) -> [String] {
        var found: [String] = []
        var seen = Set<String>()

        func append(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 4, trimmed.count <= 4096 else { return }
            guard trimmed.range(of: #"[\p{L}\p{N}]"#, options: .regularExpression) != nil else { return }
            guard !seen.contains(trimmed) else { return }
            seen.insert(trimmed)
            found.append(trimmed)
        }

        // Printable ASCII runs
        var current = ""
        for byte in data {
            if (32...126).contains(byte) || byte == 9 || byte == 10 || byte == 13 {
                current.unicodeScalars.append(UnicodeScalar(byte))
            } else {
                if current.count >= 4 { append(current) }
                current = ""
            }
        }
        if current.count >= 4 { append(current) }

        // UTF-16LE runs
        let utf16Strings = extractUTF16LE(from: data)
        for s in utf16Strings { append(s) }

        found.sort { $0.count > $1.count }
        return found
    }

    private static func extractUTF16LE(from data: Data) -> [String] {
        var results: [String] = []
        var index = 0
        while index + 4 <= data.count {
            var run: [UInt16] = []
            while index + 2 <= data.count {
                let lo = UInt16(data[index])
                let hi = UInt16(data[index + 1])
                let code = lo | (hi << 8)
                index += 2
                if code == 0 || code < 32 || code == 0xFFFD {
                    break
                }
                run.append(code)
                if run.count > 2048 { break }
            }
            if run.count >= 2 {
                let text = String(utf16CodeUnits: run, count: run.count)
                results.append(text)
            }
            if index < data.count, data[index] != 0 { index += 1 }
        }
        return results
    }

    private static func pickField(_ strings: [String], prefixes: [String]) -> String? {
        for s in strings {
            for prefix in prefixes {
                if s.hasPrefix(prefix + ":") {
                    return String(s.dropFirst(prefix.count + 1)).trimmingCharacters(in: .whitespaces)
                }
                if s.caseInsensitiveCompare(prefix) == .orderedSame, let next = strings.first(where: { $0 != s && $0.count < 256 }) {
                    return next
                }
            }
        }
        for s in strings where s.count <= 256 {
            for prefix in prefixes {
                if s.localizedCaseInsensitiveContains(prefix), s.count > prefix.count + 2 {
                    return s
                }
            }
        }
        return nil
    }

    private static func pickBody(_ strings: [String], excluding: [String]) -> String {
        let excluded = Set(excluding)
        let candidates = strings.filter { s in
            !excluded.contains(s) && s.count >= 40 && !s.hasPrefix("Microsoft") && !s.hasPrefix("MAPI")
        }
        return candidates.max(by: { $0.count < $1.count }) ?? ""
    }
}