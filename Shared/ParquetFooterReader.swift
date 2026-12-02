import Foundation

enum ParquetFooterReader {
    private static let magic = Data("PAR1".utf8)
    private static let tailScanBytes = 512_000

    struct Summary: Equatable {
        let numRows: Int64?
        let columnNames: [String]
        let footerParsed: Bool
        let extraNotes: [String]
    }

    static func isParquet(fileName: String) -> Bool {
        URL(fileURLWithPath: fileName).pathExtension.lowercased() == "parquet"
    }

    static func readSummary(at url: URL) -> Summary? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attrs[.size] as? Int64, fileSize >= 12 else { return nil }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard let header = try? handle.read(upToCount: 4), header == magic else { return nil }

        let readLength = Int(min(Int64(tailScanBytes), fileSize))
        try? handle.seek(toOffset: UInt64(fileSize) - UInt64(readLength))
        guard let tail = try? handle.read(upToCount: readLength), tail.count >= 12 else { return nil }
        return readSummary(fromFileTail: tail, fileSize: fileSize)
    }

    static func readSummary(from data: Data) -> Summary? {
        guard data.count >= 12 else { return nil }
        if data.prefix(4) != magic || data.suffix(4) != magic {
            return readSummary(fromFileTail: data, fileSize: Int64(data.count))
        }
        return readSummary(fromFileTail: data, fileSize: Int64(data.count))
    }

    private static func readSummary(fromFileTail tail: Data, fileSize: Int64) -> Summary? {
        guard tail.count >= 12, tail.suffix(4) == magic else { return nil }
        let footerLength = Int(tail.withUnsafeBytes { $0.load(fromByteOffset: tail.count - 8, as: UInt32.self) })
        guard footerLength > 0, footerLength + 8 <= tail.count else {
            return Summary(numRows: nil, columnNames: [], footerParsed: false, extraNotes: [])
        }
        let footerStart = tail.count - 8 - footerLength
        guard footerStart >= 0 else { return nil }
        let footer = tail.subdata(in: footerStart..<(tail.count - 8))

        let columns = extractSchemaNames(from: footer)
        let rows = extractNumRows(from: footer)
        let parsed = !columns.isEmpty || rows != nil
        let extraNotes = extractFooterHints(from: footer)
        return Summary(numRows: rows, columnNames: columns, footerParsed: parsed, extraNotes: extraNotes)
    }

    private static let codecTokens = ["SNAPPY", "GZIP", "ZSTD", "BROTLI", "LZ4", "LZO", "UNCOMPRESSED"]

    private static func extractFooterHints(from footer: Data) -> [String] {
        guard let ascii = String(data: footer, encoding: .utf8)
            ?? String(data: footer, encoding: .isoLatin1) else {
            return []
        }
        var notes: [String] = []
        let upper = ascii.uppercased()
        let codecs = codecTokens.filter { upper.contains($0) }
        if !codecs.isEmpty {
            notes.append("Codecs (footer scan): " + codecs.joined(separator: ", "))
        }
        if let regex = try? NSRegularExpression(pattern: #"row_group"#),
           regex.numberOfMatches(in: ascii, range: NSRange(location: 0, length: (ascii as NSString).length)) > 0 {
            let count = regex.numberOfMatches(in: ascii, range: NSRange(location: 0, length: (ascii as NSString).length))
            notes.append("row_group references in footer: ~\(count)")
        }
        return notes
    }

    private static func extractNumRows(from footer: Data) -> Int64? {
        let needle = Data("num_rows".utf8)
        guard let range = footer.range(of: needle) else { return nil }
        let start = range.upperBound
        let slice = footer.subdata(in: start..<min(start + 32, footer.count))
        for offset in 0..<(slice.count - 8) {
            let value = slice.withUnsafeBytes { $0.load(fromByteOffset: offset, as: Int64.self) }
            if value >= 0, value < 500_000_000_000 {
                return value
            }
        }
        return nil
    }

    private static func extractSchemaNames(from footer: Data) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        var index = 0
        while index < footer.count {
            guard let string = readThriftString(in: footer, from: &index) else {
                index += 1
                continue
            }
            guard string.count >= 1, string.count <= 128 else { continue }
            guard string.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil else { continue }
            guard !seen.contains(string) else { continue }
            seen.insert(string)
            names.append(string)
            if names.count >= 80 { break }
        }
        return names
    }

    private static func readThriftString(in data: Data, from index: inout Int) -> String? {
        guard index < data.count else { return nil }
        let marker = data[index]
        index += 1

        var length: Int
        if marker == 11 {
            length = readVarint(in: data, from: &index)
        } else if marker == 12 || marker == 0x0B {
            length = readVarint(in: data, from: &index)
        } else if (marker & 0x0F) == 11 {
            length = readVarint(in: data, from: &index)
        } else {
            return nil
        }

        guard length > 0, length <= 256, index + length <= data.count else { return nil }
        let bytes = data.subdata(in: index..<(index + length))
        index += length
        return String(data: bytes, encoding: .utf8)
    }

    private static func readVarint(in data: Data, from index: inout Int) -> Int {
        var result = 0
        var shift = 0
        while index < data.count, shift < 35 {
            let byte = Int(data[index])
            index += 1
            result |= (byte & 0x7F) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
        }
        return result
    }

    static func formattedSummary(_ summary: Summary, fileName: String, tableNote: String? = nil) -> String {
        var lines: [String] = ["Parquet · \(fileName)"]
        if let numRows = summary.numRows {
            lines.append("Rows: \(numRows)")
        } else {
            lines.append("Rows: (not found in footer)")
        }
        if summary.columnNames.isEmpty {
            lines.append("Columns: (could not read schema from footer)")
        } else {
            let joined = summary.columnNames.prefix(40).joined(separator: ", ")
            let extra = summary.columnNames.count > 40 ? " …" : ""
            lines.append("Columns (\(summary.columnNames.count)): \(joined)\(extra)")
        }
        if let tableNote, !tableNote.isEmpty {
            lines.append("")
            lines.append(tableNote)
        }
        if !summary.extraNotes.isEmpty {
            lines.append("")
            for note in summary.extraNotes {
                lines.append(note)
            }
        }
        if !summary.footerParsed {
            lines.append("")
            lines.append("Footer metadata could not be fully parsed. Switch to hex for raw bytes.")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Sample table (plain, uncompressed pages)

    struct SampleTable: Equatable {
        let columnNames: [String]
        let rows: [[String]]
        let note: String?
    }

    private static let maxSampleBytes = 80 * 1024 * 1024

    static func sampleTable(at url: URL) -> SampleTable? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attrs[.size] as? Int64, fileSize >= 12 else { return nil }
        let readCap = min(Int(fileSize), maxSampleBytes)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: readCap), data.count >= 12 else { return nil }
        return sampleTable(from: data, fileSize: fileSize)
    }

    static func sampleTable(from data: Data) -> SampleTable? {
        sampleTable(from: data, fileSize: Int64(data.count))
    }

    private static func sampleTable(from data: Data, fileSize: Int64) -> SampleTable? {
        guard data.count >= 12, data.prefix(4) == magic, data.suffix(4) == magic else { return nil }
        let footerLength = Int(data.withUnsafeBytes { $0.load(fromByteOffset: data.count - 8, as: UInt32.self) })
        guard footerLength > 0, footerLength + 8 <= data.count else { return nil }
        let footerStart = data.count - 8 - footerLength
        let footer = data.subdata(in: footerStart..<(data.count - 8))

        guard let meta = ThriftCompactParser.parseFileMetaData(footer) else { return nil }
        let leafColumns = meta.leafColumns
        guard !leafColumns.isEmpty, let rowGroup = meta.rowGroups.first else { return nil }

        let maxCols = min(leafColumns.count, ParquetTablePreview.maxColumns)
        let maxRows = ParquetTablePreview.maxRows
        var columns = Array(repeating: [String](), count: maxCols)
        var rowCount = 0

        for colIndex in 0..<maxCols {
            guard colIndex < rowGroup.chunks.count else { break }
            let chunk = rowGroup.chunks[colIndex]
            let schema = leafColumns[colIndex]
            guard chunk.encoding == .plain,
                  chunk.codec == .uncompressed,
                  chunk.type == schema.type,
                  let values = readPlainColumnValues(
                      in: data,
                      chunk: chunk,
                      type: schema.type,
                      maxValues: maxRows
                  ) else {
                return nil
            }
            columns[colIndex] = values
            rowCount = max(rowCount, values.count)
        }

        guard rowCount > 0 else { return nil }

        var rows: [[String]] = []
        rows.reserveCapacity(rowCount)
        for row in 0..<rowCount {
            var line: [String] = []
            line.reserveCapacity(maxCols)
            for col in 0..<maxCols {
                let cell: String
                if col < columns.count, row < columns[col].count {
                    cell = columns[col][row]
                } else {
                    cell = ""
                }
                line.append(cell)
            }
            rows.append(line)
        }

        let names = leafColumns.prefix(maxCols).map(\.name)
        var note: String?
        if leafColumns.count > maxCols {
            note = "Showing the first \(maxCols) columns."
        }
        if let numRows = meta.numRows, numRows > Int64(rowCount) {
            let extra = note.map { $0 + " " } ?? ""
            note = extra + "Sample shows \(rowCount) of \(numRows) rows (uncompressed PLAIN columns only)."
        } else {
            let extra = note.map { $0 + " " } ?? ""
            note = extra + "Sample from first row group (PLAIN, uncompressed encoding)."
        }
        return SampleTable(columnNames: names, rows: rows, note: note)
    }

    private static func readPlainColumnValues(
        in file: Data,
        chunk: ThriftCompactParser.ColumnChunkInfo,
        type: ThriftCompactParser.PhysicalType,
        maxValues: Int
    ) -> [String]? {
        guard chunk.dataPageOffset >= 0,
              chunk.dataPageOffset < file.count else { return nil }
        let pageOffset = Int(chunk.dataPageOffset)
        guard let page = ThriftCompactParser.readDataPage(in: file, at: pageOffset) else { return nil }
        guard page.encoding == .plain, page.compression == .uncompressed else { return nil }

        let pageEnd = pageOffset + page.headerSize + page.uncompressedSize
        guard pageEnd <= file.count else { return nil }
        let payload = file.subdata(in: (pageOffset + page.headerSize)..<pageEnd)
        return decodePlainValues(payload, type: type, count: min(page.numValues, maxValues))
    }

    private static func decodePlainValues(_ data: Data, type: ThriftCompactParser.PhysicalType, count: Int) -> [String]? {
        var offset = 0
        var out: [String] = []
        out.reserveCapacity(count)
        for _ in 0..<count {
            guard let decoded = decodePlainValue(data, type: type, offset: &offset) else { return nil }
            out.append(decoded)
        }
        return out
    }

    private static func decodePlainValue(
        _ data: Data,
        type: ThriftCompactParser.PhysicalType,
        offset: inout Int
    ) -> String? {
        switch type {
        case .boolean:
            guard offset < data.count else { return nil }
            let value = data[offset] != 0
            offset += 1
            return value ? "true" : "false"
        case .int32:
            guard offset + 4 <= data.count else { return nil }
            let raw: Int32 = data.withUnsafeBytes { $0.load(fromByteOffset: offset, as: Int32.self) }
            offset += 4
            return String(raw)
        case .int64:
            guard offset + 8 <= data.count else { return nil }
            let raw: Int64 = data.withUnsafeBytes { $0.load(fromByteOffset: offset, as: Int64.self) }
            offset += 8
            return String(raw)
        case .float:
            guard offset + 4 <= data.count else { return nil }
            let bits: UInt32 = data.withUnsafeBytes { $0.load(fromByteOffset: offset, as: UInt32.self) }
            offset += 4
            let value = Float(bitPattern: bits)
            return String(value)
        case .double:
            guard offset + 8 <= data.count else { return nil }
            let bits: UInt64 = data.withUnsafeBytes { $0.load(fromByteOffset: offset, as: UInt64.self) }
            offset += 8
            let value = Double(bitPattern: bits)
            return String(value)
        case .byteArray:
            guard offset + 4 <= data.count else { return nil }
            let length: Int32 = data.withUnsafeBytes { $0.load(fromByteOffset: offset, as: Int32.self) }
            guard length >= 0, offset + 4 + Int(length) <= data.count else { return nil }
            offset += 4
            let bytes = data.subdata(in: offset..<(offset + Int(length)))
            offset += Int(length)
            if let text = String(data: bytes, encoding: .utf8) { return text }
            return bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
        case .fixedLenByteArray, .int96, .unknown:
            return nil
        }
    }
}

