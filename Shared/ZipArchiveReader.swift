import Foundation
import zlib

enum ZipArchiveReader {
    private static let localHeaderSignature: UInt32 = 0x04034b50
    private static let centralDirectorySignature: UInt32 = 0x02014b50
    private static let endOfCentralDirectorySignature: UInt32 = 0x06054b50
    private static let zip64EndOfCentralDirectoryLocatorSignature: UInt32 = 0x07064b50
    private static let zip64EndOfCentralDirectorySignature: UInt32 = 0x06064b50

    private static let zip64ExtraFieldID: UInt16 = 0x0001
    private static let uint32Max: UInt32 = 0xFFFF_FFFF
    private static let uint16Max: UInt16 = 0xFFFF

    struct EntryInfo: Equatable {
        let path: String
        let uncompressedSize: Int64
        let modificationDate: Date?
        let isDirectory: Bool
    }

    struct Entry {
        let path: String
        let compressionMethod: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let modificationDate: Date?
        let localHeaderOffset: UInt64

        var isDirectory: Bool { path.hasSuffix("/") }

        var info: EntryInfo {
            EntryInfo(
                path: path,
                uncompressedSize: isDirectory ? 0 : Int64(bitPattern: uncompressedSize),
                modificationDate: modificationDate,
                isDirectory: isDirectory
            )
        }
    }

    static func listEntryPaths(in data: Data) -> [String] {
        entries(in: data).map(\.path)
    }

    static func listEntryInfos(in data: Data) -> [EntryInfo] {
        entries(in: data).map(\.info)
    }

    /// True when any entry uses legacy ZIP encryption.
    static func containsEncryptedEntries(in data: Data) -> Bool {
        guard let end = locateEndOfCentralDirectory(in: data) else { return false }

        let totalEntries = Int(end.totalEntries)
        let centralDirectoryOffset = Int(end.centralDirectoryOffset)
        guard totalEntries > 0, centralDirectoryOffset < data.count else { return false }

        var offset = centralDirectoryOffset
        for _ in 0..<totalEntries {
            guard offset + 46 <= data.count else { break }
            guard readUInt32(data, offset) == centralDirectorySignature else { break }

            let generalPurposeFlag = readUInt16(data, offset + 8)
            if generalPurposeFlag & 0x1 != 0 { return true }

            let fileNameLength = Int(readUInt16(data, offset + 28))
            let extraFieldLength = Int(readUInt16(data, offset + 30))
            let commentLength = Int(readUInt16(data, offset + 32))
            offset = offset + 46 + fileNameLength + extraFieldLength + commentLength
        }
        return false
    }

    static func extractEntry(path: String, from data: Data) -> Data? {
        guard let entry = matchingEntry(for: path, in: entries(in: data)) else {
            return nil
        }
        return extract(entry: entry, from: data)
    }

    private struct EndOfCentralDirectory {
        let eocdOffset: Int
        let totalEntries: UInt64
        let centralDirectoryOffset: UInt64
    }

    private static func entries(in data: Data) -> [Entry] {
        guard let end = locateEndOfCentralDirectory(in: data) else { return [] }

        let totalEntries = Int(end.totalEntries)
        let centralDirectoryOffset = Int(end.centralDirectoryOffset)
        guard totalEntries > 0, centralDirectoryOffset < data.count else { return [] }

        var result: [Entry] = []
        var offset = centralDirectoryOffset

        for _ in 0..<totalEntries {
            guard offset + 46 <= data.count else { break }
            guard readUInt32(data, offset) == centralDirectorySignature else { break }

            let dosTime = readUInt16(data, offset + 12)
            let dosDate = readUInt16(data, offset + 14)
            let compressionMethod = readUInt16(data, offset + 10)
            var compressedSize = UInt64(readUInt32(data, offset + 20))
            var uncompressedSize = UInt64(readUInt32(data, offset + 24))
            let fileNameLength = Int(readUInt16(data, offset + 28))
            let extraFieldLength = Int(readUInt16(data, offset + 30))
            let commentLength = Int(readUInt16(data, offset + 32))
            var localHeaderOffset = UInt64(readUInt32(data, offset + 42))

            let nameStart = offset + 46
            let nameEnd = nameStart + fileNameLength
            guard nameEnd <= data.count else { break }

            let extraStart = nameEnd
            let extraEnd = extraStart + extraFieldLength
            guard extraEnd <= data.count else { break }

            if compressedSize == UInt64(uint32Max)
                || uncompressedSize == UInt64(uint32Max)
                || localHeaderOffset == UInt64(uint32Max) {
                let zip64 = parseZip64ExtraField(
                    data,
                    offset: extraStart,
                    length: extraFieldLength,
                    needsUncompressed: uncompressedSize == UInt64(uint32Max),
                    needsCompressed: compressedSize == UInt64(uint32Max),
                    needsLocalOffset: localHeaderOffset == UInt64(uint32Max)
                )
                if compressedSize == UInt64(uint32Max), let value = zip64?.compressedSize {
                    compressedSize = value
                }
                if uncompressedSize == UInt64(uint32Max), let value = zip64?.uncompressedSize {
                    uncompressedSize = value
                }
                if localHeaderOffset == UInt64(uint32Max), let value = zip64?.localHeaderOffset {
                    localHeaderOffset = value
                }
            }

            let path = String(data: data[nameStart..<nameEnd], encoding: .utf8) ?? ""
            if !path.isEmpty {
                result.append(
                    Entry(
                        path: path,
                        compressionMethod: compressionMethod,
                        compressedSize: compressedSize,
                        uncompressedSize: uncompressedSize,
                        modificationDate: dateFromDOS(date: dosDate, time: dosTime),
                        localHeaderOffset: localHeaderOffset
                    )
                )
            }

            offset = extraEnd + commentLength
        }

        return result
    }

