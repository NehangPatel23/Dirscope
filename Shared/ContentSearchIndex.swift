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

    private static func fileContains(needle: String, in url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: maxReadBytes)) ?? Data()
        guard !data.isEmpty else { return false }

        if let text = String(data: data, encoding: .utf8) {
            return text.range(of: needle, options: .caseInsensitive) != nil
        }
        if let text = String(data: data, encoding: .isoLatin1) {
            return text.range(of: needle, options: .caseInsensitive) != nil
        }
        return false
    }
}