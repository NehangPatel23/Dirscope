import Foundation

enum EmailMessagePreview {
    static let maxFormattedBodyChars = 120_000

    static func isEmail(fileName: String) -> Bool {
        URL(fileURLWithPath: fileName).pathExtension.lowercased() == "eml"
    }

    struct Rendered: Equatable {
        let subtitle: String
        let rawMIME: String
        let formattedPlain: String
        let formattedHTML: String?
    }

    static func render(from data: Data, fileName: String, maxSourceBytes: Int) -> Rendered? {
        let capped = data.prefix(maxSourceBytes)
        guard let mime = decodeText(capped) else { return nil }
        guard let split = splitHeadersAndBody(mime) else { return nil }

        let headers = parseHeaders(split.headers)
        let parts = extractBodyParts(headers: headers, body: split.body)

        let from = headers["from"]
        let to = headers["to"]
        let subject = headers["subject"]
        let date = headers["date"]

        var subtitleParts: [String] = []
        if let subject, !subject.isEmpty { subtitleParts.append(subject) }
        if let from, !from.isEmpty { subtitleParts.append(from) }
        if subtitleParts.isEmpty { subtitleParts.append(fileName) }
        let subtitle = subtitleParts.joined(separator: " · ")

        var formattedLines = [fileName, ""]
        if let from { formattedLines.append("From: \(from)") }
        if let to { formattedLines.append("To: \(to)") }
        if let subject { formattedLines.append("Subject: \(subject)") }
        if let date { formattedLines.append("Date: \(date)") }
        formattedLines.append("")

        let plainBody = parts.plain?.trimmingCharacters(in: .whitespacesAndNewlines)
        let htmlBody = parts.html?.trimmingCharacters(in: .whitespacesAndNewlines)
        var formattedHTML: String?

        if let plain = plainBody, !plain.isEmpty {
            let body = capBody(plain)
            formattedLines.append(body)
        } else if let html = htmlBody, !html.isEmpty {
            formattedHTML = wrapHTMLDocument(html)
            let stripped = stripHTMLTags(html)
            if stripped.isEmpty {
                formattedLines.append("(HTML body — switch to Formatted to view.)")
            } else {
                formattedLines.append(capBody(stripped))
            }
        } else {
            let fallback = capBody(split.body.trimmingCharacters(in: .whitespacesAndNewlines))
            formattedLines.append(fallback.isEmpty ? "(empty message body)" : fallback)
        }

        let truncatedNote = data.count > maxSourceBytes
            ? "\n\n… raw MIME truncated at \(maxSourceBytes) bytes …"
            : ""

        return Rendered(
            subtitle: subtitle,
            rawMIME: mime + truncatedNote,
            formattedPlain: formattedLines.joined(separator: "\n"),
            formattedHTML: formattedHTML
        )
    }

    // MARK: - MIME parsing

    private static func decodeText(_ data: Data.SubSequence) -> String? {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if let latin = String(data: data, encoding: .isoLatin1) { return latin }
        return nil
    }

    private static func splitHeadersAndBody(_ mime: String) -> (headers: String, body: String)? {
        let crlf = mime.range(of: "\r\n\r\n")
        let lf = mime.range(of: "\n\n")
        if let crlf {
            return (String(mime[..<crlf.lowerBound]), String(mime[crlf.upperBound...]))
        }
        if let lf {
            return (String(mime[..<lf.lowerBound]), String(mime[lf.upperBound...]))
        }
        return nil
    }

