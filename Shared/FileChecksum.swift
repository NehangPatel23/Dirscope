import CryptoKit
import Foundation

enum FileChecksum {
    static func sha256Hex(for item: FileItem) -> String? {
        if item.isArchiveEntry {
            guard !item.isDirectory,
                  let data = ArchiveContentLoader.extractEntryData(from: item.url, path: item.relativePath) else {
                return nil
            }
            return sha256Hex(data: data)
        }
        guard !item.isDirectory else { return nil }
        return sha256Hex(fileURL: item.url)
    }

    static func sha256Hex(fileURL: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 1_048_576)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}