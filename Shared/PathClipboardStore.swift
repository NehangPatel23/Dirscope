import Foundation

enum PathClipboardStore {
    static let darwinName = "com.dirscope.pathClipboardDidChange"
    private static let fileName = "PathClipboard.plist"
    private static let maxEntries = 20

    private static var storeURL: URL {
        SharedPreferencesStore.preferencesDirectory.appendingPathComponent(fileName)
    }

    static func load() -> [String] {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? PropertyListDecoder().decode([String].self, from: data) else {
            return []
        }
        return Array(decoded.prefix(maxEntries))
    }

    static func record(paths: [String]) {
        let cleaned = paths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return }

        var entries = load()
        for path in cleaned.reversed() {
            entries.removeAll { $0 == path }
            entries.insert(path, at: 0)
        }
        if entries.count > maxEntries {
            entries = Array(entries.prefix(maxEntries))
        }
        save(entries)
    }

    static func clear() {
        save([])
    }

    static func remove(path: String) {
        var entries = load()
        entries.removeAll { $0 == path }
        save(entries)
    }

    private static func save(_ entries: [String]) {
        guard let data = try? PropertyListEncoder().encode(entries) else { return }
        let directory = storeURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: storeURL, options: .atomic)
        notifyDidChange()
    }

    private static func notifyDidChange() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(darwinName as CFString),
            nil,
            nil,
            true
        )
        NotificationCenter.default.post(name: Notification.Name(darwinName), object: nil)
    }
}