// MARK: - Thrift compact footer parser

private enum ThriftCompactParser {
    enum PhysicalType: Int {
        case boolean = 0
        case int32 = 1
        case int64 = 2
        case int96 = 3
        case float = 4
        case double = 5
        case byteArray = 6
        case fixedLenByteArray = 7
        case unknown = -1

        init(raw: Int) {
            self = PhysicalType(rawValue: raw) ?? .unknown
        }
    }

    enum Encoding: Int {
        case plain = 0
        case unknown = -1

        init(raw: Int) {
            self = Encoding(rawValue: raw) ?? .unknown
        }
    }

    enum Compression: Int {
        case uncompressed = 0
        case gzip = 2
        case unknown = -1

        init(raw: Int) {
            self = Compression(rawValue: raw) ?? .unknown
        }
    }

    struct SchemaColumn {
        let name: String
        let type: PhysicalType
    }

    struct ColumnChunkInfo {
        let type: PhysicalType
        let encoding: Encoding
        let codec: Compression
        let dataPageOffset: Int64
    }

    struct RowGroupInfo {
        let chunks: [ColumnChunkInfo]
    }

    struct FileMetaData {
        let numRows: Int64?
        let leafColumns: [SchemaColumn]
        let rowGroups: [RowGroupInfo]
    }