    private struct Zip64ExtraField {
        let uncompressedSize: UInt64?
        let compressedSize: UInt64?
        let localHeaderOffset: UInt64?
    }

    private static func parseZip64ExtraField(
        _ data: Data,
        offset: Int,
        length: Int,
        needsUncompressed: Bool,
        needsCompressed: Bool,
        needsLocalOffset: Bool
    ) -> Zip64ExtraField? {
        guard length >= 4, offset + length <= data.count else { return nil }

        var cursor = offset
        let end = offset + length

        while cursor + 4 <= end {
            let headerID = readUInt16(data, cursor)
            let fieldLength = Int(readUInt16(data, cursor + 2))
            cursor += 4
            guard cursor + fieldLength <= end else { break }

            if headerID == zip64ExtraFieldID {
                var fieldOffset = cursor
                var uncompressed: UInt64?
                var compressed: UInt64?
                var localOffset: UInt64?

                if needsUncompressed, fieldOffset + 8 <= cursor + fieldLength {
                    uncompressed = readUInt64(data, fieldOffset)
                    fieldOffset += 8
                }
                if needsCompressed, fieldOffset + 8 <= cursor + fieldLength {
                    compressed = readUInt64(data, fieldOffset)
                    fieldOffset += 8
                }
                if needsLocalOffset, fieldOffset + 8 <= cursor + fieldLength {
                    localOffset = readUInt64(data, fieldOffset)
                }

                return Zip64ExtraField(
                    uncompressedSize: uncompressed,
                    compressedSize: compressed,
                    localHeaderOffset: localOffset
                )
            }

            cursor += fieldLength
        }

        return nil
    }

    private static func extract(entry: Entry, from data: Data) -> Data? {
        let offset = Int(entry.localHeaderOffset)
        guard offset + 30 <= data.count else { return nil }
        guard readUInt32(data, offset) == localHeaderSignature else { return nil }

        let fileNameLength = Int(readUInt16(data, offset + 26))
        let extraFieldLength = Int(readUInt16(data, offset + 28))
        let extraStart = offset + 30 + fileNameLength
        let dataStart = extraStart + extraFieldLength

        var compressedSize = entry.compressedSize
        var uncompressedSize = entry.uncompressedSize

        if compressedSize == UInt64(uint32Max) || uncompressedSize == UInt64(uint32Max) {
            let zip64 = parseZip64ExtraField(
                data,
                offset: extraStart,
                length: extraFieldLength,
                needsUncompressed: uncompressedSize == UInt64(uint32Max),
                needsCompressed: compressedSize == UInt64(uint32Max),
                needsLocalOffset: false
            )
            if compressedSize == UInt64(uint32Max), let value = zip64?.compressedSize {
                compressedSize = value
            }
            if uncompressedSize == UInt64(uint32Max), let value = zip64?.uncompressedSize {
                uncompressedSize = value
            }
        }

        let dataEnd = dataStart + Int(compressedSize)
        guard dataEnd <= data.count else { return nil }

        let compressedData = Data(data[dataStart..<dataEnd])
        switch entry.compressionMethod {
        case 0:
            return compressedData
        case 8:
            let hint = uncompressedSize <= UInt64(UInt32.max) ? UInt32(uncompressedSize) : 0
            return inflateDeflate(compressedData, uncompressedSizeHint: hint)
        default:
            return nil
        }
    }

    private static func matchingEntry(for path: String, in entries: [Entry]) -> Entry? {
        let normalized = normalize(path)
        if let exact = entries.first(where: { normalize($0.path) == normalized }) {
            return exact
        }
        return entries.first { entry in
            let entryPath = normalize(entry.path)
            return entryPath.hasSuffix("/\(normalized)") || entryPath.hasSuffix(normalized)
        }
    }

