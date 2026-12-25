import Foundation
import UniformTypeIdentifiers

enum PreviewSmartFilter: String, CaseIterable, Identifiable {
    case all
    case images
    case code
    case documents
    case media
    case large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .images: return "Images"
        case .code: return "Code"
        case .documents: return "Documents"
        case .media: return "Media"
        case .large: return "Large (>10MB)"
        }
    }

    /// Whether a file's extension alone decides the match.
    var matchesByExtensionAlone: Bool {
        switch self {
        case .images, .code, .documents, .media:
            return true
        case .all, .large:
            return false
        }
    }

    func matches(_ item: FileItem) -> Bool {
        if item.isLoadMoreRow { return true }
        switch self {
        case .all:
            return true
        case .images:
            return FileKindHeuristics.isImage(item)
        case .code:
            return FileKindHeuristics.isCode(item)
        case .documents:
            return FileKindHeuristics.isDocument(item)
        case .media:
            return FileKindHeuristics.isMedia(item)
        case .large:
            return (item.size ?? 0) > 10_000_000
        }
    }
}

enum TagFilter {
    static let anyTagged = "__any__"

    static func isActive(_ filter: String) -> Bool {
        !filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func matches(_ item: FileItem, filter: String) -> Bool {
        if item.isLoadMoreRow { return true }
        let trimmed = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let tags = item.tagNames ?? []
        if trimmed == anyTagged {
            return !tags.isEmpty
        }
        return tags.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
    }
}

enum FileKindHeuristics {
    private static let codeExtensions: Set<String> = [
        "swift", "m", "mm", "h", "c", "cc", "cpp", "hpp", "rs", "go", "py", "pyw", "rb",
        "js", "jsx", "ts", "tsx", "vue", "svelte", "java", "kt", "kts", "scala", "clj",
        "hs", "lua", "php", "pl", "pm", "r", "sh", "bash", "zsh", "fish", "sql", "graphql",
        "json", "yaml", "yml", "toml", "xml", "html", "htm", "css", "scss", "sass", "less",
        "dart", "ex", "exs", "erl", "elm", "tf", "proto", "cmake", "make", "mk", "zig", "nim"
    ]

    private static let documentExtensions: Set<String> = [
        "pdf", "doc", "docx", "docm", "dot", "dotx", "rtf", "txt", "text", "md", "markdown",
        "pages", "numbers", "key", "odt", "ods", "odp", "epub", "csv", "tsv", "xls", "xlsx",
        "ppt", "pptx", "rst", "tex", "wpd"
    ]

    static func fileExtension(for item: FileItem) -> String {
        let ext = (item.name as NSString).pathExtension
        if !ext.isEmpty { return ext.lowercased() }
        return item.url.pathExtension.lowercased()
    }

    static func isImage(_ item: FileItem) -> Bool {
        guard !item.isDirectory else { return false }
        let ext = fileExtension(for: item)
        if let type = UTType(filenameExtension: ext) {
            return type.conforms(to: .image) && type.identifier != "public.svg-image"
        }
        return false
    }

    static func isCode(_ item: FileItem) -> Bool {
        guard !item.isDirectory else { return false }
        return codeExtensions.contains(fileExtension(for: item))
    }

    static func isDocument(_ item: FileItem) -> Bool {
        guard !item.isDirectory else { return false }
        let ext = fileExtension(for: item)
        if documentExtensions.contains(ext) { return true }
        if let type = UTType(filenameExtension: ext) {
            return type.conforms(to: .pdf)
                || type.conforms(to: .plainText)
                || type.conforms(to: .rtf)
        }
        return false
    }

    static func isMedia(_ item: FileItem) -> Bool {
        guard !item.isDirectory else { return false }
        let ext = fileExtension(for: item)
        if let type = UTType(filenameExtension: ext) {
            return type.conforms(to: .movie)
                || type.conforms(to: .audio)
                || type.conforms(to: .audiovisualContent)
        }
        return ["mp4", "mov", "m4v", "avi", "mkv", "webm", "mp3", "m4a", "aac", "wav", "flac", "aiff"].contains(ext)
    }
}

/// Checks whether a folder holds anything the kind and tag filters would show.
enum FolderMatchScanner {
    /// A folder that takes longer than this to walk is left unanswered.
    static let timeBudget: TimeInterval = 2