    struct DataPage {
        let numValues: Int
        let encoding: Encoding
        let compression: Compression
        let uncompressedSize: Int
        let headerSize: Int
    }

    static func parseFileMetaData(_ footer: Data) -> FileMetaData? {
        let reader = ThriftReader(data: footer)
        var numRows: Int64?
        var schemaElements: [(name: String?, type: PhysicalType?, children: Int)] = []
        var rowGroups: [RowGroupInfo] = []

        guard reader.readStructFields({ field in
            switch field.id {
            case 3 where field.type == .i64:
                numRows = reader.readI64()
            case 2 where field.type == .list:
                schemaElements = readSchemaList(reader)
            case 4 where field.type == .list:
                rowGroups = readRowGroupList(reader)
            default:
                reader.skip(field.type)
            }
        }) else { return nil }

        let leafColumns = buildLeafColumns(schemaElements)
        return FileMetaData(numRows: numRows, leafColumns: leafColumns, rowGroups: rowGroups)
    }

    private static func buildLeafColumns(_ elements: [(name: String?, type: PhysicalType?, children: Int)]) -> [SchemaColumn] {
        guard !elements.isEmpty else { return [] }
        var stack: [Int] = [elements[0].children]
        var index = 1
        var out: [SchemaColumn] = []

        while index < elements.count, !stack.isEmpty {
            let remaining = stack.removeLast()
            let elem = elements[index]
            index += 1
            if remaining > 1 {
                stack.append(remaining - 1)
            }
            if elem.children > 0 {
                stack.append(elem.children)
            } else if let name = elem.name, let type = elem.type, type != .unknown {
                out.append(SchemaColumn(name: name, type: type))
            }
        }
        if out.isEmpty {
            for elem in elements {
                if let name = elem.name, let type = elem.type, type != .unknown {
                    out.append(SchemaColumn(name: name, type: type))
                }
            }
        }
        return out
    }

