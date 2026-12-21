import Foundation
import UniformTypeIdentifiers

enum BinaryHexPreview {
    static let maxInspectBytes = 1_048_576
    private static let bytesPerRow = 16

    static func prefersHexPreview(fileName: String) -> Bool {
        let ext = URL(fileURLWithPath: fileName).pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return false }
        if type.conforms(to: .text)
            || type.conforms(to: .sourceCode)
            || type.conforms(to: .plainText)
            || type.conforms(to: .image)
            || type.conforms(to: .pdf)
            || type.conforms(to: .audiovisualContent)
            || type.conforms(to: .audio)
            || type.conforms(to: .movie)
            || type.conforms(to: .archive) {
            return false
        }
        if type.conforms(to: .executable) || type.conforms(to: .unixExecutable) {
            return true
        }
        // `public.data` is the parent of nearly every file type. Only treat a type
        // as a raw hex dump when it is declared as opaque data, not merely conforming to it.
        return type.identifier == UTType.data.identifier
    }

    static func format(data: Data) -> String {
        guard !data.isEmpty else { return "" }
        let inspected = data.prefix(maxInspectBytes)
        var lines: [String] = []
        lines.reserveCapacity(inspected.count / bytesPerRow + 2)

        for offset in stride(from: 0, to: inspected.count, by: bytesPerRow) {
            let end = min(offset + bytesPerRow, inspected.count)
            let row = inspected[offset..<end]
            var hexParts: [String] = []
            hexParts.reserveCapacity(bytesPerRow)
            for byte in row {
                hexParts.append(String(format: "%02X", byte))
            }
            let hexColumn = hexParts.joined(separator: " ")
            let paddedHex = hexColumn.padding(
                toLength: bytesPerRow * 3 - 1,
                withPad: " ",
                startingAt: 0
            )
            let ascii = row.map { asciiCharacter(for: $0) }.joined()
            lines.append(String(format: "%08X  %@  %@", offset, paddedHex, ascii))
        }

        if data.count > maxInspectBytes {
            lines.append("")
            lines.append("… Showing first \(ByteCountFormatter.string(fromByteCount: Int64(maxInspectBytes), countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)) …")
        }
        return lines.joined(separator: "\n")
    }

    private static func asciiCharacter(for byte: UInt8) -> String {
        if (0x20...0x7e).contains(byte), let scalar = UnicodeScalar(UInt32(byte)) {
            return String(Character(scalar))
        }
        return "."
    }
}