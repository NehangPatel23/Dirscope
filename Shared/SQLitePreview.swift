import Foundation
import SQLite3

enum SQLitePreview {
    static let maxFileBytesForFullPreview = 256 * 1024 * 1024
    static let rowLimit = 100
    static let maxTables = 64

    static func isSQLite(fileName: String) -> Bool {
        let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        return ["sqlite", "sqlite3", "db", "db3"].contains(ext)
    }

    struct Rendered: Equatable {
        let schemaText: String
        let htmlTable: String?
        let note: String?
    }

    static func render(at url: URL, fileName: String) -> Rendered? {
        let fm = FileManager.default
        let fileSize = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        let largeFile = fileSize > maxFileBytesForFullPreview

        guard openReadOnly(url.path) != nil else { return nil }
        defer { closeDB() }

        let tables = listTables()
        var schemaLines: [String] = [fileName, "", "Tables (\(tables.count)):"]
        for table in tables {
            if let sql = tableSchema(table) {
                schemaLines.append("")
                schemaLines.append(sql)
            }
        }

        if largeFile {
            schemaLines.append("")
            schemaLines.append("File exceeds \(maxFileBytesForFullPreview / 1024 / 1024) MB — row samples omitted.")
            return Rendered(
                schemaText: schemaLines.joined(separator: "\n"),
                htmlTable: nil,
                note: "Large database — schema only."
            )
        }

        var htmlParts: [String] = []
        var sampled = 0
        for table in tables.prefix(8) {
            guard let sample = selectSample(table: table) else { continue }
            htmlParts.append(sample)
            sampled += 1
        }

        let htmlTable = htmlParts.isEmpty ? nil : wrapHTML(htmlParts.joined(), title: fileName)
        let note = sampled < tables.count ? "Sampled \(sampled) of \(tables.count) tables (LIMIT \(rowLimit))." : nil

        return Rendered(schemaText: schemaLines.joined(separator: "\n"), htmlTable: htmlTable, note: note)
    }

  private static var db: OpaquePointer?

    private static func openReadOnly(_ path: String) -> OpaquePointer? {
        closeDB()
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            return nil
        }
        db = handle
        return handle
    }

    private static func closeDB() {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    private static func listTables() -> [String] {
        guard let db else { return [] }
        var tables: [String] = []
        let sql = "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name LIMIT \(maxTables);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cString = sqlite3_column_text(stmt, 0) {
                tables.append(String(cString: cString))
            }
        }
        return tables
    }

    private static func tableSchema(_ table: String) -> String? {
        guard let db else { return nil }
        let escaped = table.replacingOccurrences(of: "'", with: "''")
        let sql = "SELECT sql FROM sqlite_master WHERE type='table' AND name='\(escaped)';"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }

        if sqlite3_step(stmt) == SQLITE_ROW, let cString = sqlite3_column_text(stmt, 0) {
            return String(cString: cString)
        }
        return nil
    }

    private static func selectSample(table: String) -> String? {
        guard let db else { return nil }
        let escaped = table.replacingOccurrences(of: "'", with: "''")
        let sql = "SELECT * FROM \"\(escaped)\" LIMIT \(rowLimit);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }

        let columnCount = sqlite3_column_count(stmt)
        guard columnCount > 0 else { return nil }

        var headers: [String] = []
        for col in 0..<columnCount {
            headers.append(String(cString: sqlite3_column_name(stmt, col)))
        }

        var rows: [[String]] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            var row: [String] = []
            for col in 0..<columnCount {
                row.append(columnValue(stmt: stmt, index: col))
            }
            rows.append(row)
        }
        guard !rows.isEmpty else { return "<h3>\(htmlEscape(table))</h3><p>(empty)</p>" }

        var html = "<h3>\(htmlEscape(table))</h3><table><thead><tr>"
        for h in headers {
            html += "<th>\(htmlEscape(h))</th>"
        }
        html += "</tr></thead><tbody>"
        for row in rows {
            html += "<tr>"
            for cell in row {
                html += "<td>\(htmlEscape(cell))</td>"
            }
            html += "</tr>"
        }
        html += "</tbody></table>"
        return html
    }

    private static func columnValue(stmt: OpaquePointer?, index: Int32) -> String {
        switch sqlite3_column_type(stmt, index) {
        case SQLITE_NULL: return ""
        case SQLITE_INTEGER: return String(sqlite3_column_int64(stmt, index))
        case SQLITE_FLOAT: return String(sqlite3_column_double(stmt, index))
        case SQLITE_TEXT:
            if let cString = sqlite3_column_text(stmt, index) {
                return String(cString: cString)
            }
            return ""
        case SQLITE_BLOB:
            let bytes = sqlite3_column_bytes(stmt, index)
            return "<blob \(bytes) bytes>"
        default:
            return ""
        }
    }

    private static func wrapHTML(_ body: String, title: String) -> String {
        let style = """
        table { border-collapse: collapse; margin: 0 0 20px; font: 12px/1.35 ui-monospace, Menlo, monospace; width: 100%; }
        th, td { border: 1px solid rgba(127,127,127,0.35); padding: 4px 8px; text-align: left; vertical-align: top; max-width: 240px; overflow-wrap: anywhere; }
        th { background: rgba(127,127,127,0.12); font-weight: 600; }
        h3 { font: 13px -apple-system, sans-serif; margin: 16px 0 6px; }
        """
        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><style>\(style)</style><title>\(htmlEscape(title))</title></head>
        <body>\(body)</body></html>
        """
    }

    private static func htmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}