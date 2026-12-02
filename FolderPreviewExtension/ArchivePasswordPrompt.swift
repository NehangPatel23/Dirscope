import AppKit

enum ArchivePasswordPrompt {
    /// One-shot password sheet; never logs the entered password.
    static func requestPassword(for archiveURL: URL, in view: NSView, completion: @escaping (String?) -> Void) {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "Password Required"
            alert.informativeText = "“\(archiveURL.lastPathComponent)” appears to be password-protected."
            alert.alertStyle = .informational

            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            field.placeholderString = "Password"
            alert.accessoryView = field
            alert.addButton(withTitle: "Unlock")
            alert.addButton(withTitle: "Cancel")

            if let window = view.window {
                alert.beginSheetModal(for: window) { response in
                    if response == .alertFirstButtonReturn, !field.stringValue.isEmpty {
                        completion(field.stringValue)
                    } else {
                        completion(nil)
                    }
                }
            } else {
                let response = alert.runModal()
                if response == .alertFirstButtonReturn, !field.stringValue.isEmpty {
                    completion(field.stringValue)
                } else {
                    completion(nil)
                }
            }
        }
    }
}