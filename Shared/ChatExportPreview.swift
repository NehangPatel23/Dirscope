import Foundation

enum ChatExportPreview {
    static let maxPlainChars = 200_000
    static let maxSlackMessages = 500

    struct Rendered: Equatable {
        let formattedHTML: String
        let plainTranscript: String
        let kind: String
    }

    static func detectAndRender(from data: Data, fileName: String) -> Rendered? {
        if let slack = trySlackJSON(data, fileName: fileName) { return slack }
        if let whatsapp = tryWhatsAppText(data, fileName: fileName) { return whatsapp }
        return nil
    }

    static func isWhatsAppExport(fileName: String) -> Bool {
        let name = fileName.lowercased()
        return name.contains("whatsapp") || name.hasPrefix("chat") && name.hasSuffix(".txt")
    }

    private static func tryWhatsAppText(_ data: Data, fileName: String) -> Rendered? {
        guard let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1) else { return nil }

        let linePattern = #"(?m)^\d{1,2}/\d{1,2}/\d{2,4},? \d{1,2}:\d{2}(:\d{2})? (?:AM|PM)? - .+?: .+$"#
        guard let regex = try? NSRegularExpression(pattern: linePattern),
              regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil else {
            return nil
        }

        let capped = text.count > maxPlainChars
            ? String(text.prefix(maxPlainChars)) + "\n\n… transcript truncated …"
            : text

        let htmlBody = formatWhatsAppHTML(capped)
        return Rendered(formattedHTML: htmlBody, plainTranscript: capped, kind: "WhatsApp")
    }

    private static func formatWhatsAppHTML(_ text: String) -> String {
        let escaped = htmlEscape(text)
        let style = """
        body { font: 13px/1.45 -apple-system, BlinkMacSystemFont, sans-serif; margin: 16px 18px; white-space: pre-wrap; }
        @media (prefers-color-scheme: dark) { body { color: #f5f5f7; } }
        """
        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><style>\(style)</style></head>
        <body>\(escaped)</body></html>
        """
    }

    private static func trySlackJSON(_ data: Data, fileName: String) -> Rendered? {
        guard let root = try? JSONSerialization.jsonObject(with: data),
              let array = root as? [[String: Any]], !array.isEmpty else { return nil }

        let looksSlack = array.contains { row in
            row["text"] != nil && (row["user"] != nil || row["user_profile"] != nil || row["ts"] != nil)
        }
        guard looksSlack else { return nil }

        var lines: [String] = [fileName, ""]
        let shown = Array(array.prefix(maxSlackMessages))
        for row in shown {
            let user = (row["user"] as? String)
                ?? ((row["user_profile"] as? [String: Any])?["display_name"] as? String)
                ?? ((row["user_profile"] as? [String: Any])?["real_name"] as? String)
                ?? "unknown"
            let text = (row["text"] as? String) ?? ""
            let ts = row["ts"] as? String ?? ""
            lines.append("[\(ts)] \(user): \(text)")
        }
        if array.count > maxSlackMessages {
            lines.append("")
            lines.append("… \(array.count - maxSlackMessages) more messages not shown …")
        }

        let plain = lines.joined(separator: "\n")
        let capped = plain.count > maxPlainChars
            ? String(plain.prefix(maxPlainChars)) + "\n\n… truncated …"
            : plain

        let htmlRows = shown.map { row -> String in
            let user = htmlEscape((row["user"] as? String) ?? "unknown")
            let text = htmlEscape((row["text"] as? String) ?? "")
            return "<div class=\"msg\"><span class=\"user\">\(user)</span> \(text)</div>"
        }.joined()

        let style = """
        body { font: 13px/1.45 -apple-system, sans-serif; margin: 16px; }
        .msg { margin-bottom: 8px; }
        .user { font-weight: 600; color: #1264a3; }
        @media (prefers-color-scheme: dark) { .user { color: #6ab4f5; } body { color: #f5f5f7; } }
        """
        let html = """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><style>\(style)</style></head>
        <body>\(htmlRows)</body></html>
        """

        return Rendered(formattedHTML: html, plainTranscript: capped, kind: "Slack")
    }

    private static func htmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}