import Foundation

enum InlineFilePreviewLoader {
    private static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "yaml", "yml", "json", "swift", "py", "js", "ts",
        "jsx", "tsx", "html", "htm", "css", "scss", "sass", "less", "xml", "sh", "bash", "zsh",
        "fish", "env", "toml", "ini", "log", "csv", "sql", "rb", "go", "rs", "java",
        "kt", "kts", "c", "cpp", "cc", "cxx", "h", "hpp", "hh", "m", "mm", "plist",
        "dart", "php", "vue", "svelte", "lua", "r", "scala", "cs", "fs", "fsx", "zig",
        "nim", "ex", "exs", "erl", "hrl", "clj", "cljs", "groovy", "gradle", "tf",
        "tfvars", "proto", "graphql", "gql", "prisma", "nix", "v", "sv", "vhd", "vhdl",
        "asm", "s", "pas", "pp", "ada", "adb", "ads", "cmake", "xcconfig", "entitlements",
        "properties", "conf", "cfg", "cnf", "editorconfig", "gitignore", "gitattributes",
        "dockerignore", "mod", "sum", "lock", "sol", "wat", "wasm", "jl", "lisp", "el",
        "hs", "lhs", "ml", "mli", "f90", "f95", "f03", "vb", "vbs", "ps1", "psm1",
        "bat", "cmd", "reg", "rst", "tex", "bib", "sty", "cls", "jsonc", "json5",
        "http", "har", "patch", "diff", "map", "podspec", "modulemap", "swiftinterface",
        "strings", "xib", "storyboard", "pbxproj", "xcscheme", "xcworkspacedata"
    ]

    private static let exactFileNames: Set<String> = [
        "dockerfile", "makefile", "makefile.am", "makefile.in", "cmakelists.txt", "gemfile", "rakefile", "procfile"
    ]

    private static let dotfileNames: Set<String> = [
        "prettierrc", "eslintrc", "npmrc", "yarnrc", "bashrc", "zshrc", "profile", "bash_profile",
        "swiftlint.yml", "clang-format", "clang-tidy"
    ]

    static let maxPreviewBytes = 2_000_000
    static let progressiveFirstChunkBytes = 131_072

    static let truncationNotice = "\n\n… Preview truncated …"

    static func isTextPreviewable(_ url: URL) -> Bool {
        isTextPreviewable(fileName: url.lastPathComponent)
    }

    static func isTextPreviewable(fileName: String) -> Bool {
        let lower = fileName.lowercased()
        let ext = URL(fileURLWithPath: lower).pathExtension

        if !ext.isEmpty, textExtensions.contains(ext) { return true }
        if exactFileNames.contains(lower) { return true }

        guard lower.hasPrefix(".") else { return false }

        let stem = String(lower.dropFirst())
        if textExtensions.contains(stem) { return true }
        if stem.hasPrefix("env") { return true }
        if dotfileNames.contains(stem) { return true }

        return false
    }

    static func loadText(from url: URL) -> String? {
        guard let data = readPreviewData(from: url) else { return nil }
        return decodeText(from: data.bytes, fileLargerThanCap: data.fileExceedsCap)
    }

    static func loadText(from data: Data, fileLargerThanCap: Bool = false) -> String? {
        decodeText(from: data, fileLargerThanCap: fileLargerThanCap)
    }

    struct PreviewData {
        let bytes: Data
        let fileExceedsCap: Bool
    }

    static func readPreviewData(from url: URL) -> PreviewData? {
        var loaded: Data?
        var coordinatorError: NSError?
        let coordinator = NSFileCoordinator()

        coordinator.coordinate(
            readingItemAt: url,
            options: [.withoutChanges],
            error: &coordinatorError
        ) { readURL in
            let values = try? readURL.resourceValues(forKeys: [.fileSizeKey])
            let fileSize = values?.fileSize ?? 0
            let handle = try? FileHandle(forReadingFrom: readURL)
            defer { try? handle?.close() }
            if let handle {
                let capped = min(max(fileSize, 0), maxPreviewBytes + 1)
                loaded = try? handle.read(upToCount: capped)
            } else {
                loaded = try? Data(contentsOf: readURL, options: [.mappedIfSafe])
            }
        }

        guard let loaded else { return nil }
        let exceeds = loaded.count > maxPreviewBytes
        let bytes = exceeds ? Data(loaded.prefix(maxPreviewBytes)) : loaded
        return PreviewData(bytes: bytes, fileExceedsCap: exceeds)
    }

    static func looksLikeText(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        let sample = data.prefix(8_192)
        if sample.contains(0) { return false }
        return String(data: sample, encoding: .utf8) != nil
            || String(data: sample, encoding: .ascii) != nil
    }

    static func decodeText(from data: Data, fileLargerThanCap: Bool = false) -> String? {
        guard !data.isEmpty else { return nil }
        let body = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .ascii)
        guard let body else { return nil }
        if fileLargerThanCap || data.count >= maxPreviewBytes {
            return body + truncationNotice
        }
        return body
    }

    static func progressiveChunks(from data: Data, fileLargerThanCap: Bool) -> (initial: String, full: String)? {
        guard let full = decodeText(from: data, fileLargerThanCap: fileLargerThanCap) else { return nil }
        if data.count <= progressiveFirstChunkBytes {
            return (full, full)
        }
        let firstSlice = data.prefix(progressiveFirstChunkBytes)
        guard let initial = String(data: firstSlice, encoding: .utf8)
            ?? String(data: firstSlice, encoding: .ascii) else {
            return (full, full)
        }
        return (initial, full)
    }
}