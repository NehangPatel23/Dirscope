import Foundation
import Darwin

/// Requests read-only DMG mounts from the host background helper (Quick Look cannot run `hdiutil`).
enum ArchiveDMGMountBridge {
    private static let darwinNotification = "com.dirscope.mountDMG" as CFString
    private static let pendingFileName = "PendingMount.plist"
    private static let resultFileName = "MountResult.plist"
    private static let detachFileName = "PendingDetach.plist"
    static let mountRequestTimeout: TimeInterval = 60 * 10

    private static var pendingURL: URL {
        SharedPreferencesStore.preferencesDirectory.appendingPathComponent(pendingFileName)
    }

    private static var resultURL: URL {
        SharedPreferencesStore.preferencesDirectory.appendingPathComponent(resultFileName)
    }

    private static var detachURL: URL {
        SharedPreferencesStore.preferencesDirectory.appendingPathComponent(detachFileName)
    }

    static var mountsRootDirectory: URL {
        SharedPreferencesStore.preferencesDirectory.appendingPathComponent("DMGMounts", isDirectory: true)
    }

    struct MountResult: Equatable {
        let dmgPath: String
        let mountPath: String
        let status: String
        let error: String?
        let timestamp: TimeInterval
    }

    struct MountHelperStatus {
        let helperRunning: Bool
        let activeMounts: Int
    }

    static func installHostHandler() {
        guard !SharedPreferencesStore.isQuickLookExtension else { return }
        MountHostObserver.shared.install()
        _ = processPendingMountIfNeeded()
        _ = processPendingDetachIfNeeded()
    }

    static func mountHelperStatus() -> MountHelperStatus {
        MountHelperStatus(
            helperRunning: ArchiveEntryOpenBridge.isBackgroundHelperRunning(),
            activeMounts: loadAllMountResults().filter { $0.status == "mounted" }.count
        )
    }

    static func requestMount(dmgURL: URL) {
        let requestID = UUID().uuidString
        let mountPoint = mountsRootDirectory.appendingPathComponent(requestID, isDirectory: true)
        writePendingRequest(dmgPath: dmgURL.standardizedFileURL.path, mountPoint: mountPoint.path, requestID: requestID)
        postDarwinNotification()
        if SharedPreferencesStore.isQuickLookExtension {
            ArchiveEntryOpenBridge.startBackgroundOpenHelperIfNeeded()
        } else {
            ArchiveEntryOpenBridge.startBackgroundOpenHelperIfNeeded()
        }
        scheduleLaunchRetries()
    }

    static func requestDetach(mountPath: String) {
        let plist: [String: Any] = [
            "mountPath": mountPath,
            "timestamp": Date().timeIntervalSince1970
        ]
        writePlist(plist, to: detachURL)
        postDarwinNotification()
        ArchiveEntryOpenBridge.startBackgroundOpenHelperIfNeeded()
    }

    static func mountResult(for dmgURL: URL) -> MountResult? {
        loadAllMountResults().first {
            URL(fileURLWithPath: $0.dmgPath).standardizedFileURL == dmgURL.standardizedFileURL
        }
    }

    static func mountPath(for dmgURL: URL) -> String? {
        guard let result = mountResult(for: dmgURL),
              result.status == "mounted",
              FileManager.default.fileExists(atPath: result.mountPath) else {
            return nil
        }
        return result.mountPath
    }

