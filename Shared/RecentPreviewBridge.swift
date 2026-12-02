import Foundation

/// Records folders/archives opened in Quick Look so the host app can show Recents.
enum RecentPreviewBridge {
    static let darwinName = "com.dirscope.recentPreviewDidChange"
    private static let maxRecents = 20

    private static var storeURL: URL {
        SharedPreferencesStore.preferencesDirectory
            .appendingPathComponent("RecentPreviews.plist", isDirectory: false)
    }

    static func record(url: URL) {
        var entries = loadEntries()
        let path = url.path
        entries.removeAll { $0.path == path }
        entries.insert(RecentEntry(path: path, timestamp: Date().timeIntervalSince1970), at: 0)
        if entries.count > maxRecents {
            entries = Array(entries.prefix(maxRecents))
        }
        save(entries)
        notifyDidChange()
    }

    static func loadEntries() -> [RecentEntry] {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? PropertyListDecoder().decode([RecentEntry].self, from: data) else {
            return []
        }
        return decoded
    }

    static func remove(path: String) {
        var entries = loadEntries()
        entries.removeAll { $0.path == path }
        save(entries)
        notifyDidChange()
    }

    private static func save(_ entries: [RecentEntry]) {
        guard let data = try? PropertyListEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(
            at: storeURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: storeURL, options: .atomic)
    }

    private static func notifyDidChange() {
        let name = darwinName as CFString
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name),
            nil,
            nil,
            true
        )
        NotificationCenter.default.post(name: Notification.Name(darwinName), object: nil)
    }
}

struct RecentEntry: Codable, Equatable, Identifiable {
    var id: String { path }
    let path: String
    let timestamp: Double

    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }
}