    private static func readSchemaList(_ reader: ThriftReader) -> [(name: String?, type: PhysicalType?, children: Int)] {
        guard let (elemType, count) = reader.readListHeader(), elemType == .struct else { return [] }
        var out: [(name: String?, type: PhysicalType?, children: Int)] = []
        out.reserveCapacity(count)
        for _ in 0..<count {
            var name: String?
            var type: PhysicalType?
            var children = 0
            _ = reader.readStructFields { field in
                switch field.id {
                case 1 where field.type == .i32:
                    type = PhysicalType(raw: reader.readI32())
                case 2 where field.type == .i32:
                    children = reader.readI32()
                case 4 where field.type == .binary:
                    name = reader.readString()
                default:
                    reader.skip(field.type)
                }
            }
            out.append((name, type, children))
        }
        return out
    }

    private static func readRowGroupList(_ reader: ThriftReader) -> [RowGroupInfo] {
        guard let (elemType, count) = reader.readListHeader(), elemType == .struct else { return [] }
        var groups: [RowGroupInfo] = []
        for _ in 0..<count {
            var chunks: [ColumnChunkInfo] = []
            _ = reader.readStructFields { field in
                if field.id == 2, field.type == .list {
                    chunks = readColumnChunkList(reader)
                } else {
                    reader.skip(field.type)
                }
            }
            groups.append(RowGroupInfo(chunks: chunks))
        }
        return groups
    }