    /// Returns `nil` when there is no answer: the item is not a folder, the scan was cancelled,
    /// ran out of time, or could not read part of the tree.
    static func containsMatch(
        in folder: FileItem,
        smartFilter: PreviewSmartFilter,
        tagFilter: String,
        isCancelled: () -> Bool = { false }
    ) -> Bool? {
        guard folder.isDirectory else { return nil }

        // Type lookups are slow next to listing a folder, so each extension is judged once.
        var kindAnswers: [String: Bool] = [:]

        func matchesKind(_ item: FileItem) -> Bool {
            guard smartFilter.matchesByExtensionAlone, !item.isDirectory else {
                return smartFilter.matches(item)
            }
            let ext = FileKindHeuristics.fileExtension(for: item)
            if let known = kindAnswers[ext] { return known }
            let answer = smartFilter.matches(item)
            kindAnswers[ext] = answer
            return answer
        }

        func matches(_ item: FileItem) -> Bool {
            matchesKind(item) && TagFilter.matches(item, filter: tagFilter)
        }

        if folder.isArchiveEntry {
            return ArchiveContentLoader.containsFile(in: folder.url, under: folder.relativePath, where: matches)
        }

        var keys: Set<URLResourceKey> = [.isDirectoryKey]
        if smartFilter == .large { keys.insert(.fileSizeKey) }
        if TagFilter.isActive(tagFilter) { keys.insert(.tagNamesKey) }

        var unreadable = false
        guard let enumerator = FileManager.default.enumerator(
            at: folder.url,
            includingPropertiesForKeys: Array(keys),
            options: PreviewSettings.showHiddenFiles ? [] : [.skipsHiddenFiles],
            errorHandler: { _, _ in
                unreadable = true
                return true
            }
        ) else { return nil }

        let deadline = Date().addingTimeInterval(timeBudget)
        var visited = 0
        for case let url as URL in enumerator {
            visited += 1
            if visited % 256 == 0, isCancelled() || Date() > deadline { return nil }
            guard let values = try? url.resourceValues(forKeys: keys) else {
                unreadable = true
                continue
            }
            let item = FileItem(
                url: url,
                name: url.lastPathComponent,
                isDirectory: values.isDirectory ?? false,
                size: values.fileSize.map { Int64($0) },
                modificationDate: nil,
                creationDate: nil,
                kind: "",
                tagNames: values.tagNames
            )
            if matches(item) { return true }
        }
        return unreadable ? nil : false
    }
}

/// Remembers which folders hold a match for the active kind and tag filters.
/// Folders are scanned off the main thread, so a folder has no answer until its scan finishes.
/// Use from the main thread.
final class FolderMatchIndex {
    /// One run of scans for one filter and listing. Shared with the scanning threads.
    private final class ScanSession {
        private let lock = NSLock()
        private var cancelled = false
        private var undelivered: [String: Bool] = [:]

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }

        /// Returns `true` when this is the first answer waiting for delivery.
        func add(_ answer: Bool, for id: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            let isFirst = undelivered.isEmpty
            undelivered[id] = answer
            return isFirst
        }

        func takeUndelivered() -> [String: Bool] {
            lock.lock()
            defer { lock.unlock() }
            let taken = undelivered
            undelivered.removeAll()
            return taken
        }
    }

    /// Answers that arrive within this long of each other reach the list as one update.
    private static let deliveryDelay: TimeInterval = 0.1

    /// Several folders are scanned at once so one large folder does not hold up the rest.
    private static let scanQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.dirscope.folder-match-scan"
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()

    /// Called on the main thread when a scan finds a folder with no match.
    var onFoldersRuledOut: (() -> Void)?

    private(set) var smartFilter: PreviewSmartFilter = .all
    private(set) var tagFilter = ""
    private var answers: [String: Bool] = [:]
    private var requestedIDs: Set<String> = []
    private var pending: [FileItem] = []
    private var session = ScanSession()

    var isFiltering: Bool {
        smartFilter != .all || TagFilter.isActive(tagFilter)
    }

    func setFilters(smartFilter: PreviewSmartFilter, tagFilter: String) {
        guard smartFilter != self.smartFilter || tagFilter != self.tagFilter else { return }
        self.smartFilter = smartFilter
        self.tagFilter = tagFilter
        reset()
    }

    /// Forgets every answer and stops running scans. Call when the listing changes.
    func reset() {
        session.cancel()
        session = ScanSession()
        answers.removeAll()
        requestedIDs.removeAll()
        pending.removeAll()
    }

    /// `nil` until the folder has been scanned. With `queueScan`, an unscanned folder is
    /// lined up for the next `scanPending()`.
    func holdsMatch(_ folder: FileItem, queueScan: Bool = true) -> Bool? {
        if let answer = answers[folder.id] { return answer }
        if queueScan, requestedIDs.insert(folder.id).inserted {
            pending.append(folder)
        }
        return nil
    }

    func scanPending() {
        guard !pending.isEmpty else { return }
        let folders = pending
        pending.removeAll()
        let session = self.session
        let smartFilter = self.smartFilter
        let tagFilter = self.tagFilter

        for folder in folders {
            Self.scanQueue.addOperation { [weak self] in
                guard !session.isCancelled,
                      let answer = FolderMatchScanner.containsMatch(
                          in: folder,
                          smartFilter: smartFilter,
                          tagFilter: tagFilter,
                          isCancelled: { session.isCancelled }
                      ),
                      session.add(answer, for: folder.id) else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.deliveryDelay) {
                    guard let self, self.session === session else { return }
                    self.record(session.takeUndelivered())
                }
            }
        }
    }

    private func record(_ found: [String: Bool]) {
        answers.merge(found) { _, new in new }
        if found.values.contains(false) {
            onFoldersRuledOut?()
        }
    }
}
