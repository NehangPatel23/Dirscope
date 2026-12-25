import AppKit
import Foundation
import Darwin

/// Stages archive entries from the sandboxed Quick Look extension and asks the host app to open them.
enum ArchiveEntryOpenBridge {
    static let backgroundHelperArgument = "-backgroundOpenHelper"
    static let registerLoginItemArgument = "-registerLoginItem"
    static let launchAgentLabel = "com.folderpreview.app.openhelper"
    static let helperBundleIdentifier = "com.folderpreview.app.openhelper"
    static let helperAppName = "Dirscope Helper.app"

    private static let darwinNotification = "com.dirscope.openStagedArchiveEntry" as CFString
    private static let hostBundleIdentifier = "com.folderpreview.app"
    private static let pendingRequestFileName = "PendingOpen.plist"
    private static let backgroundHelperPIDFileName = "BackgroundHelper.pid"
    private static let backgroundHelperBuildFileName = "BackgroundHelper.build"

    private(set) static var isBackgroundOpenHelperMode = false

    private static var pendingRequestURL: URL {
        SharedPreferencesStore.preferencesDirectory.appendingPathComponent(pendingRequestFileName)
    }

    private static var backgroundHelperPIDURL: URL {
        SharedPreferencesStore.preferencesDirectory.appendingPathComponent(backgroundHelperPIDFileName)
    }

    private static var backgroundHelperBuildURL: URL {
        SharedPreferencesStore.preferencesDirectory.appendingPathComponent(backgroundHelperBuildFileName)
    }

    static var stagingDirectory: URL {
        SharedPreferencesStore.preferencesDirectory.appendingPathComponent("OpenStaging", isDirectory: true)
    }

    static func configureLaunchMode(arguments: [String] = CommandLine.arguments) {
        let helperBundle = Bundle.main.bundleIdentifier == helperBundleIdentifier
            || Bundle.main.bundleURL.lastPathComponent == helperAppName
        isBackgroundOpenHelperMode = helperBundle || arguments.contains(backgroundHelperArgument)
    }

    /// Handle headless setup flags before SwiftUI starts. Returns true when the process should exit.
    static func handleEarlyLaunchArguments() -> Bool {
        guard !SharedPreferencesStore.isQuickLookExtension else { return false }

        if CommandLine.arguments.contains(registerLoginItemArgument) {
            ensureBackgroundOpenHelperInstalled()
            // Starting the helper is asynchronous. Exiting right away can
            // drop the request, so wait until the helper reports in.
            let deadline = Date().addingTimeInterval(3)
            while !isBackgroundHelperProcessRunning(), Date() < deadline {
                usleep(100_000)
            }
            return true
        }

        if isBackgroundOpenHelperMode, !acquireBackgroundHelperInstance() {
            return true
        }

        return false
    }