    private static func parseHeaders(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        var currentKey: String?
        var currentValue = ""

        func flush() {
            guard let key = currentKey else { return }
            let trimmed = currentValue.trimmingCharacters(in: .whitespaces)
            if let existing = result[key] {
                result[key] = existing + " " + trimmed
            } else {
                result[key] = trimmed
            }
        }

        for line in raw.split(whereSeparator: \.isNewline) {
            let text = String(line)
            if text.hasPrefix(" ") || text.hasPrefix("\t"), currentKey != nil {
                currentValue += " " + text.trimmingCharacters(in: .whitespaces)
                continue
            }
            flush()
            guard let colon = text.firstIndex(of: ":") else {
                currentKey = nil
                currentValue = ""
                continue
            }
            let name = String(text[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(text[text.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            currentKey = name
            currentValue = value
        }
        flush()
        return result
    }

    private struct BodyParts {
        var plain: String?
        var html: String?
    }

    private static func extractBodyParts(headers: [String: String], body: String) -> BodyParts {
        guard let contentType = headers["content-type"]?.lowercased() else {
            return BodyParts(plain: body, html: nil)
        }

        if contentType.contains("multipart/") {
            guard let boundary = parseBoundary(from: contentType) else {
                return BodyParts(plain: body, html: nil)
            }
            return parseMultipart(body: body, boundary: boundary)
        }

        if contentType.contains("text/html") {
            return BodyParts(plain: nil, html: decodePartBody(body, headers: headers))
        }
        return BodyParts(plain: decodePartBody(body, headers: headers), html: nil)
    }

    private static func parseBoundary(from contentType: String) -> String? {
        let parts = contentType.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        for part in parts {
            let lower = part.lowercased()
            if lower.hasPrefix("boundary=") {
                var value = String(part.dropFirst("boundary=".count))
                value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    private static func parseMultipart(body: String, boundary: String) -> BodyParts {
        var plain: String?
        var html: String?
        let marker = "--" + boundary
        let segments = body.components(separatedBy: marker)

        for segment in segments {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "--" { continue }
            guard let split = splitHeadersAndBody(segment) else { continue }
            let partHeaders = parseHeaders(split.headers)
            let contentType = partHeaders["content-type"]?.lowercased() ?? ""
            let decoded = decodePartBody(split.body, headers: partHeaders)

            if contentType.contains("multipart/"), let nested = parseBoundary(from: contentType) {
                let nestedParts = parseMultipart(body: split.body, boundary: nested)
                if plain == nil { plain = nestedParts.plain }
                if html == nil { html = nestedParts.html }
                continue
            }

            if contentType.contains("text/plain"), plain == nil {
                plain = decoded
            } else if contentType.contains("text/html"), html == nil {
                html = decoded
            }
        }
        return BodyParts(plain: plain, html: html)
    }

    private static func decodePartBody(_ body: String, headers: [String: String]) -> String {
        let encoding = headers["content-transfer-encoding"]?.lowercased() ?? ""
        switch encoding {
        case "base64":
            let folded = body
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
            guard let data = Data(base64Encoded: folded, options: .ignoreUnknownCharacters),
                  let text = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1) else {
                return body
            }
            return text
        case "quoted-printable":
            return decodeQuotedPrintable(body)
        default:
            return body
        }
    }

    private static func decodeQuotedPrintable(_ input: String) -> String {
        var output = ""
        var index = input.startIndex
        while index < input.endIndex {
            let ch = input[index]
            if ch == "=", input.index(after: index) < input.endIndex {
                let next = input.index(after: index)
                let after = input.index(after: next)
                if after < input.endIndex,
                   let high = hexValue(input[next]),
                   let low = hexValue(input[after]) {
                    let scalar = UnicodeScalar(high * 16 + low)
                    output.unicodeScalars.append(scalar)
                    index = input.index(after: after)
                    continue
                }
                if input[next] == "\r" || input[next] == "\n" {
                    index = input[next] == "\r" && after < input.endIndex && input[after] == "\n"
                        ? input.index(after: after)
                        : after
                    continue
                }
            }
            output.append(ch)
            index = input.index(after: index)
        }
        return output
    }

    private static func hexValue(_ ch: Character) -> UInt8? {
        switch ch {
        case "0"..."9": return UInt8(ch.asciiValue! - Character("0").asciiValue!)
        case "A"..."F": return UInt8(ch.asciiValue! - Character("A").asciiValue! + 10)
        case "a"..."f": return UInt8(ch.asciiValue! - Character("a").asciiValue! + 10)
        default: return nil
        }
    }

    private static func capBody(_ text: String) -> String {
        guard text.count > maxFormattedBodyChars else { return text }
        return String(text.prefix(maxFormattedBodyChars)) + "\n\n… body truncated …"
    }

    private static func stripHTMLTags(_ html: String) -> String {
        var result = ""
        var index = html.startIndex
        var inTag = false
        while index < html.endIndex {
            let ch = html[index]
            if ch == "<" {
                inTag = true
            } else if ch == ">" {
                inTag = false
            } else if !inTag {
                result.append(ch)
            }
            index = html.index(after: index)
        }
        return result
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private static func wrapHTMLDocument(_ bodyHTML: String) -> String {
        let style = """
        body { font: 13px/1.45 -apple-system, BlinkMacSystemFont, sans-serif; margin: 16px 18px; color: #1d1d1f; }
        @media (prefers-color-scheme: dark) { body { color: #f5f5f7; } }
        """
        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><style>\(style)</style></head>
        <body>\(bodyHTML)</body></html>
        """
    }
}