import Foundation

enum NotebookPreview {
    static let maxCells = 12
    static let maxCellSourceChars = 2_500

    static func isNotebook(fileName: String) -> Bool {
        URL(fileURLWithPath: fileName).pathExtension.lowercased() == "ipynb"
    }

    struct Rendered {
        let subtitle: String
        let body: String
    }

    static func render(from data: Data, fileName: String) -> Rendered? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cells = root["cells"] as? [[String: Any]] else { return nil }

        var codeCount = 0
        var markdownCount = 0
        var otherCount = 0
        for cell in cells {
            let kind = (cell["cell_type"] as? String) ?? "unknown"
            switch kind {
            case "code": codeCount += 1
            case "markdown": markdownCount += 1
            default: otherCount += 1
            }
        }

        let nbformat = root["nbformat"] as? Int ?? (root["nbformat"] as? NSNumber)?.intValue
        var subtitleParts = [
            "\(cells.count) cell\(cells.count == 1 ? "" : "s")",
            "code \(codeCount)",
            "markdown \(markdownCount)"
        ]
        if otherCount > 0 { subtitleParts.append("other \(otherCount)") }
        if let nbformat { subtitleParts.append("nbformat \(nbformat)") }
        let subtitle = subtitleParts.joined(separator: " · ")

        var bodyLines: [String] = [fileName, "", subtitle, ""]
        var shown = 0
        for (index, cell) in cells.enumerated() {
            guard shown < maxCells else {
                bodyLines.append("")
                bodyLines.append("… \(cells.count - index) more cell\(cells.count - index == 1 ? "" : "s") not shown …")
                break
            }
            let kind = (cell["cell_type"] as? String) ?? "unknown"
            let source = stringSource(cell["source"])
            bodyLines.append("--- [\(index + 1)] \(kind) ---")
            if source.isEmpty {
                bodyLines.append("(empty)")
            } else {
                let capped = source.count > maxCellSourceChars
                    ? String(source.prefix(maxCellSourceChars)) + "\n… cell truncated …"
                    : source
                bodyLines.append(capped)
            }
            bodyLines.append("")
            shown += 1
        }

        return Rendered(subtitle: subtitle, body: bodyLines.joined(separator: "\n"))
    }

    private static func stringSource(_ value: Any?) -> String {
        switch value {
        case let text as String: return text
        case let parts as [Any]:
            return parts.compactMap { $0 as? String }.joined()
        default:
            return ""
        }
    }
}

enum CSVTablePreview {
    static let maxRows = 250
    static let maxColumns = 48

    static func isCSV(fileName: String) -> Bool {
        let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        return ext == "csv" || ext == "tsv"
    }

