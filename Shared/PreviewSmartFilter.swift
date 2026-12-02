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
        let ext = URL(fileURLWithPath: item.name).pathExtension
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