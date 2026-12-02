import Foundation

enum CloudFileAccess {
    static var activeCoordinatorCancel: DispatchWorkItem?

    static func cancelActive() {
        activeCoordinatorCancel?.cancel()
        activeCoordinatorCancel = nil
    }

    static func ubiquitousDownloadStatus(of url: URL) -> URLUbiquitousItemDownloadingStatus? {
        guard let values = try? url.resourceValues(forKeys: [
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey
        ]), values.isUbiquitousItem == true else { return nil }
        return values.ubiquitousItemDownloadingStatus
    }

    static func needsDownload(at url: URL) -> Bool {
        ubiquitousDownloadStatus(of: url) == .notDownloaded
    }

    enum Availability {
        case local
        case unavailableInCloud
        case failed
    }

    /// Coordinates a read so iCloud can materialize the file; cancels when `cancelActive()` runs.
    @discardableResult
    static func ensureDownloaded(at url: URL, timeout: TimeInterval = 120) -> Availability {
        if !needsDownload(at: url) {
            return .local
        }

        try? FileManager.default.startDownloadingUbiquitousItem(at: url)

        let coordinator = NSFileCoordinator()
        let cancel = DispatchWorkItem { coordinator.cancel() }
        activeCoordinatorCancel = cancel
        defer {
            activeCoordinatorCancel = nil
            cancel.cancel()
        }

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: cancel)

        var coordinationError: NSError?
        var readSucceeded = false
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { readURL in
            if let handle = try? FileHandle(forReadingFrom: readURL) {
                defer { try? handle.close() }
                _ = try? handle.read(upToCount: 1)
                readSucceeded = true
            } else {
                readSucceeded = FileManager.default.isReadableFile(atPath: readURL.path)
            }
        }

        if cancel.isCancelled { return .failed }

        if readSucceeded, !needsDownload(at: url) {
            return .local
        }
        if needsDownload(at: url) || coordinationError != nil {
            return .unavailableInCloud
        }
        return .failed
    }
}