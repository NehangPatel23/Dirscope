import AppKit
import UniformTypeIdentifiers

enum FileItemActions {
    static func displayPath(for item: FileItem) -> String {
        if item.isArchiveEntry {
            return "\(item.url.path)!\(item.relativePath)"
        }
        return item.url.path
    }

    static func copyPath(for item: FileItem) {
        copyPaths(for: [item])
    }

    static func copySHA256(for items: [FileItem]) {
        let hashes = items
            .filter { !$0.isLoadMoreRow && !$0.isDirectory }
            .compactMap { item -> String? in
                guard let hash = FileChecksum.sha256Hex(for: item) else { return nil }
                return "\(item.name)\t\(hash)"
            }
        guard !hashes.isEmpty else {
            NSSound.beep()
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(hashes.joined(separator: "\n"), forType: .string)
    }

    static func compressToZip(items: [FileItem]) {
        let actionable = items.filter { !$0.isLoadMoreRow }
        guard !actionable.isEmpty else {
            NSSound.beep()
            return
        }

        let panel = NSSavePanel()
        panel.title = "Compress to Zip"
        panel.message = actionable.count > 1
            ? "Create a zip archive containing \(actionable.count) items."
            : "Create a zip archive containing the selected item."
        panel.prompt = "Create"
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "Archive.zip"
        panel.allowedContentTypes = [.zip]

        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            let dest = destination.pathExtension.lowercased() == "zip"
                ? destination
                : destination.appendingPathExtension("zip")

            var entries: [ZipCompressBridge.ZipEntry] = []
            let fm = FileManager.default
            for item in actionable {
                if item.isArchiveEntry {
                    guard !item.isDirectory,
                          let data = ArchiveContentLoader.extractEntryData(from: item.url, path: item.relativePath),
                          let staged = ZipCompressBridge.stageFileForZip(
                            data: data,
                            entryPath: item.relativePath.isEmpty ? item.name : item.relativePath
                          ) else { continue }
                    entries.append(
                        ZipCompressBridge.ZipEntry(
                            sourcePath: staged.path,
                            entryPath: item.relativePath.isEmpty ? item.name : item.relativePath
                        )
                    )
                } else if item.isDirectory {
                    entries.append(ZipCompressBridge.ZipEntry(sourcePath: item.url.path, entryPath: item.name + "/"))
                } else {
                    guard fm.isReadableFile(atPath: item.url.path) else { continue }
                    entries.append(ZipCompressBridge.ZipEntry(sourcePath: item.url.path, entryPath: item.name))
                }
            }

            if !ZipCompressBridge.queueZipRequest(destination: dest, entries: entries) {
                NSSound.beep()
            }
        }
    }

    static func copyPaths(for items: [FileItem]) {
        let paths = items.filter { !$0.isLoadMoreRow }.map { displayPath(for: $0) }.joined(separator: "\n")
        guard !paths.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(paths, forType: .string)
        PathClipboardStore.record(paths: paths.components(separatedBy: "\n"))
    }

    @discardableResult
    static func revealInFinder(_ item: FileItem) -> Bool {
        revealOnDisk(items: [item])
    }

    @discardableResult
    static func revealOnDisk(items: [FileItem]) -> Bool {
        let urls = items.filter { !$0.isArchiveEntry && !$0.isLoadMoreRow }.map(\.url)
        guard !urls.isEmpty else { return false }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
        return true
    }

    @discardableResult
    static func open(_ item: FileItem) -> Bool {
        open(items: [item])
    }

    @discardableResult
    static func open(items: [FileItem]) -> Bool {
        var opened = false
        for item in items where !item.isLoadMoreRow {
            let ext = item.name.contains(".")
                ? URL(fileURLWithPath: item.name).pathExtension
                : item.url.pathExtension
            if !ext.isEmpty,
               let bundleID = PreviewSettings.alwaysOpenWithBundleID(forExtension: ext),
               openableURL(for: item) != nil {
                openWith(bundleID: bundleID, item: item)
                opened = true
                continue
            }
            if FileItemLauncher.open(item) { opened = true }
        }
        return opened
    }

