import Foundation

/// In-memory archive passwords for the current Quick Look session only.
enum ArchivePasswordSession {
    private static var passwordsByPath: [String: String] = [:]
    private static let lock = NSLock()

    static func password(for archiveURL: URL) -> String? {
        let key = archiveURL.standardizedFileURL.path
        lock.lock()
        defer { lock.unlock() }
        return passwordsByPath[key]
    }

    static func setPassword(_ password: String, for archiveURL: URL) {
        let key = archiveURL.standardizedFileURL.path
        lock.lock()
        passwordsByPath[key] = password
        lock.unlock()
    }

    static func clear(for archiveURL: URL) {
        let key = archiveURL.standardizedFileURL.path
        lock.lock()
        passwordsByPath.removeValue(forKey: key)
        lock.unlock()
    }
}