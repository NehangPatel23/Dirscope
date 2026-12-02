import Foundation

enum EnvSecretsRedactor {
    static func isEnvFile(fileName: String) -> Bool {
        let name = (fileName as NSString).lastPathComponent
        if name == ".env" || name.hasPrefix(".env.") || name.hasSuffix(".env") {
            return true
        }
        let ext = (name as NSString).pathExtension.lowercased()
        if ext == "env" { return true }
        let stem = (name as NSString).deletingPathExtension.lowercased()
        return stem == "env" || stem.hasPrefix("env.") || name.lowercased().hasPrefix(".env")
    }

    static func redact(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { lineSub -> String in
            let line = String(lineSub)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                return line
            }
            guard let eq = line.firstIndex(of: "=") else { return line }
            let key = String(line[..<eq])
            let keyTrimmed = key.trimmingCharacters(in: .whitespaces)
            guard !keyTrimmed.isEmpty,
                  keyTrimmed.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil else {
                return line
            }
            return "\(key)=********"
        }.joined(separator: "\n")
    }
}