    private static func inflateDeflate(_ data: Data, uncompressedSizeHint: UInt32) -> Data? {
        guard !data.isEmpty else { return Data() }

        var stream = z_stream()
        let initResult = inflateInit2_(
            &stream,
            -Int32(MAX_WBITS),
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initResult == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        let initialCapacity = max(
            Int(uncompressedSizeHint),
            data.count * 4,
            64
        )
        var output = [UInt8](repeating: 0, count: initialCapacity)

        var status: Int32 = Z_OK
        let inputConsumed = data.withUnsafeBytes { inputBuffer -> Bool in
            guard let inputPtr = inputBuffer.bindMemory(to: Bytef.self).baseAddress else { return false }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inputPtr)
            stream.avail_in = uInt(inputBuffer.count)
            return true
        }
        guard inputConsumed else { return nil }

        while true {
            let produced = output.withUnsafeMutableBytes { outputBuffer -> Int in
                guard let outputPtr = outputBuffer.bindMemory(to: Bytef.self).baseAddress else { return 0 }
                stream.next_out = outputPtr
                stream.avail_out = uInt(outputBuffer.count)
                status = inflate(&stream, Z_FINISH)
                return outputBuffer.count - Int(stream.avail_out)
            }

            if status == Z_STREAM_END {
                return Data(output.prefix(produced))
            }

            if status == Z_BUF_ERROR || (status == Z_OK && produced == output.count) {
                output.append(contentsOf: [UInt8](repeating: 0, count: max(output.count, 64_384)))
                continue
            }

            return nil
        }
    }

    private static func locateEndOfCentralDirectory(in data: Data) -> EndOfCentralDirectory? {
        let minimumSize = 22
        guard data.count >= minimumSize else { return nil }

        let maxCommentLength = 65_535
        let searchStart = max(0, data.count - minimumSize - maxCommentLength)
        var offset = data.count - minimumSize
        while offset >= searchStart {
            if readUInt32(data, offset) == endOfCentralDirectorySignature {
                return parseEndOfCentralDirectory(data, eocdOffset: offset)
            }
            offset -= 1
        }
        return nil
    }

    private static func parseEndOfCentralDirectory(_ data: Data, eocdOffset: Int) -> EndOfCentralDirectory? {
        var totalEntries = UInt64(readUInt16(data, eocdOffset + 10))
        var centralDirectoryOffset = UInt64(readUInt32(data, eocdOffset + 16))

        let needsZip64 = totalEntries == UInt64(uint16Max)
            || centralDirectoryOffset == UInt64(uint32Max)
            || readUInt16(data, eocdOffset + 8) == uint16Max
            || readUInt32(data, eocdOffset + 12) == uint32Max

        if needsZip64, let zip64 = locateZip64EndOfCentralDirectory(in: data, near: eocdOffset) {
            totalEntries = zip64.totalEntries
            centralDirectoryOffset = zip64.centralDirectoryOffset
        }

        return EndOfCentralDirectory(
            eocdOffset: eocdOffset,
            totalEntries: totalEntries,
            centralDirectoryOffset: centralDirectoryOffset
        )
    }

    private struct Zip64EndOfCentralDirectory {
        let totalEntries: UInt64
        let centralDirectoryOffset: UInt64
    }

    private static func locateZip64EndOfCentralDirectory(
        in data: Data,
        near eocdOffset: Int
    ) -> Zip64EndOfCentralDirectory? {
        let locatorSize = 20
        let searchStart = max(0, eocdOffset - 128_000)
        var offset = eocdOffset - locatorSize
        while offset >= searchStart {
            if readUInt32(data, offset) == zip64EndOfCentralDirectoryLocatorSignature {
                let eocd64Offset = Int(readUInt64(data, offset + 8))
                guard eocd64Offset + 56 <= data.count else { return nil }
                guard readUInt32(data, eocd64Offset) == zip64EndOfCentralDirectorySignature else {
                    return nil
                }
                return Zip64EndOfCentralDirectory(
                    totalEntries: readUInt64(data, eocd64Offset + 32),
                    centralDirectoryOffset: readUInt64(data, eocd64Offset + 48)
                )
            }
            offset -= 1
        }
        return nil
    }

    private static func dateFromDOS(date dosDate: UInt16, time dosTime: UInt16) -> Date? {
        let second = Int(dosTime & 0x1F) * 2
        let minute = Int((dosTime >> 5) & 0x3F)
        let hour = Int((dosTime >> 11) & 0x1F)
        let day = Int(dosDate & 0x1F)
        let month = Int((dosDate >> 5) & 0x0F)
        let year = Int((dosDate >> 9) & 0x7F) + 1980

        guard (1...12).contains(month), (1...31).contains(day) else { return nil }

        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return Calendar.current.date(from: components)
    }

    private static func normalize(_ path: String) -> String {
        var normalized = path
        if normalized.hasPrefix("./") {
            normalized = String(normalized.dropFirst(2))
        }
        return normalized
    }

    private static func readUInt16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func readUInt64(_ data: Data, _ offset: Int) -> UInt64 {
        UInt64(readUInt32(data, offset)) | (UInt64(readUInt32(data, offset + 4)) << 32)
    }
}