    private static func readColumnChunkList(_ reader: ThriftReader) -> [ColumnChunkInfo] {
        guard let (elemType, count) = reader.readListHeader(), elemType == .struct else { return [] }
        var chunks: [ColumnChunkInfo] = []
        for _ in 0..<count {
            var metaType: PhysicalType = .unknown
            var encoding = Encoding.unknown
            var codec = Compression.unknown
            var offset: Int64 = -1
            _ = reader.readStructFields { field in
                if field.id == 4, field.type == .struct {
                    _ = reader.readStructFields { metaField in
                        switch metaField.id {
                        case 1 where metaField.type == .i32:
                            metaType = PhysicalType(raw: reader.readI32())
                        case 2 where metaField.type == .list:
                            encoding = Encoding(raw: reader.readListOfI32().first ?? -1)
                        case 4 where metaField.type == .i32:
                            codec = Compression(raw: reader.readI32())
                        case 9 where metaField.type == .i64:
                            offset = reader.readI64()
                        default:
                            reader.skip(metaField.type)
                        }
                    }
                } else {
                    reader.skip(field.type)
                }
            }
            chunks.append(ColumnChunkInfo(type: metaType, encoding: encoding, codec: codec, dataPageOffset: offset))
        }
        return chunks
    }

    static func readDataPage(in file: Data, at offset: Int) -> DataPage? {
        guard offset < file.count else { return nil }
        let slice = file.subdata(in: offset..<file.count)
        let reader = ThriftReader(data: slice)
        let headerStart = reader.index

        var pageType = -1
        var uncompressed = 0
        var compressed = 0
        var numValues = 0
        var encoding = Encoding.unknown
        var compression = Compression.uncompressed

        guard reader.readStructFields({ field in
            switch field.id {
            case 1 where field.type == .i32:
                pageType = reader.readI32()
            case 2 where field.type == .i32:
                uncompressed = reader.readI32()
            case 3 where field.type == .i32:
                compressed = reader.readI32()
            case 5 where field.type == .struct:
                _ = reader.readStructFields { headerField in
                    switch headerField.id {
                    case 1 where headerField.type == .i32:
                        numValues = reader.readI32()
                    case 2 where headerField.type == .i32:
                        encoding = Encoding(raw: reader.readI32())
                    default:
                        reader.skip(headerField.type)
                    }
                }
            default:
                reader.skip(field.type)
            }
        }) else { return nil }

        guard pageType == 0, numValues > 0, uncompressed > 0 else { return nil }
        _ = compressed // compressed size; uncompressed payload follows header
        let headerSize = reader.index - headerStart
        return DataPage(
            numValues: numValues,
            encoding: encoding,
            compression: compression,
            uncompressedSize: uncompressed,
            headerSize: headerSize
        )
    }

    // MARK: - Thrift reader

  private struct Field {
        let id: Int
        let type: WireType
    }

