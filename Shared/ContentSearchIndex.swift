import Foundation

final class ContentSearchRunner {
    private var task: Task<Void, Never>?
    private(set) var isRunning = false

    func cancel() {
        task?.cancel()
        task = nil
        isRunning = false
    }

    func search(
        root: URL,
        query: String,
        isArchivePreview: Bool,
        completion: @escaping ([FileItem]) -> Void
    ) {
        cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isArchivePreview, root.hasDirectoryPath else {
            completion([])
            return
        }

        let needle = trimmed.lowercased()
        let deadline = Date().addingTimeInterval(5)
        isRunning = true

        task = Task {
            var results: [FileItem] = []
            let fm = FileManager.default
            let keys: Set<URLResourceKey> = [
                .isRegularFileKey,
                .isDirectoryKey,
                .fileSizeKey,
                .contentModificationDateKey,
                .creationDateKey,
                .contentAccessDateKey,
                .addedToDirectoryDateKey
            ]

            var enumerationOptions: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
            if !PreviewSettings.showHiddenFiles {
                enumerationOptions.insert(.skipsHiddenFiles)
            }

            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: Array(keys),
                options: enumerationOptions
            ) else {
                await MainActor.run { completion([]) }
                return
            }

            while let next = enumerator.nextObject() as? URL {
                if Task.isCancelled { break }
                if Date() > deadline { break }
                if results.count >= 2_000 { break }

                guard let values = try? next.resourceValues(forKeys: keys),
                      values.isRegularFile == true else { continue }
                if Self.isLikelyBinary(next) { continue }

                let matches = await UtilityWorkLimiter.shared.perform {
                    Self.fileContains(needle: needle, in: next)
                }
                guard matches else { continue }
                let probeDimensions = PreviewSettings.isColumnVisible(.dimensions)
                results.append(
                    FileItem.from(
                        url: next,
                        resourceValues: values,
                        probeImageDimensions: probeDimensions
                    )
                )
            }

            let sorted = FolderContentLoader.sorted(results)
            let cancelled = Task.isCancelled
            await MainActor.run {
                self.isRunning = false
                self.task = nil
                guard !cancelled else { return }
                completion(sorted)
            }
        }
    }

    private static let maxReadBytes = 256 * 1024

    private static let binaryExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "tif", "tiff", "bmp", "ico", "icns",
        "mp4", "mov", "m4v", "avi", "mkv", "webm", "mp3", "m4a", "aac", "wav", "flac", "aiff",
        "zip", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "iso",
        "exe", "dll", "dylib", "so", "o", "a", "class", "wasm",
        "woff", "woff2", "ttf", "otf",
        "sqlite", "db"
    ]

    private static func isLikelyBinary(_ url: URL) -> Bool {
        binaryExtensions.contains(url.pathExtension.lowercased())
    }

    private static func fileContains(needle: String, in url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: maxReadBytes)) ?? Data()
        guard !data.isEmpty else { return false }
        if data.contains(0) { return false }

        guard let text = decodedText(from: data), looksLikeText(text) else { return false }
        return text.range(of: needle, options: .caseInsensitive) != nil
    }

    private static func decodedText(from data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .utf16) { return text }
        return String(data: data, encoding: .isoLatin1)
    }

    private static func looksLikeText(_ text: String) -> Bool {
        var checked = 0
        var control = 0
        for scalar in text.unicodeScalars {
            if checked >= 2_048 { break }
            checked += 1
            if scalar.value < 0x09 || (scalar.value > 0x0D && scalar.value < 0x20) {
                control += 1
            }
        }
        guard checked > 0 else { return false }
        return Double(control) / Double(checked) < 0.05
    }
}