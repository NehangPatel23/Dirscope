import AppKit
import Foundation

/// Queues zip creation for the unsandboxed host background helper (Quick Look cannot write arbitrary destinations).
enum ZipCompressBridge {
    static let darwinNotification = "com.dirscope.pendingZipCompress" as CFString
    private static let pendingFileName = "PendingZip.plist"

    struct ZipEntry: Codable {
        let sourcePath: String
        let entryPath: String
    }

    private static var pendingURL: URL {
        SharedPreferencesStore.preferencesDirectory.appendingPathComponent(pendingFileName)
    }

    static var stagingDirectory: URL {
        SharedPreferencesStore.preferencesDirectory.appendingPathComponent("ZipStaging", isDirectory: true)
    }

    static func installHostHandler() {
        guard !SharedPreferencesStore.isQuickLookExtension else { return }
        ZipHostObserver.shared.install()
        _ = processPendingZipIfNeeded()
    }

    static func queueZipRequest(destination: URL, entries: [ZipEntry]) -> Bool {
        guard !entries.isEmpty else { return false }
        writePendingRequest(destination: destination.path, entries: entries)
        postDarwinNotification()
        ArchiveEntryOpenBridge.startBackgroundOpenHelperIfNeeded()
        return true
    }

    static func requestCompress(items: [FileItem], destinationZip: URL) -> Bool {
        var entries: [ZipEntry] = []
        let fm = FileManager.default

        for item in items where !item.isLoadMoreRow {
            if item.isArchiveEntry {
                guard !item.isDirectory,
                      let data = ArchiveContentLoader.extractEntryData(from: item.url, path: item.relativePath),
                      let staged = stageForZip(data: data, entryPath: item.relativePath.isEmpty ? item.name : item.relativePath) else {
                    continue
                }
                entries.append(ZipEntry(sourcePath: staged.path, entryPath: item.relativePath.isEmpty ? item.name : item.relativePath))
            } else if item.isDirectory {
                entries.append(ZipEntry(sourcePath: item.url.path, entryPath: item.name + "/"))
            } else {
                guard fm.isReadableFile(atPath: item.url.path) else { continue }
                entries.append(ZipEntry(sourcePath: item.url.path, entryPath: item.name))
            }
        }

        guard !entries.isEmpty else { return false }

        writePendingRequest(destination: destinationZip.path, entries: entries)
        postDarwinNotification()
        ArchiveEntryOpenBridge.startBackgroundOpenHelperIfNeeded()
        return true
    }

    @discardableResult
    static func processPendingZipIfNeeded() -> Bool {
        guard !SharedPreferencesStore.isQuickLookExtension else { return false }
        guard FileManager.default.fileExists(atPath: pendingURL.path),
              let data = try? Data(contentsOf: pendingURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let destination = plist["destination"] as? String,
              let rawEntries = plist["entries"] as? [[String: String]] else {
            return false
        }

        try? FileManager.default.removeItem(at: pendingURL)

        let entries: [ZipEntry] = rawEntries.compactMap { dict in
            guard let source = dict["sourcePath"], let entry = dict["entryPath"] else { return nil }
            return ZipEntry(sourcePath: source, entryPath: entry)
        }
        guard !entries.isEmpty else { return false }

        return buildZip(at: URL(fileURLWithPath: destination), entries: entries)
    }

    static func stageFileForZip(data: Data, entryPath: String) -> URL? {
        stageForZip(data: data, entryPath: entryPath)
    }

    private static func stageForZip(data: Data, entryPath: String) -> URL? {
        let safeName = entryPath.replacingOccurrences(of: "/", with: "_")
        let directory = stagingDirectory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let staged = directory.appendingPathComponent(safeName)
            if FileManager.default.fileExists(atPath: staged.path) {
                try FileManager.default.removeItem(at: staged)
            }
            try data.write(to: staged, options: .atomic)
            return staged
        } catch {
            return nil
        }
    }

    private static func buildZip(at destination: URL, entries: [ZipEntry]) -> Bool {
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            try? fm.removeItem(at: destination)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = URL(fileURLWithPath: "/")

        var arguments = ["-r", "-q", destination.path]
        for entry in entries {
            if entry.entryPath.hasSuffix("/") {
                arguments.append(entry.sourcePath)
            } else {
                arguments.append("-j")
                arguments.append(entry.sourcePath)
            }
        }

        // Rebuild with per-entry paths for a proper archive layout.
        arguments = ["-r", "-q", destination.path]
        for entry in entries where entry.entryPath.hasSuffix("/") {
            arguments.append(entry.sourcePath)
        }
        for entry in entries where !entry.entryPath.hasSuffix("/") {
            process.arguments = ["-j", "-q", destination.path, entry.sourcePath]
            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus != 0 { return false }
            } catch {
                return false
            }
        }

        if entries.contains(where: { $0.entryPath.hasSuffix("/") }) {
            process.arguments = arguments
            do {
                try process.run()
                process.waitUntilExit()
                return process.terminationStatus == 0
            } catch {
                return false
            }
        }

        return fm.fileExists(atPath: destination.path)
    }

    private static func writePendingRequest(destination: String, entries: [ZipEntry]) {
        let encoded: [[String: String]] = entries.map {
            ["sourcePath": $0.sourcePath, "entryPath": $0.entryPath]
        }
        let plist: [String: Any] = [
            "destination": destination,
            "entries": encoded,
            "timestamp": Date().timeIntervalSince1970
        ]
        let directory = pendingURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else {
            return
        }
        try? data.write(to: pendingURL, options: .atomic)
    }

    private static func postDarwinNotification() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(darwinNotification),
            nil,
            nil,
            true
        )
    }
}

private final class ZipHostObserver {
    static let shared = ZipHostObserver()
    private var token: UnsafeMutableRawPointer?

    func install() {
        guard token == nil else { return }
        let observerToken = UnsafeMutableRawPointer(Unmanaged.passRetained(ZipObserverBox()).toOpaque())
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            observerToken,
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    _ = ZipCompressBridge.processPendingZipIfNeeded()
                }
            },
            ZipCompressBridge.darwinNotification,
            nil,
            .deliverImmediately
        )
        token = observerToken
    }
}

private final class ZipObserverBox {}