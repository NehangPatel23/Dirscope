import AppKit
import UniformTypeIdentifiers

enum DiagnosticsExporter {
    static func presentExportPanel() {
        let panel = NSSavePanel()
        panel.title = "Export Diagnostics"
        panel.prompt = "Export"
        panel.nameFieldStringValue = "Dirscope-diagnostics.zip"
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.zip]

        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let result = export(to: destination)
                DispatchQueue.main.async {
                    if !result {
                        NSSound.beep()
                    }
                }
            }
        }
    }

    @discardableResult
    static func export(to destination: URL) -> Bool {
        let fileManager = FileManager.default
        let tempDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("Dirscope-diagnostics-\(UUID().uuidString)", isDirectory: true)

        do {
            try fileManager.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
            try writeBundle(into: tempDirectory)

            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-c", "-k", "--keepParent", tempDirectory.path, destination.path]
            try process.run()
            process.waitUntilExit()
            try? fileManager.removeItem(at: tempDirectory)
            return process.terminationStatus == 0
        } catch {
            try? fileManager.removeItem(at: tempDirectory)
            return false
        }
    }

    private static func writeBundle(into directory: URL) throws {
        let summaryURL = directory.appendingPathComponent("summary.txt")
        try systemSummary().write(to: summaryURL, atomically: true, encoding: .utf8)

        let logsURL = directory.appendingPathComponent("log-locations.txt")
        try logLocationNotes().write(to: logsURL, atomically: true, encoding: .utf8)

        let helperURL = directory.appendingPathComponent("background-helper.txt")
        try helperStatusReport().write(to: helperURL, atomically: true, encoding: .utf8)

        let prefsSource = SharedPreferencesStore.fileURL
        let prefsDestination = directory.appendingPathComponent("Preferences-redacted.plist")
        if FileManager.default.fileExists(atPath: prefsSource.path) {
            try exportRedactedPreferences(from: prefsSource, to: prefsDestination)
        }

        let recentSource = SharedPreferencesStore.preferencesDirectory
            .appendingPathComponent("RecentPreviews.plist")
        let recentDestination = directory.appendingPathComponent("RecentPreviews.plist")
        if FileManager.default.fileExists(atPath: recentSource.path) {
            try FileManager.default.copyItem(at: recentSource, to: recentDestination)
        }

        if FileManager.default.fileExists(atPath: ArchiveEntryOpenBridge.launchAgentPlistURL.path) {
            let launchAgentDestination = directory.appendingPathComponent("LaunchAgent.plist")
            try FileManager.default.copyItem(at: ArchiveEntryOpenBridge.launchAgentPlistURL, to: launchAgentDestination)
        }
    }

    private static func systemSummary() -> String {
        let bundle = Bundle.main
        let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = bundle.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        let bundleID = bundle.bundleIdentifier ?? "unknown"

        var lines: [String] = [
            "Dirscope diagnostics export",
            "Generated: \(ISO8601DateFormatter().string(from: Date()))",
            "",
            "App version: \(version) (\(build))",
            "Bundle ID: \(bundleID)",
            "Install path: \(bundle.bundleURL.path)",
            "",
            "sw_vers:",
            runCommand("/usr/bin/sw_vers"),
            "",
            "uname -a:",
            runCommand("/bin/uname", arguments: ["-a"]),
            "",
            "Preferences path:",
            SharedPreferencesStore.fileURL.path
        ]
        return lines.joined(separator: "\n")
    }

    private static func helperStatusReport() -> String {
        let status = ArchiveEntryOpenBridge.backgroundOpenHelperStatus()
        let mountStatus = ArchiveDMGMountBridge.mountHelperStatus()

        return [
            "LaunchAgent label: \(ArchiveEntryOpenBridge.launchAgentLabel)",
            "LaunchAgent plist: \(ArchiveEntryOpenBridge.launchAgentPlistURL.path)",
            "LaunchAgent installed: \(status.isLaunchAgentInstalled)",
            "Helper running: \(status.isRunning)",
            "Helper executable: \(status.helperExecutablePath ?? "not resolved")",
            "",
            "DMG mount helper running: \(mountStatus.helperRunning)",
            "Active DMG mounts: \(mountStatus.activeMounts)"
        ].joined(separator: "\n")
    }

    private static func logLocationNotes() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "Crash / spin reports (extension):",
            "\(home)/Library/Logs/DiagnosticReports/FolderPreviewExtension*.ips",
            "",
            "Crash / spin reports (host app):",
            "\(home)/Library/Logs/DiagnosticReports/Dirscope*.ips",
            "",
            "Shared container (prefs, staging, recents):",
            SharedPreferencesStore.preferencesDirectory.path,
            "",
            "Archive open staging:",
            ArchiveEntryOpenBridge.stagingDirectory.path,
            "",
            "Note: Archive passwords and session secrets are not included in this export."
        ].joined(separator: "\n")
    }

    private static func exportRedactedPreferences(from source: URL, to destination: URL) throws {
        let data = try Data(contentsOf: source)
        guard var plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            try FileManager.default.copyItem(at: source, to: destination)
            return
        }

        let redactedKeys = ["password", "passwd", "secret", "token", "key"]
        for key in plist.keys {
            let lower = key.lowercased()
            if redactedKeys.contains(where: { lower.contains($0) }) {
                plist[key] = "<redacted>"
            }
        }

        let redactedData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try redactedData.write(to: destination, options: .atomic)
    }

    private static func runCommand(_ path: String, arguments: [String] = []) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return "Error: \(error.localizedDescription)"
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}