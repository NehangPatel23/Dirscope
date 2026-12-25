import Foundation
import Darwin

/// Finder keeps keyboard focus while a Quick Look preview is open, so letter keys
/// never reach the sandboxed extension. Dirscope shows its own search field over
/// the preview and writes the query here. No system-wide keyboard tap is required.
enum PreviewSearchKeyBridge {
    static let darwinNotification = "com.dirscope.previewSearchKey" as CFString

    private static let stateFileName = "PreviewSearchKeyState.plist"
    private static let queueFileName = "PreviewSearchKeyQueue.plist"
    private static let staleAfter: TimeInterval = 1.2

    struct KeyEvent: Equatable {
        let keyCode: UInt16
        let characters: String
    }

    private static var stateURL: URL {
        SharedPreferencesStore.preferencesDirectory.appendingPathComponent(stateFileName)
    }

    private static var queueURL: URL {
        SharedPreferencesStore.preferencesDirectory.appendingPathComponent(queueFileName)
    }

    static func setPreviewActive(_ active: Bool, hasQuery: Bool) {
        updateState { state in
            state["active"] = active
            state["hasQuery"] = hasQuery
            if !active {
                state["focusSearch"] = false
                state["hostQuery"] = ""
            }
        }
        if !active {
            clearQueue()
        }
        postNotification()
    }

    static func heartbeat(hasQuery: Bool) {
        setPreviewActive(true, hasQuery: hasQuery)
    }

    static func publishSearchFieldFrame(_ rect: CGRect?) {
        updateState { state in
            if let rect, rect.width > 8, rect.height > 8 {
                state["fieldX"] = Double(rect.origin.x)
                state["fieldY"] = Double(rect.origin.y)
                state["fieldW"] = Double(rect.size.width)
                state["fieldH"] = Double(rect.size.height)
            } else {
                state.removeValue(forKey: "fieldX")
                state.removeValue(forKey: "fieldY")
                state.removeValue(forKey: "fieldW")
                state.removeValue(forKey: "fieldH")
            }
        }
        postNotification()
    }

    static func searchFieldFrame() -> CGRect? {
        guard let state = readState(),
              let x = state["fieldX"] as? Double,
              let y = state["fieldY"] as? Double,
              let w = state["fieldW"] as? Double,
              let h = state["fieldH"] as? Double else {
            return nil
        }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    static func requestSearchFocus() {
        updateState { state in
            state["focusSearch"] = true
            state["focusSearchAt"] = Date().timeIntervalSince1970
        }
        postNotification()
    }

    static func consumeSearchFocusRequest() -> Bool {
        guard let state = readState(),
              (state["focusSearch"] as? Bool) == true else {
            return false
        }
        updateState { $0["focusSearch"] = false }
        return true
    }

    static func setHostQuery(_ query: String) {
        updateState { state in
            let previous = state["hostQuery"] as? String ?? ""
            state["hostQuery"] = query
            if previous != query {
                state["hostQueryGeneration"] = (state["hostQueryGeneration"] as? Int ?? 0) + 1
            }
            state["hasQuery"] = !query.isEmpty
        }
        postNotification()
    }

    static func hostQuery() -> String {
        (readState()?["hostQuery"] as? String) ?? ""
    }

    static func hostQueryGeneration() -> Int {
        (readState()?["hostQueryGeneration"] as? Int) ?? 0
    }

    static func isPreviewActive() -> Bool {
        guard let state = readState(),
              (state["active"] as? Bool) == true,
              let updatedAt = state["updatedAt"] as? TimeInterval else {
            return false
        }
        return Date().timeIntervalSince1970 - updatedAt <= staleAfter
    }

    static func previewHasQuery() -> Bool {
        (readState()?["hasQuery"] as? Bool) ?? false
    }

    static func enqueue(_ event: KeyEvent) {
        var queue = readQueue()
        queue.append([
            "keyCode": Int(event.keyCode),
            "characters": event.characters
        ])
        writeQueue(queue)
        postNotification()
    }

    static func dequeueAll() -> [KeyEvent] {
        let queue = readQueue()
        clearQueue()
        return queue.compactMap { item in
            guard let keyCode = item["keyCode"] as? Int else { return nil }
            return KeyEvent(
                keyCode: UInt16(keyCode),
                characters: item["characters"] as? String ?? ""
            )
        }
    }

    static func addObserver(_ handler: @escaping () -> Void) -> UnsafeMutableRawPointer {
        let token = UnsafeMutableRawPointer(Unmanaged.passRetained(ObserverBox(handler)).toOpaque())
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            token,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let box = Unmanaged<ObserverBox>.fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async {
                    box.handler()
                }
            },
            darwinNotification,
            nil,
            .deliverImmediately
        )
        return token
    }

    static func removeObserver(_ token: UnsafeMutableRawPointer) {
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            token,
            CFNotificationName(darwinNotification),
            nil
        )
        Unmanaged<ObserverBox>.fromOpaque(token).release()
    }

    private static func postNotification() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(darwinNotification),
            nil,
            nil,
            true
        )
    }

    private static func updateState(_ mutate: (inout [String: Any]) -> Void) {
        var state = readState() ?? [:]
        mutate(&state)
        state["updatedAt"] = Date().timeIntervalSince1970
        writeState(state)
    }

    private static func writeState(_ state: [String: Any]) {
        writePlist(state, to: stateURL)
    }

    private static func readState() -> [String: Any]? {
        readPlist(stateURL) as? [String: Any]
    }

    private static func writeQueue(_ queue: [[String: Any]]) {
        writePlist(queue, to: queueURL)
    }

    private static func readQueue() -> [[String: Any]] {
        readPlist(queueURL) as? [[String: Any]] ?? []
    }

    private static func clearQueue() {
        try? FileManager.default.removeItem(at: queueURL)
    }

    private static func writePlist(_ value: Any, to url: URL) {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        guard let data = try? PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0) else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    private static func readPlist(_ url: URL) -> Any? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil)
    }
}

private final class ObserverBox {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }
}
