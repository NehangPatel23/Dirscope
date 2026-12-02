import Foundation

final class FolderSizeRollup {
    static let shared = FolderSizeRollup()

    private let lock = NSLock()
    private var workGeneration = 0
    private var inFlight: Set<String> = []

    private init() {}

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !inFlight.isEmpty
    }

    func cancelAll() {
        lock.lock()
        workGeneration += 1
        inFlight.removeAll()
        lock.unlock()
    }

    func schedule(
        directoryURL: URL,
        itemID: String,
        listingGeneration: Int,
        captureGeneration: @escaping () -> Int,
        onComplete: @escaping (Int64) -> Void
    ) {
        lock.lock()
        let generation = workGeneration
        guard !inFlight.contains(itemID) else {
            lock.unlock()
            return
        }
        inFlight.insert(itemID)
        lock.unlock()

        Task.detached(priority: .utility) {
            let size = await UtilityWorkLimiter.shared.perform {
                Self.recursiveSize(of: directoryURL, maxFiles: 50_000, maxDepth: 64)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let stillValid = generation == self.workGeneration
                self.inFlight.remove(itemID)
                self.lock.unlock()

                guard stillValid, captureGeneration() == listingGeneration, let size else { return }
                onComplete(size)
            }
        }
    }

    private static func recursiveSize(
        of url: URL,
        maxFiles: Int,
        maxDepth: Int,
        depth: Int = 0
    ) -> Int64? {
        guard depth <= maxDepth else { return nil }
        let fm = FileManager.default
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !PreviewSettings.showHiddenFiles {
            options.insert(.skipsHiddenFiles)
        }

        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]
        guard let contents = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: options
        ) else {
            return nil
        }

        var total: Int64 = 0
        var counted = 0

        for child in contents {
            if Task.isCancelled { return nil }
            counted += 1
            if counted > maxFiles { return nil }

            guard let values = try? child.resourceValues(forKeys: keys) else { continue }
            if values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            } else if values.isDirectory == true {
                guard let nested = recursiveSize(
                    of: child,
                    maxFiles: maxFiles - counted,
                    maxDepth: maxDepth,
                    depth: depth + 1
                ) else { return nil }
                total += nested
            }
        }

        return total
    }
}