    enum WireType: UInt8 {
        case stop = 0
        case `true` = 1
        case `false` = 2
        case byte = 3
        case i16 = 4
        case i32 = 5
        case i64 = 6
        case double = 7
        case binary = 8
        case list = 9
        case set = 10
        case map = 11
        case `struct` = 12
    }

    private final class ThriftReader {
        let data: Data
        var index = 0
        private var lastFieldID = 0

        init(data: Data) {
            self.data = data
        }

        func readStructFields(_ body: (Field) -> Void) -> Bool {
            while true {
                guard let field = readFieldHeader() else { return false }
                if field.type == .stop { break }
                body(field)
            }
            return true
        }

        private func readFieldHeader() -> Field? {
            guard index < data.count else { return nil }
            let byte = data[index]
            index += 1
            let type = WireType(rawValue: byte & 0x0F) ?? .stop
            if type == .stop { return Field(id: 0, type: .stop) }

            let modifier = Int(byte >> 4)
            let fieldID: Int
            if modifier == 0 {
                guard let id = readZigZagI16() else { return nil }
                fieldID = id
            } else {
                fieldID = lastFieldID + modifier
            }
            lastFieldID = fieldID
            return Field(id: fieldID, type: type)
        }

        func skip(_ type: WireType) {
            switch type {
            case .true, .false, .stop:
                break
            case .byte:
                index += 1
            case .i16, .i32:
                _ = readZigZag32()
            case .i64:
                _ = readZigZag64()
            case .double:
                index += 8
            case .binary:
                guard let length = readVarInt() else { return }
                index += length
            case .list, .set:
                _ = readListHeader()
            case .map:
                _ = readMapHeader()
            case .struct:
                _ = readStructFields { field in skip(field.type) }
            }
        }

        func readI32() -> Int {
            readZigZag32() ?? 0
        }

        func readI64() -> Int64 {
            readZigZag64() ?? 0
        }

        func readString() -> String {
            guard let length = readVarInt(), length > 0, index + length <= data.count else { return "" }
            let bytes = data.subdata(in: index..<(index + length))
            index += length
            return String(data: bytes, encoding: .utf8) ?? ""
        }

        func readListHeader() -> (WireType, Int)? {
            guard index < data.count else { return nil }
            let sizeByte = data[index]
            index += 1
            let elemType = WireType(rawValue: sizeByte & 0x0F) ?? .stop
            let size: Int
            if sizeByte >> 4 == 15 {
                guard let count = readVarInt() else { return nil }
                size = count
            } else {
                size = Int(sizeByte >> 4)
            }
            return (elemType, size)
        }

        func readListOfI32() -> [Int] {
            guard let (elemType, count) = readListHeader(), elemType == .i32 else { return [] }
            var out: [Int] = []
            for _ in 0..<count { out.append(readI32()) }
            return out
        }

        private func readMapHeader() -> (WireType, WireType, Int)? {
            guard index < data.count else { return nil }
            let sizeByte = data[index]
            index += 1
            let size: Int
            if sizeByte == 0 {
                guard let count = readVarInt() else { return nil }
                size = count
            } else {
                size = Int(sizeByte)
            }
            guard index < data.count else { return nil }
            let types = data[index]
            index += 1
            let key = WireType(rawValue: types >> 4) ?? .stop
            let value = WireType(rawValue: types & 0x0F) ?? .stop
            return (key, value, size)
        }

        private func readVarInt() -> Int? {
            var shift = 0
            var result = 0
            while index < data.count, shift < 35 {
                let byte = Int(data[index])
                index += 1
                result |= (byte & 0x7F) << shift
                if byte & 0x80 == 0 { return result }
                shift += 7
            }
            return nil
        }

        private func readZigZag32() -> Int? {
            guard let raw = readVarInt() else { return nil }
            return (raw >> 1) ^ -(raw & 1)
        }

        private func readZigZag64() -> Int64? {
            guard let raw = readVarInt() else { return nil }
            let value = Int64(raw)
            return (value >> 1) ^ -((value & 1))
        }

        private func readZigZagI16() -> Int? {
            readZigZag32()
        }
    }
}