    static func stage(data: Data, filename: String) -> URL? {
        let safeName = filename.replacingOccurrences(of: "/", with: "_")
        let directory = stagingDirectory

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let stagedURL = directory.appendingPathComponent(safeName)
            if FileManager.default.fileExists(atPath: stagedURL.path) {
                try FileManager.default.removeItem(at: stagedURL)
            }
            try data.write(to: stagedURL, options: .atomic)
            return stagedURL
        } catch {
            return nil
        }
    }

    static func installHostOpenHandler() {
        guard !SharedPreferencesStore.isQuickLookExtension else { return }
        HostOpenObserver.shared.install()
        _ = processPendingOpenIfNeeded()

        if !isBackgroundOpenHelperMode {
            ensureBackgroundOpenHelperInstalled()
        }
    }

    /// Release installs never run `install-app.sh`, so the first app launch must
    /// write the LaunchAgent and start the helper. Re-point it when the app moves.
    static func ensureBackgroundOpenHelperInstalled() {
        guard !SharedPreferencesStore.isQuickLookExtension else { return }
        guard !isBackgroundOpenHelperMode else { return }
        stopOutdatedBackgroundHelper()
        if launchAgentPointsAtCurrentApp() {
            startBackgroundOpenHelperIfNeeded()
        } else {
            _ = reinstallBackgroundOpenHelper()
        }
    }

    /// After an update, the helper from the previous version keeps running
    /// until logout, and a new helper exits while an old one is alive. Stop
    /// the old one so the updated helper can start now.
    private static func stopOutdatedBackgroundHelper() {
        guard let data = try? Data(contentsOf: backgroundHelperPIDURL),
              let pidString = String(data: data, encoding: .utf8),
              let pid = Int32(pidString.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
              kill(pid, 0) == 0 else {
            return
        }
        guard let helperURL = resolvedBackgroundHelperAppURL(),
              let expected = helperBuildToken(forHelperApp: helperURL) else {
            return
        }
        let running = (try? String(contentsOf: backgroundHelperBuildURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard running != expected else { return }
        // Only ever signal a process that really is the Dirscope helper.
        guard executablePath(ofPID: pid)?.contains("/\(helperAppName)/") == true else { return }

        kill(pid, SIGTERM)
        for _ in 0..<20 where kill(pid, 0) == 0 {
            usleep(50_000)
        }
        if kill(pid, 0) == 0 {
            kill(pid, SIGKILL)
            usleep(100_000)
        }
        clearBackgroundHelperPID()
    }

    /// Identifies one build of the helper by its executable's size and date.
    private static func helperBuildToken(forHelperApp helperURL: URL) -> String? {
        let executable = helperURL.appendingPathComponent("Contents/MacOS/Dirscope")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: executable.path),
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else {
            return nil
        }
        return "\(size.int64Value)-\(Int(modified.timeIntervalSince1970))"
    }

    private static func executablePath(ofPID pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    static func startBackgroundOpenHelperIfNeeded() {
        guard !SharedPreferencesStore.isQuickLookExtension else { return }
        guard !isBackgroundOpenHelperMode else { return }
        guard !isBackgroundHelperProcessRunning() else { return }
        launchBackgroundOpenHelper()
    }

    struct BackgroundOpenHelperStatus {
        let isLaunchAgentInstalled: Bool
        let isRunning: Bool
        let helperExecutablePath: String?
    }

    static func backgroundOpenHelperStatus() -> BackgroundOpenHelperStatus {
        BackgroundOpenHelperStatus(
            isLaunchAgentInstalled: isLaunchAgentInstalled(),
            isRunning: isBackgroundHelperProcessRunning(),
            helperExecutablePath: resolvedHelperExecutableURL()?.path
        )
    }

    @discardableResult
    static func reinstallBackgroundOpenHelper() -> Bool {
        guard !SharedPreferencesStore.isQuickLookExtension else { return false }
        guard resolvedHelperAppURL() != nil else { return false }

        let plistURL = launchAgentPlistURL
        do {
            try FileManager.default.createDirectory(
                at: plistURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            // Launch the background-only helper bundle. Opening a second copy of
            // Dirscope.app makes Launch Services add another Dock icon.
            guard let helperURL = resolvedBackgroundHelperAppURL(),
                  !helperURL.path.contains("/AppTranslocation/") else {
                launchBackgroundOpenHelper()
                return false
            }
            let plist: [String: Any] = [
                "Label": launchAgentLabel,
                "ProgramArguments": [
                    "/usr/bin/open",
                    "-na",
                    helperURL.path,
                    "--args",
                    backgroundHelperArgument
                ],
                "RunAtLoad": true,
                "ProcessType": "Background"
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)

            let target = "gui/\(getuid())/\(launchAgentLabel)"
            runLaunchctl(arguments: ["bootout", target])
            _ = runLaunchctl(arguments: ["bootstrap", target, plistURL.path])
            launchBackgroundOpenHelper()
            return true
        } catch {
            return false
        }
    }

    static func isLaunchAgentInstalled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentPlistURL.path)
    }

    private static func launchAgentPointsAtCurrentApp() -> Bool {
        guard let helperURL = resolvedBackgroundHelperAppURL(),
              let data = try? Data(contentsOf: launchAgentPlistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let arguments = plist["ProgramArguments"] as? [String] else {
            return false
        }
        return arguments.contains(helperURL.path)
    }

    static func isBackgroundHelperRunning() -> Bool {
        isBackgroundHelperProcessRunning()
    }

    static var launchAgentPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    /// Where Dirscope.app is installed, including when this process is the
    /// nested helper. People do not always install to /Applications.
    static func hostAppURL() -> URL? {
        resolvedHelperAppURL()
    }

    private static func resolvedHelperAppURL() -> URL? {
        let bundleURL = originalAppBundleURL()
        if bundleURL.pathExtension == "app",
           !bundleURL.path.contains("/AppTranslocation/"),
           FileManager.default.fileExists(atPath: bundleURL.path) {
            return bundleURL
        }

        let installed = URL(fileURLWithPath: "/Applications/Dirscope.app")
        if FileManager.default.fileExists(atPath: installed.path) {
            return installed
        }

        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: hostBundleIdentifier)
    }

    private static func resolvedHelperExecutableURL() -> URL? {
        resolvedHelperAppURL()?.appendingPathComponent("Contents/MacOS/Dirscope")
    }

    @discardableResult
    private static func runLaunchctl(arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }

    /// Called when the host app finishes launching.
    static func processPendingOpenOnLaunch() {
        guard !SharedPreferencesStore.isQuickLookExtension else { return }
        _ = processPendingOpenIfNeeded()
        scheduleLaunchRetries()
    }

    static func handleIncomingURL(_ url: URL) {
        guard !SharedPreferencesStore.isQuickLookExtension else { return }
        guard isPendingOpenURL(url) else { return }
        processPendingOpenOnLaunch()
        if !isBackgroundOpenHelperMode {
            scheduleHostWindowSuppression()
        }
    }

    static func requestHostOpen(stagedURL: URL) {
        writePendingRequest(path: stagedURL.path)
        postDarwinNotification()
        wakeHostApp()
    }

    static func applicationWillTerminate() {
        guard isBackgroundOpenHelperMode else { return }
        clearBackgroundHelperPID()
    }

    static func promoteToForegroundApp() {
        guard !isBackgroundOpenHelperMode else { return }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    @discardableResult
    static func processPendingOpenIfNeeded() -> Bool {
        guard !SharedPreferencesStore.isQuickLookExtension else { return false }
        guard FileManager.default.fileExists(atPath: pendingRequestURL.path),
              let data = try? Data(contentsOf: pendingRequestURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let path = plist["path"] as? String else {
            return false
        }

        try? FileManager.default.removeItem(at: pendingRequestURL)

        let stagedURL = URL(fileURLWithPath: path)
        guard FileManager.default.isReadableFile(atPath: stagedURL.path) else { return false }
        return openStagedFile(at: stagedURL)
    }

    @discardableResult
    static func openStagedFile(at url: URL) -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(url, configuration: configuration) { _, error in
            if error != nil {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
        return true
    }

    private static func isPendingOpenURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "dirscope" else { return false }
        if url.host?.lowercased() == "open-pending" { return true }
        return url.path.lowercased().contains("open-pending")
    }

    private static var suppressHostWindow = false

    private static func scheduleHostWindowSuppression() {
        suppressHostWindow = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard suppressHostWindow else { return }
            suppressHostWindow = false
            NSApp.windows.forEach { $0.orderOut(nil) }
        }
    }

    private static func writePendingRequest(path: String) {
        let plist: [String: Any] = [
            "path": path,
            "timestamp": Date().timeIntervalSince1970
        ]
        let directory = pendingRequestURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else {
            return
        }
        try? data.write(to: pendingRequestURL, options: .atomic)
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
        let delays: [TimeInterval] = [0.15, 0.35, 0.75, 1.5]
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                _ = processPendingOpenIfNeeded()
            }
        }
    }

    private static func wakeHostApp() {
        postDarwinNotification()

        launchBackgroundOpenHelper()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            postDarwinNotification()
        }
    }

    private static func launchBackgroundOpenHelper() {
        // Never open a second copy of Dirscope.app. That registers another Dock icon
        // before the helper can hide itself.
        guard let helperURL = resolvedBackgroundHelperAppURL() else { return }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.createsNewApplicationInstance = true
        configuration.arguments = [backgroundHelperArgument]
        NSWorkspace.shared.openApplication(at: helperURL, configuration: configuration) { _, _ in }
    }

    private static func resolvedBackgroundHelperAppURL() -> URL? {
        var candidates: [URL] = []
        let appURL = originalAppBundleURL()
        if appURL.pathExtension == "app", !appURL.path.contains("/AppTranslocation/") {
            candidates.append(appURL.appendingPathComponent("Contents/Helpers/\(helperAppName)"))
        }
        candidates.append(URL(fileURLWithPath: "/Applications/Dirscope.app/Contents/Helpers/\(helperAppName)"))

        // A quarantined download can run from a temporary App Translocation copy.
        // Prefer the real app path above so the LaunchAgent does not point at a
        // folder that disappears. Use the temporary helper only for this launch.
        let mainBundle = Bundle.main.bundleURL
        if mainBundle.pathExtension == "app" {
            candidates.append(mainBundle.appendingPathComponent("Contents/Helpers/\(helperAppName)"))
            let parentApp = mainBundle.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            if parentApp.pathExtension == "app" {
                candidates.append(parentApp.appendingPathComponent("Contents/Helpers/\(helperAppName)"))
            }
        }
        if let stable = candidates.first(where: {
            FileManager.default.fileExists(atPath: $0.path) && !$0.path.contains("/AppTranslocation/")
        }) {
            return stable
        }
        // Current launch only. The LaunchAgent writer rejects this temporary path.
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Bundle path of Dirscope.app, including when this process is the nested helper
    /// or macOS is running a quarantined copy from App Translocation.
    private static func originalAppBundleURL() -> URL {
        var bundleURL = Bundle.main.bundleURL
        if bundleURL.lastPathComponent == helperAppName {
            bundleURL = bundleURL
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
        }
        return originalBundleURL(bundleURL)
    }

    private static func originalBundleURL(_ url: URL) -> URL {
        guard url.path.contains("/AppTranslocation/") else { return url }
        typealias OriginalPath = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
        guard let security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY),
              let symbol = dlsym(security, "SecTranslocateCreateOriginalPathForURL") else {
            return url
        }
        let function = unsafeBitCast(symbol, to: OriginalPath.self)
        if let original = function(url as CFURL, nil)?.takeRetainedValue() {
            return original as URL
        }
        return url
    }

    @discardableResult
    private static func acquireBackgroundHelperInstance() -> Bool {
        if isBackgroundHelperProcessRunning() {
            return false
        }

        let pid = ProcessInfo.processInfo.processIdentifier
        try? "\(pid)".write(to: backgroundHelperPIDURL, atomically: true, encoding: .utf8)
        // Record which build this helper is, so an updated app can replace it.
        let helperApp = Bundle.main.bundleURL.lastPathComponent == helperAppName
            ? Bundle.main.bundleURL
            : resolvedBackgroundHelperAppURL()
        if let helperApp, let token = helperBuildToken(forHelperApp: helperApp) {
            try? token.write(to: backgroundHelperBuildURL, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: backgroundHelperBuildURL)
        }
        return true
    }

    private static func isBackgroundHelperProcessRunning() -> Bool {
        guard let data = try? Data(contentsOf: backgroundHelperPIDURL),
              let pidString = String(data: data, encoding: .utf8),
              let pid = Int32(pidString),
              pid > 0 else {
            return false
        }

        if kill(pid, 0) != 0 {
            clearBackgroundHelperPID()
            return false
        }

        return pid != ProcessInfo.processInfo.processIdentifier
    }

    private static func clearBackgroundHelperPID() {
        try? FileManager.default.removeItem(at: backgroundHelperPIDURL)
    }
}

private final class HostOpenObserver {
    static let shared = HostOpenObserver()

    private var token: UnsafeMutableRawPointer?

    func install() {
        guard token == nil else { return }

        let observerToken = UnsafeMutableRawPointer(Unmanaged.passRetained(ObserverBox()).toOpaque())
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            observerToken,
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    _ = ArchiveEntryOpenBridge.processPendingOpenIfNeeded()
                }
            },
            "com.dirscope.openStagedArchiveEntry" as CFString,
            nil,
            .deliverImmediately
        )
        token = observerToken
    }

    deinit {
        if let token {
            CFNotificationCenterRemoveObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                token,
                CFNotificationName("com.dirscope.openStagedArchiveEntry" as CFString),
                nil
            )
            Unmanaged<ObserverBox>.fromOpaque(token).release()
        }
    }
}

private final class ObserverBox {}
