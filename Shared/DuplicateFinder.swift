import Foundation

final class DuplicateFinder {
    struct ScanResult {
        let duplicateItems: [FileItem]
        let scannedFileCount: Int
        let timedOut: Bool
        let hitFileCap: Bool
    }

    private var task: Task<Void, Never>?
    private(set) var isRunning = false

    func cancel() {
        task?.cancel()
        task = nil
        isRunning = false
    }

    func findDuplicates(
        in root: URL,
        completion: @escaping (ScanResult) -> Void
    ) {
        cancel()
        guard root.hasDirectoryPath else {
            completion(ScanResult(duplicateItems: [], scannedFileCount: 0, timedOut: false, hitFileCap: false))
            return
        }

        let deadline = Date().addingTimeInterval(30)
        let maxFiles = 5_000
        isRunning = true

        task = Task {
            let result = await UtilityWorkLimiter.shared.perform {
                Self.scan(
                    root: root,
                    deadline: deadline,
                    maxFiles: maxFiles
                )
            }
            let cancelled = Task.isCancelled
            await MainActor.run {
                self.isRunning = false
                self.task = nil
                guard !cancelled else { return }
                completion(result)
            }
        }
    }

    private static func scan(
        root: URL,
        deadline: Date,
        maxFiles: Int
    ) -> ScanResult {
        let fm = FileManager.default
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !PreviewSettings.showHiddenFiles {
            options.insert(.skipsHiddenFiles)
        }

        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .creationDateKey,
            .contentAccessDateKey,
            .addedToDirectoryDateKey
        ]

        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: options
        ) else {
            return ScanResult(duplicateItems: [], scannedFileCount: 0, timedOut: false, hitFileCap: false)
        }

        var bySize: [Int64: [URL]] = [:]
        var scanned = 0
        var timedOut = false
        var hitCap = false

        while let next = enumerator.nextObject() as? URL {
            if Task.isCancelled { break }
            if Date() > deadline {
                timedOut = true
                break
            }
            if scanned >= maxFiles {
                hitCap = true
                break
            }

            guard let values = try? next.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  let size = values.fileSize,
                  size >= 1 else { continue }

            scanned += 1
            let key = Int64(size)
            bySize[key, default: []].append(next)
        }

        var duplicateURLs: [URL] = []
        let probeDimensions = PreviewSettings.isColumnVisible(.dimensions)

        for (_, urls) in bySize where urls.count > 1 {
            if Task.isCancelled { break }
            if Date() > deadline {
                timedOut = true
                break
            }

            var byHash: [String: [URL]] = [:]
            for url in urls {
                if Task.isCancelled { break }
                if Date() > deadline {
                    timedOut = true
                    break
                }
                guard let hash = FileChecksum.sha256Hex(fileURL: url) else { continue }
                byHash[hash, default: []].append(url)
            }
            for (_, cluster) in byHash where cluster.count > 1 {
                duplicateURLs.append(contentsOf: cluster)
            }
        }

        let items: [FileItem] = duplicateURLs.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return FileItem.from(url: url, resourceValues: values, probeImageDimensions: probeDimensions)
        }

        return ScanResult(
            duplicateItems: FolderContentLoader.sorted(items),
            scannedFileCount: scanned,
            timedOut: timedOut,
            hitFileCap: hitCap
        )
    }
}