    @discardableResult
    static func extract(items: [FileItem], to destination: URL) -> Int {
        let fileManager = FileManager.default
        var extractedCount = 0

        for item in items where !item.isLoadMoreRow {
            if item.isArchiveEntry {
                guard !item.isDirectory else { continue }
                let relativePath = item.relativePath.isEmpty ? item.name : item.relativePath
                let outputURL = destination.appendingPathComponent(relativePath)
                if ArchiveContentLoader.writeEntry(to: outputURL, from: item.url, path: item.relativePath) {
                    extractedCount += 1
                }
            } else if item.isBrowsableArchive {
                let outputURL = uniquedDestination(
                    destination.appendingPathComponent(item.name),
                    fileManager: fileManager
                )
                do {
                    try fileManager.copyItem(at: item.url, to: outputURL)
                    extractedCount += 1
                } catch {}
            } else if !item.isDirectory {
                let outputURL = uniquedDestination(
                    destination.appendingPathComponent(item.name),
                    fileManager: fileManager
                )
                do {
                    try fileManager.copyItem(at: item.url, to: outputURL)
                    extractedCount += 1
                } catch {}
            }
        }

        return extractedCount
    }

    static func extractToFolder(items: [FileItem]) {
        let actionable = items.filter { !$0.isLoadMoreRow }
        guard !actionable.isEmpty else {
            NSSound.beep()
            return
        }

        let panel = NSOpenPanel()
        panel.title = "Extract"
        panel.message = actionable.count > 1
            ? "Choose a folder to extract \(actionable.count) items into."
            : "Choose a folder to extract the selected item into."
        panel.prompt = "Extract"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true

        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let count = extract(items: actionable, to: destination)
                DispatchQueue.main.async {
                    if count == 0 {
                        NSSound.beep()
                    }
                }
            }
        }
    }

    private static func uniquedDestination(_ url: URL, fileManager: FileManager) -> URL {
        guard fileManager.fileExists(atPath: url.path) else { return url }
        let directory = url.deletingLastPathComponent()
        let baseName = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var counter = 1
        var candidate = url
        while fileManager.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty
                ? "\(baseName) \(counter)"
                : "\(baseName) \(counter).\(ext)"
            candidate = directory.appendingPathComponent(name)
            counter += 1
        }
        return candidate
    }

    @discardableResult
    static func openInTerminal(_ item: FileItem) -> Bool {
        guard item.isDirectory, !item.isLoadMoreRow, !item.isArchiveEntry else {
            NSSound.beep()
            return false
        }

        let path = item.url.path
        let bundleID = PreviewSettings.terminalBundleID
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            NSSound.beep()
            return false
        }

        if bundleID == PreviewSettings.defaultTerminalBundleID {
            return runTerminalAppleScript(
                command: "tell application \"Terminal\" to do script \"cd '\(appleScriptEscaped(path))'\""
            )
        }

        if bundleID == "com.googlecode.iterm2" {
            let script = """
            tell application "iTerm"
                activate
                tell (create window with default profile)
                    tell current session
                        write text "cd '\(appleScriptEscaped(path))'"
                    end tell
                end tell
            end tell
            """
            return runTerminalAppleScript(command: script)
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([item.url], withApplicationAt: appURL, configuration: configuration)
        return true
    }

    @discardableResult
    static func openInEditor(_ item: FileItem) -> Bool {
        guard !item.isDirectory, !item.isLoadMoreRow, !item.isBrowsableArchive else {
            NSSound.beep()
            return false
        }

        let url: URL
        if item.isArchiveEntry {
            guard !item.isContainer,
                  let data = ArchiveContentLoader.extractEntryData(from: item.url, path: item.relativePath),
                  let staged = ArchiveEntryOpenBridge.stage(data: data, filename: item.name) else {
                NSSound.beep()
                return false
            }
            url = staged
        } else {
            url = item.url
        }

        let bundleID = PreviewSettings.editorBundleID
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            NSSound.beep()
            return false
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration)
        return true
    }

    private static func runTerminalAppleScript(command: String) -> Bool {
        guard let script = NSAppleScript(source: command) else {
            NSSound.beep()
            return false
        }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        if error != nil {
            NSSound.beep()
            return false
        }
        return true
    }

    private static func appleScriptEscaped(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    static func openWith(_ item: FileItem, from view: NSView?) {
        presentOpenWithPanel(for: item, from: view)
    }

    static func openWith(bundleID: String, item: FileItem) {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let fileURL = openableURL(for: item) else {
            NSSound.beep()
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([fileURL], withApplicationAt: appURL, configuration: configuration) { _, error in
            if error == nil {
                PreviewSettings.recordOpenWithRecent(bundleID: bundleID)
            }
        }
    }

    private static func presentOpenWithPanel(for item: FileItem, from view: NSView?) {
        guard let url = openableURL(for: item) else {
            NSSound.beep()
            return
        }

        let panel = NSOpenPanel()
        panel.title = "Open With"
        panel.message = "Choose an application to open “\(item.name)”"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.begin { response in
            guard response == .OK, let appURL = panel.url,
                  let bundleID = Bundle(url: appURL)?.bundleIdentifier else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration) { _, error in
                if error == nil {
                    PreviewSettings.recordOpenWithRecent(bundleID: bundleID)
                }
            }
        }
    }

    private static func openableURL(for item: FileItem) -> URL? {
        if item.isArchiveEntry {
            guard !item.isContainer,
                  let data = ArchiveContentLoader.extractEntryData(from: item.url, path: item.relativePath),
                  let staged = ArchiveEntryOpenBridge.stage(data: data, filename: item.name) else {
                return nil
            }
            return staged
        }
        return item.url
    }

    static func makeOpenWithSubmenu(
        for item: FileItem,
        target: AnyObject,
        recentSelector: Selector,
        otherSelector: Selector,
        alwaysSetSelector: Selector? = nil,
        alwaysClearSelector: Selector? = nil
    ) -> NSMenu? {
        let recents = PreviewSettings.openWithRecentBundleIDs
        let enabled = openableURL(for: item) != nil
        let fileExt = item.name.contains(".")
            ? URL(fileURLWithPath: item.name).pathExtension.lowercased()
            : item.url.pathExtension.lowercased()

        let menu = NSMenu(title: "Open With")
        if !recents.isEmpty {
            for bundleID in recents {
                let title = PreviewSettings.applicationDisplayName(forBundleID: bundleID)
                let entry = NSMenuItem(title: title, action: recentSelector, keyEquivalent: "")
                entry.target = target
                entry.representedObject = bundleID
                entry.isEnabled = enabled
                menu.addItem(entry)
            }
            menu.addItem(.separator())
        }
        let other = NSMenuItem(title: "Other…", action: otherSelector, keyEquivalent: "")
        other.target = target
        other.isEnabled = enabled
        menu.addItem(other)

        if let alwaysSetSelector, !fileExt.isEmpty, !recents.isEmpty {
            menu.addItem(.separator())
            let alwaysMenu = NSMenu(title: "Always Open With")
            let currentAlways = PreviewSettings.alwaysOpenWithBundleID(forExtension: fileExt)
            for bundleID in recents {
                let appName = PreviewSettings.applicationDisplayName(forBundleID: bundleID)
                var title = "Always: \(appName)"
                if bundleID == currentAlways { title += " ✓" }
                let entry = NSMenuItem(title: title, action: alwaysSetSelector, keyEquivalent: "")
                entry.target = target
                entry.representedObject = ["bundleID": bundleID, "extension": fileExt] as NSDictionary
                entry.isEnabled = enabled
                alwaysMenu.addItem(entry)
            }
            if currentAlways != nil, let alwaysClearSelector {
                alwaysMenu.addItem(.separator())
                let clear = NSMenuItem(title: "Clear Always Open With", action: alwaysClearSelector, keyEquivalent: "")
                clear.target = target
                clear.representedObject = fileExt
                alwaysMenu.addItem(clear)
            }
            let alwaysItem = NSMenuItem(title: "Always Open With", action: nil, keyEquivalent: "")
            alwaysItem.submenu = alwaysMenu
            alwaysItem.isEnabled = enabled
            menu.addItem(alwaysItem)
        }

        return menu.items.isEmpty ? nil : menu
    }

    static func makeContextMenu(
        for item: FileItem,
        target: AnyObject,
        copySelector: Selector,
        revealSelector: Selector,
        openSelector: Selector,
        openWithSelector: Selector,
        extractSelector: Selector? = nil,
        openInTerminalSelector: Selector? = nil,
        openInEditorSelector: Selector? = nil
    ) -> NSMenu {
        makeContextMenu(
            for: [item],
            target: target,
            copySelector: copySelector,
            revealSelector: revealSelector,
            openSelector: openSelector,
            openWithSelector: openWithSelector,
            extractSelector: extractSelector,
            openInTerminalSelector: openInTerminalSelector,
            openInEditorSelector: openInEditorSelector
        )
    }

    static func makeContextMenu(
        for items: [FileItem],
        target: AnyObject,
        copySelector: Selector,
        revealSelector: Selector,
        openSelector: Selector,
        openWithSelector: Selector,
        extractSelector: Selector? = nil,
        openInTerminalSelector: Selector? = nil,
        openInEditorSelector: Selector? = nil
    ) -> NSMenu {
        let menu = NSMenu(title: "Items")
        let actionable = items.filter { !$0.isLoadMoreRow }
        guard let primary = actionable.first else { return menu }

        let plural = actionable.count > 1
        let copy = NSMenuItem(
            title: plural ? "Copy Paths" : "Copy Path",
            action: copySelector,
            keyEquivalent: ""
        )
        copy.target = target
        menu.addItem(copy)

        let reveal = NSMenuItem(title: "Reveal in Finder", action: revealSelector, keyEquivalent: "")
        reveal.target = target
        reveal.isEnabled = actionable.contains { !$0.isArchiveEntry }
        menu.addItem(reveal)

        menu.addItem(.separator())

        let open = NSMenuItem(title: plural ? "Open \(actionable.count) Items" : "Open", action: openSelector, keyEquivalent: "")
        open.target = target
        menu.addItem(open)

        if !plural {
            let enabled = openableURL(for: primary) != nil && (!primary.isContainer || primary.isArchiveEntry)
            if let submenu = makeOpenWithSubmenu(
                for: primary,
                target: target,
                recentSelector: openWithSelector,
                otherSelector: openWithSelector,
                alwaysSetSelector: NSSelectorFromString("actionAlwaysOpenWith:"),
                alwaysClearSelector: NSSelectorFromString("actionClearAlwaysOpenWith:")
            ) {
                let openWith = NSMenuItem(title: "Open With", action: nil, keyEquivalent: "")
                openWith.submenu = submenu
                openWith.isEnabled = enabled
                menu.addItem(openWith)
            } else {
                let openWith = NSMenuItem(title: "Open With…", action: openWithSelector, keyEquivalent: "")
                openWith.target = target
                openWith.isEnabled = enabled
                menu.addItem(openWith)
            }
        }

        if let openInTerminalSelector, !plural, primary.isDirectory, !primary.isArchiveEntry {
            menu.addItem(.separator())
            let terminal = NSMenuItem(title: "Open in Terminal", action: openInTerminalSelector, keyEquivalent: "")
            terminal.target = target
            menu.addItem(terminal)
        }

        if let openInEditorSelector, !plural,
           !primary.isDirectory,
           !primary.isBrowsableArchive {
            if openInTerminalSelector == nil { menu.addItem(.separator()) }
            let editor = NSMenuItem(title: "Open in Editor", action: openInEditorSelector, keyEquivalent: "")
            editor.target = target
            editor.isEnabled = !primary.isContainer || primary.isArchiveEntry
            menu.addItem(editor)
        }

        if let extractSelector,
           actionable.contains(where: { $0.isBrowsableArchive || $0.isArchiveEntry }) {
            menu.addItem(.separator())
            let extract = NSMenuItem(title: "Extract…", action: extractSelector, keyEquivalent: "")
            extract.target = target
            menu.addItem(extract)
        }

        return menu
    }
}
