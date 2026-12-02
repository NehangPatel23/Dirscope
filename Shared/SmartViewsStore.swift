import Foundation

struct SmartViewPreset: Codable, Equatable, Identifiable {
    var id: String { name }
    let name: String
    let smartFilter: String
    let viewMode: String
    let visibleColumnIDs: [String]
    let sortColumnID: String
    let sortAscending: Bool
}

enum SmartViewsStore {
    static let darwinName = "com.dirscope.smartViewsDidChange"
    private static let fileName = "SmartViews.plist"
    private static let maxPresets = 32

    private static var storeURL: URL {
        SharedPreferencesStore.preferencesDirectory.appendingPathComponent(fileName)
    }

    static func loadPresets() -> [SmartViewPreset] {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? PropertyListDecoder().decode([SmartViewPreset].self, from: data) else {
            return []
        }
        return decoded
    }

    static func savePresets(_ presets: [SmartViewPreset]) {
        guard let data = try? PropertyListEncoder().encode(presets) else { return }
        let directory = storeURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: storeURL, options: .atomic)
        notifyDidChange()
    }

    static func snapshotCurrentSettings(named name: String) -> SmartViewPreset {
        SmartViewPreset(
            name: name,
            smartFilter: currentSmartFilterRawValue(),
            viewMode: PreviewSettings.viewMode.rawValue,
            visibleColumnIDs: PreviewSettings.visibleColumnIDs,
            sortColumnID: PreviewSettings.sortColumnID,
            sortAscending: PreviewSettings.sortAscending
        )
    }

    /// Reads the live kind popup value when available (extension); otherwise All.
    private static func currentSmartFilterRawValue() -> String {
        PreviewSmartFilter.all.rawValue
    }

    static func snapshotFromLive(
        name: String,
        smartFilter: PreviewSmartFilter
    ) -> SmartViewPreset {
        SmartViewPreset(
            name: name,
            smartFilter: smartFilter.rawValue,
            viewMode: PreviewSettings.viewMode.rawValue,
            visibleColumnIDs: PreviewSettings.visibleColumnIDs,
            sortColumnID: PreviewSettings.sortColumnID,
            sortAscending: PreviewSettings.sortAscending
        )
    }

    static func snapshotFromLive(
        name: String,
        smartFilterRaw: String
    ) -> SmartViewPreset {
        snapshotFromLive(
            name: name,
            smartFilter: PreviewSmartFilter(rawValue: smartFilterRaw) ?? .all
        )
    }

    @discardableResult
    static func addPreset(_ preset: SmartViewPreset) -> Bool {
        let trimmed = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        var presets = loadPresets()
        presets.removeAll { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
        let normalized = SmartViewPreset(
            name: trimmed,
            smartFilter: preset.smartFilter,
            viewMode: preset.viewMode,
            visibleColumnIDs: preset.visibleColumnIDs,
            sortColumnID: preset.sortColumnID,
            sortAscending: preset.sortAscending
        )
        presets.insert(normalized, at: 0)
        if presets.count > maxPresets {
            presets = Array(presets.prefix(maxPresets))
        }
        savePresets(presets)
        return true
    }

    static func deletePreset(named name: String) {
        var presets = loadPresets()
        presets.removeAll { $0.name == name }
        savePresets(presets)
    }

    static func applyPreset(_ preset: SmartViewPreset) {
        PreviewSettings.viewMode = PreviewViewMode(rawValue: preset.viewMode) ?? .list
        PreviewSettings.visibleColumnIDs = preset.visibleColumnIDs
        PreviewSettings.sortColumnID = preset.sortColumnID
        PreviewSettings.sortAscending = preset.sortAscending
    }

    static func smartFilter(for preset: SmartViewPreset) -> PreviewSmartFilter {
        PreviewSmartFilter(rawValue: preset.smartFilter) ?? .all
    }

    static func addDarwinObserver(_ handler: @escaping () -> Void) -> UnsafeMutableRawPointer {
        let token = UnsafeMutableRawPointer(Unmanaged.passRetained(SmartViewsObserverBox(handler)).toOpaque())
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(
            center,
            token,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let box = Unmanaged<SmartViewsObserverBox>.fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async(execute: box.handler)
            },
            darwinName as CFString,
            nil,
            .deliverImmediately
        )
        return token
    }

    static func removeDarwinObserver(_ token: UnsafeMutableRawPointer) {
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            token,
            CFNotificationName(darwinName as CFString),
            nil
        )
        Unmanaged<SmartViewsObserverBox>.fromOpaque(token).release()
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

private final class SmartViewsObserverBox {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
}