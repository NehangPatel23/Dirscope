import Foundation

struct FavoriteEntry: Codable, Equatable, Identifiable {
    var id: String { path }
    let path: String
    let bookmarkData: Data?
    let addedAt: Double

    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }
}

enum FavoritesStore {
    static let darwinName = "com.dirscope.favoritesDidChange"
    private static let maxFavorites = 50

    private static var storeURL: URL {
        SharedPreferencesStore.preferencesDirectory
            .appendingPathComponent("Favorites.plist", isDirectory: false)
    }

    static func loadEntries() -> [FavoriteEntry] {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? PropertyListDecoder().decode([FavoriteEntry].self, from: data) else {
            return []
        }
        return decoded
    }

    @discardableResult
    static func add(url: URL) -> Bool {
        var entries = loadEntries()
        let path = url.path
        guard !entries.contains(where: { $0.path == path }) else { return false }

        let bookmark = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        entries.insert(
            FavoriteEntry(path: path, bookmarkData: bookmark, addedAt: Date().timeIntervalSince1970),
            at: 0
        )
        if entries.count > maxFavorites {
            entries = Array(entries.prefix(maxFavorites))
        }
        save(entries)
        notifyDidChange()
        return true
    }

    static func remove(path: String) {
        var entries = loadEntries()
        entries.removeAll { $0.path == path }
        save(entries)
        notifyDidChange()
    }

    private static func save(_ entries: [FavoriteEntry]) {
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
