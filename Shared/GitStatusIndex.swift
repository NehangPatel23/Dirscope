import Foundation

enum GitEntryStatus: Sendable, Equatable {
    case modified
    case added
    case deleted
    case untracked
    case renamed
    case copied
    case conflicted

    var badgeLetter: String {
        switch self {
        case .modified: return "M"
        case .added: return "A"
        case .deleted: return "D"
        case .untracked: return "?"
        case .renamed: return "R"
        case .copied: return "C"
        case .conflicted: return "U"
        }
    }
}

/// Indexes `git status --porcelain -z` for badge display in folder listings.
final class GitStatusIndex {
    private let lock = NSLock()
    private var statusByAbsolutePath: [String: GitEntryStatus] = [:]
    private var repositoryRoot: URL?

    func clear() {
        lock.lock()
        statusByAbsolutePath = [:]
        repositoryRoot = nil
        lock.unlock()
    }

    func status(for item: FileItem) -> GitEntryStatus? {
        guard !item.isArchiveEntry, !item.isLoadMoreRow else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let key = item.url.standardizedFileURL.path
        return statusByAbsolutePath[key]
    }

    func refresh(previewRoot: URL, isArchivePreview: Bool, completion: (() -> Void)? = nil) {
        if isArchivePreview || ArchiveContentLoader.isArchive(previewRoot) {
            clear()
            DispatchQueue.main.async { completion?() }
            return
        }

        let root = previewRoot.standardizedFileURL
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let repo = Self.findRepositoryRoot(startingAt: root)
            let map: [String: GitEntryStatus]
            if let repo {
                map = Self.loadStatusMap(repositoryRoot: repo)
            } else {
                map = [:]
            }
            self.lock.lock()
            self.repositoryRoot = repo
            self.statusByAbsolutePath = map
            self.lock.unlock()
            DispatchQueue.main.async { completion?() }
        }
    }

    private static func findRepositoryRoot(startingAt url: URL) -> URL? {
        var current = (url.hasDirectoryPath ? url : url.deletingLastPathComponent()).standardizedFileURL
        let fm = FileManager.default
        // Cap the walk so a sandbox path quirk cannot spin forever and exhaust memory.
        for _ in 0..<64 {
            let git = current.appendingPathComponent(".git")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: git.path, isDirectory: &isDir) {
                return current
            }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { break }
            current = parent
        }
        return nil
    }

    private static func loadStatusMap(repositoryRoot: URL) -> [String: GitEntryStatus] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", repositoryRoot.path, "status", "--porcelain", "-z", "-u"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
        } catch {
            return [:]
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [:] }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return parsePorcelainZ(data, repositoryRoot: repositoryRoot)
    }

    private static func parsePorcelainZ(_ data: Data, repositoryRoot: URL) -> [String: GitEntryStatus] {
        var map: [String: GitEntryStatus] = [:]
        guard !data.isEmpty else { return map }

        let bytes = [UInt8](data)
        var index = 0

        func readToken() -> String? {
            guard index < bytes.count else { return nil }
            let start = index
            while index < bytes.count, bytes[index] != 0 {
                index += 1
            }
            let end = index
            if index < bytes.count { index += 1 }
            guard start < end else { return nil }
            return String(bytes: bytes[start..<end], encoding: .utf8)
        }

        while index < bytes.count {
            guard let statusLine = readToken() else { break }
            guard statusLine.count >= 3 else { continue }
            let xy = statusLine.prefix(2)
            var path = String(statusLine.dropFirst(3))
            if xy.first == "R" || xy.first == "C", let newPath = readToken() {
                path = newPath
            }

            let status = mapStatus(index: xy.first, workTree: xy.last)
            let absolute = repositoryRoot.appendingPathComponent(path).standardizedFileURL.path
            map[absolute] = status
        }

        return map
    }

    private static func mapStatus(index: Character?, workTree: Character?) -> GitEntryStatus {
        let x = index ?? " "
        let y = workTree ?? " "
        if x == "?" && y == "?" { return .untracked }
        if x == "U" || y == "U" || x == "!" { return .conflicted }
        if x == "A" || y == "A" { return .added }
        if x == "D" || y == "D" { return .deleted }
        if x == "R" { return .renamed }
        if x == "C" { return .copied }
        if y == "M" || x == "M" { return .modified }
        return .modified
    }
}