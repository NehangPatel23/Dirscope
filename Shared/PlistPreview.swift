import Foundation

enum PlistPreview {
    static let maxSourceChars = 512_000

    static func isPlist(fileName: String, dataPrefix: Data? = nil) -> Bool {
        let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        if ext == "plist" { return true }
        if let dataPrefix, dataPrefix.count >= 6 {
            return dataPrefix.prefix(6) == Data("bplist".utf8)
        }
        return false
    }

    struct Rendered: Equatable {
        let sourceText: String
        let formattedHTML: String
        let isBinary: Bool
    }

    static func render(from data: Data, fileName: String) -> Rendered? {
        let isBinary = data.count >= 6 && data.prefix(6) == Data("bplist".utf8)
        guard !isBinary || data.prefix(8).starts(with: Data("bplist".utf8)) || isBinary else { return nil }

        let format: PropertyListSerialization.PropertyListFormat
        let object: Any
        do {
            var detected: PropertyListSerialization.PropertyListFormat = .binary
            object = try PropertyListSerialization.propertyList(from: data, format: &detected)
            format = detected
        } catch {
            return nil
        }

        let sourceText = makeSourceText(object: object, format: format, fileName: fileName)

        var note = ""
        if format == .binary {
            note = "<p class=\"note\">Binary plist — source shown as JSON.</p>"
        }

        let treeHTML = nestedHTML(object, depth: 0)
        let style = """
        body { font: 13px/1.4 -apple-system, BlinkMacSystemFont, sans-serif; margin: 16px 18px; }
        ul { margin: 2px 0 2px 18px; padding: 0; list-style: none; }
        li { margin: 2px 0; }
        .key { font-weight: 600; color: #555; }
        .string { color: #c41a16; }
        .number { color: #1c00cf; }
        .bool { color: #aa0d91; }
        .note { font-size: 11px; color: #888; }
        @media (prefers-color-scheme: dark) {
          .key { color: #aaa; }
          .string { color: #ff7b72; }
          .number { color: #79c0ff; }
          body { color: #f5f5f7; }
        }
        """
        let formattedHTML = """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><style>\(style)</style></head>
        <body>\(note)\(treeHTML)</body></html>
        """

        return Rendered(sourceText: sourceText, formattedHTML: formattedHTML, isBinary: format == .binary)
    }

    private static func makeSourceText(
        object: Any,
        format: PropertyListSerialization.PropertyListFormat,
        fileName: String
    ) -> String {
        if let json = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: json, encoding: .utf8) {
            let capped = text.count > maxSourceChars
                ? String(text.prefix(maxSourceChars)) + "\n\n… truncated …"
                : text
            return "\(fileName)\n\n\(capped)"
        }

        if format == .xml,
           let xml = try? PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0),
           let text = String(data: xml, encoding: .utf8) {
            let capped = text.count > maxSourceChars
                ? String(text.prefix(maxSourceChars)) + "\n\n… truncated …"
                : text
            return "\(fileName)\n\n\(capped)"
        }

        return "\(fileName)\n\n(plist could not be serialized)"
    }

    private static func nestedHTML(_ value: Any, depth: Int) -> String {
        guard depth < 32 else { return "<span>…</span>" }

        switch value {
        case let dict as [String: Any]:
            if dict.isEmpty { return "<span>{}</span>" }
            var html = "<ul>"
            for key in dict.keys.sorted() {
                html += "<li><span class=\"key\">\(htmlEscape(key))</span>: \(nestedHTML(dict[key]!, depth: depth + 1))</li>"
            }
            html += "</ul>"
            return html

        case let array as [Any]:
            if array.isEmpty { return "<span>[]</span>" }
            var html = "<ul>"
            for (index, element) in array.enumerated() {
                html += "<li><span class=\"key\">[\(index)]</span> \(nestedHTML(element, depth: depth + 1))</li>"
            }
            html += "</ul>"
            return html

        case let string as String:
            return "<span class=\"string\">\"\(htmlEscape(string))\"</span>"

        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return "<span class=\"bool\">\(number.boolValue ? "true" : "false")</span>"
            }
            return "<span class=\"number\">\(number)</span>"

        case let data as Data:
            return "<span class=\"string\">&lt;data \(data.count) bytes&gt;</span>"

        case let date as Date:
            let formatter = ISO8601DateFormatter()
            return "<span class=\"string\">\(htmlEscape(formatter.string(from: date)))</span>"

        default:
            return "<span>\(htmlEscape(String(describing: value)))</span>"
        }
    }

    private static func htmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}