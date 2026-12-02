import Foundation

struct ArchiveBookmarkEntry: Codable, Equatable, Identifiable {
    let archivePath: String
    let entryPath: String
    let label: String
    let addedAt: Double

    var id: String { "\(archivePath)!\(entryPath)" }

    var displayPath: String { id }
}

enum ArchiveBookmarksStore {
    static let darwinName = "com.dirscope.archiveBookmarksDidChange"
    private static let fileName = "ArchiveBookmarks.plist"
    private static let maxEntries = 50

    private static var storeURL: URL {
        SharedPreferencesStore.preferencesDirectory.appendingPathComponent(fileName)
    }

    static func load() -> [ArchiveBookmarkEntry] {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? PropertyListDecoder().decode([ArchiveBookmarkEntry].self, from: data) else {
            return []
        }
        return decoded
    }

    @discardableResult
    static func add(archivePath: String, entryPath: String, label: String) -> Bool {
        let archive = archivePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = entryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !archive.isEmpty, !entry.isEmpty else { return false }

        var entries = load()
        entries.removeAll { $0.archivePath == archive && $0.entryPath == entry }
        entries.insert(
            ArchiveBookmarkEntry(
                archivePath: archive,
                entryPath: entry,
                label: label.isEmpty ? (entry as NSString).lastPathComponent : label,
                addedAt: Date().timeIntervalSince1970
            ),
            at: 0
        )
        if entries.count > maxEntries {
            entries = Array(entries.prefix(maxEntries))
        }
        save(entries)
        return true
    }

    static func remove(id: String) {
        var entries = load()
        entries.removeAll { $0.id == id }
        save(entries)
    }

    static func contains(archivePath: String, entryPath: String) -> Bool {
        load().contains { $0.archivePath == archivePath && $0.entryPath == entryPath }
    }

    private static func save(_ entries: [ArchiveBookmarkEntry]) {
        guard let data = try? PropertyListEncoder().encode(entries) else { return }
        let directory = storeURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: storeURL, options: .atomic)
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