    static func addResultObserver(_ handler: @escaping () -> Void) -> UnsafeMutableRawPointer {
        let token = UnsafeMutableRawPointer(Unmanaged.passRetained(MountObserverBox(handler)).toOpaque())
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            token,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let box = Unmanaged<MountObserverBox>.fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async(execute: box.handler)
            },
            darwinNotification,
            nil,
            .deliverImmediately
        )
        return token
    }

    static func removeResultObserver(_ token: UnsafeMutableRawPointer) {
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            token,
            CFNotificationName(darwinNotification),
            nil
        )
        Unmanaged<MountObserverBox>.fromOpaque(token).release()
    }

    @discardableResult
    static func processPendingMountIfNeeded() -> Bool {
        guard !SharedPreferencesStore.isQuickLookExtension else { return false }
        guard FileManager.default.fileExists(atPath: pendingURL.path),
              let plist = loadPlist(at: pendingURL),
              let dmgPath = plist["path"] as? String,
              let mountPoint = plist["mountPoint"] as? String else {
            return false
        }

        try? FileManager.default.removeItem(at: pendingURL)

        let dmgURL = URL(fileURLWithPath: dmgPath)
        guard FileManager.default.isReadableFile(atPath: dmgURL.path) else {
            writeMountResult(dmgPath: dmgPath, mountPath: mountPoint, status: "failed", error: "DMG not readable")
            postDarwinNotification()
            return false
        }

        do {
            try FileManager.default.createDirectory(at: URL(fileURLWithPath: mountPoint, isDirectory: true), withIntermediateDirectories: true)
        } catch {
            writeMountResult(dmgPath: dmgPath, mountPath: mountPoint, status: "failed", error: error.localizedDescription)
            postDarwinNotification()
            return false
        }

        let attach = runHdiutil(arguments: [
            "attach",
            "-nobrowse",
            "-readonly",
            "-mountpoint", mountPoint,
            dmgPath
        ])

        if attach.status == 0, FileManager.default.fileExists(atPath: mountPoint) {
            writeMountResult(dmgPath: dmgPath, mountPath: mountPoint, status: "mounted", error: nil)
            scheduleDetachTimeout(mountPath: mountPoint)
            postDarwinNotification()
            return true
        }

        let message = attach.stderr.isEmpty ? "hdiutil attach failed (\(attach.status))" : attach.stderr
        writeMountResult(dmgPath: dmgPath, mountPath: mountPoint, status: "failed", error: message)
        postDarwinNotification()
        return false
    }

    @discardableResult
    static func processPendingDetachIfNeeded() -> Bool {
        guard !SharedPreferencesStore.isQuickLookExtension else { return false }
        guard FileManager.default.fileExists(atPath: detachURL.path),
              let plist = loadPlist(at: detachURL),
              let mountPath = plist["mountPath"] as? String else {
            return false
        }
        try? FileManager.default.removeItem(at: detachURL)
        detachVolume(at: mountPath)
        removeMountResult(mountPath: mountPath)
        postDarwinNotification()
        return true
    }

    static func detachVolume(at mountPath: String) {
        guard FileManager.default.fileExists(atPath: mountPath) else { return }
        _ = runHdiutil(arguments: ["detach", mountPath, "-force"])
    }

    // MARK: - Private

    private static func writePendingRequest(dmgPath: String, mountPoint: String, requestID: String) {
        let plist: [String: Any] = [
            "path": dmgPath,
            "mountPoint": mountPoint,
            "requestID": requestID,
            "timestamp": Date().timeIntervalSince1970
        ]
        writePlist(plist, to: pendingURL)
    }

    private static func writeMountResult(dmgPath: String, mountPath: String, status: String, error: String?) {
        var results = loadAllMountResults().filter { $0.dmgPath != dmgPath }
        results.append(
            MountResult(
                dmgPath: dmgPath,
                mountPath: mountPath,
                status: status,
                error: error,
                timestamp: Date().timeIntervalSince1970
            )
        )
        persistMountResults(results)
    }

    private static func removeMountResult(mountPath: String) {
        let filtered = loadAllMountResults().filter { $0.mountPath != mountPath }
        persistMountResults(filtered)
    }

    private static func loadAllMountResults() -> [MountResult] {
        guard let plist = loadPlist(at: resultURL),
              let array = plist["mounts"] as? [[String: Any]] else {
            return []
        }
        return array.compactMap { entry in
            guard let dmgPath = entry["dmgPath"] as? String,
                  let mountPath = entry["mountPath"] as? String,
                  let status = entry["status"] as? String else {
                return nil
            }
            return MountResult(
                dmgPath: dmgPath,
                mountPath: mountPath,
                status: status,
                error: entry["error"] as? String,
                timestamp: entry["timestamp"] as? TimeInterval ?? 0
            )
        }
    }

    private static func persistMountResults(_ results: [MountResult]) {
        let array: [[String: Any]] = results.map { result in
            var dict: [String: Any] = [
                "dmgPath": result.dmgPath,
                "mountPath": result.mountPath,
                "status": result.status,
                "timestamp": result.timestamp
            ]
            if let error = result.error {
                dict["error"] = error
            }
            return dict
        }
        writePlist(["mounts": array], to: resultURL)
    }

    private static func loadPlist(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return plist
    }

    private static func writePlist(_ plist: [String: Any], to url: URL) {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else {
            return
        }
        try? data.write(to: url, options: .atomic)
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

    private static func scheduleLaunchRetries() {
        let delays: [TimeInterval] = [0.2, 0.5, 1.0, 2.0]
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                _ = processPendingMountIfNeeded()
                _ = processPendingDetachIfNeeded()
            }
        }
    }

    private static func scheduleDetachTimeout(mountPath: String) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + mountRequestTimeout) {
            guard FileManager.default.fileExists(atPath: mountPath) else { return }
            detachVolume(at: mountPath)
            removeMountResult(mountPath: mountPath)
            postDarwinNotification()
        }
    }

    private static func runHdiutil(arguments: [String]) -> (status: Int32, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = Pipe()
        process.standardError = pipe
        do {
            try process.run()
            process.waitUntilExit()
            let errData = pipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (process.terminationStatus, errText)
        } catch {
            return (-1, error.localizedDescription)
        }
    }
}

private final class MountObserverBox {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
}

private final class MountHostObserver {
    static let shared = MountHostObserver()
    private var token: UnsafeMutableRawPointer?

    func install() {
        guard token == nil else { return }
        let observerToken = UnsafeMutableRawPointer(Unmanaged.passRetained(MountObserverBox {
            _ = ArchiveDMGMountBridge.processPendingMountIfNeeded()
            _ = ArchiveDMGMountBridge.processPendingDetachIfNeeded()
        }).toOpaque())
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            observerToken,
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    _ = ArchiveDMGMountBridge.processPendingMountIfNeeded()
                    _ = ArchiveDMGMountBridge.processPendingDetachIfNeeded()
                }
            },
            "com.dirscope.mountDMG" as CFString,
            nil,
            .deliverImmediately
        )
        token = observerToken
    }
}