    static func htmlDocument(from csv: String, title: String) -> String {
        let delimiter = detectDelimiter(csv)
        let rows = parseRows(csv, delimiter: delimiter)
        let cappedRows = Array(rows.prefix(maxRows)).map { Array($0.prefix(maxColumns)) }
        let body = htmlTable(cappedRows)
        let rowNote = rows.count > maxRows ? "<p class=\"note\">Showing the first \(maxRows) rows.</p>" : ""
        let colNote = (rows.first?.count ?? 0) > maxColumns ? "<p class=\"note\">Showing the first \(maxColumns) columns.</p>" : ""
        let escapedTitle = htmlEscape(title)
        let style = """
        table { border-collapse: collapse; margin: 0 0 16px; font: 12px/1.35 ui-monospace, SFMono-Regular, Menlo, monospace; width: 100%; }
        th, td { border: 1px solid rgba(127,127,127,0.35); padding: 4px 8px; text-align: left; vertical-align: top; max-width: 280px; overflow-wrap: anywhere; }
        th { background: rgba(127,127,127,0.12); font-weight: 600; }
        .note { font: 11px -apple-system, sans-serif; color: #888; }
        @media (prefers-color-scheme: dark) {
          .note { color: #777; }
          th { background: rgba(255,255,255,0.08); }
        }
        """
        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><style>\(style)</style>
        <title>\(escapedTitle)</title></head>
        <body>\(body)\(rowNote)\(colNote)</body></html>
        """
    }

    private static func detectDelimiter(_ text: String) -> Character {
        let sample = text.prefix(4096)
        let comma = sample.filter { $0 == "," }.count
        let tab = sample.filter { $0 == "\t" }.count
        let semi = sample.filter { $0 == ";" }.count
        if tab >= comma && tab >= semi { return "\t" }
        if semi > comma { return ";" }
        return ","
    }

    private static func parseRows(_ text: String, delimiter: Character) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var index = text.startIndex

        while index < text.endIndex {
            let ch = text[index]
            if inQuotes {
                if ch == "\"" {
                    let next = text.index(after: index)
                    if next < text.endIndex, text[next] == "\"" {
                        field.append("\"")
                        index = text.index(after: next)
                        continue
                    }
                    inQuotes = false
                    index = next
                    continue
                }
                field.append(ch)
                index = text.index(after: index)
                continue
            }

            if ch == "\"" {
                inQuotes = true
                index = text.index(after: index)
                continue
            }
            if ch == delimiter {
                row.append(field)
                field = ""
                index = text.index(after: index)
                continue
            }
            if ch == "\n" || ch == "\r" {
                row.append(field)
                field = ""
                if !row.isEmpty || !rows.isEmpty {
                    rows.append(row)
                }
                row = []
                if ch == "\r" {
                    let next = text.index(after: index)
                    if next < text.endIndex, text[next] == "\n" {
                        index = text.index(after: next)
                        continue
                    }
                }
                index = text.index(after: index)
                continue
            }
            field.append(ch)
            index = text.index(after: index)
        }

        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }

    private static func htmlTable(_ rows: [[String]]) -> String {
        guard let header = rows.first else { return "<p>(empty)</p>" }
        var html = "<table><thead><tr>"
        for value in header {
            html += "<th>\(htmlEscape(value))</th>"
        }
        html += "</tr></thead><tbody>"
        for row in rows.dropFirst() {
            html += "<tr>"
            for value in row {
                html += "<td>\(htmlEscape(value))</td>"
            }
            html += "</tr>"
        }
        html += "</tbody></table>"
        return html
    }

    private static func htmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

enum ParquetTablePreview {
    static let maxRows = CSVTablePreview.maxRows
    static let maxColumns = CSVTablePreview.maxColumns

    static func htmlDocument(from sample: ParquetFooterReader.SampleTable, title: String) -> String {
        var rows: [[String]] = []
        if !sample.columnNames.isEmpty {
            rows.append(sample.columnNames)
        }
        let cappedRows = Array(sample.rows.prefix(maxRows)).map { Array($0.prefix(maxColumns)) }
        rows.append(contentsOf: cappedRows)

        let body = htmlTable(rows)
        let rowNote = sample.rows.count > maxRows ? "<p class=\"note\">Showing the first \(maxRows) rows.</p>" : ""
        let colNote = (sample.columnNames.count > maxColumns)
            ? "<p class=\"note\">Showing the first \(maxColumns) columns.</p>" : ""
        let sampleNote = sample.note.map { "<p class=\"note\">\(htmlEscape($0))</p>" } ?? ""
        let escapedTitle = htmlEscape(title)
        let style = """
        table { border-collapse: collapse; margin: 0 0 16px; font: 12px/1.35 ui-monospace, SFMono-Regular, Menlo, monospace; width: 100%; }
        th, td { border: 1px solid rgba(127,127,127,0.35); padding: 4px 8px; text-align: left; vertical-align: top; max-width: 280px; overflow-wrap: anywhere; }
        th { background: rgba(127,127,127,0.12); font-weight: 600; }
        .note { font: 11px -apple-system, sans-serif; color: #888; }
        @media (prefers-color-scheme: dark) {
          .note { color: #777; }
          th { background: rgba(255,255,255,0.08); }
        }
        """
        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><style>\(style)</style>
        <title>\(escapedTitle)</title></head>
        <body>\(body)\(rowNote)\(colNote)\(sampleNote)</body></html>
        """
    }

    private static func htmlTable(_ rows: [[String]]) -> String {
        guard !rows.isEmpty else { return "<p>(empty)</p>" }
        let header = rows[0]
        var html = "<table><thead><tr>"
        for value in header {
            html += "<th>\(htmlEscape(value))</th>"
        }
        html += "</tr></thead><tbody>"
        for row in rows.dropFirst() {
            html += "<tr>"
            for value in row {
                html += "<td>\(htmlEscape(value))</td>"
            }
            html += "</tr>"
        }
        html += "</tbody></table>"
        return html
    }

    private static func htmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}