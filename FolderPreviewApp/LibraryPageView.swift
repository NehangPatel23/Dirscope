import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct LibraryPageView: View {
    @State private var favorites: [FavoriteEntry] = []
    @State private var recents: [RecentEntry] = []
    @State private var pathClipboard: [String] = []
    @State private var archiveBookmarks: [ArchiveBookmarkEntry] = []
    @State private var showCompareSheet = false
    @State private var compareResult: FolderCompareResult?
    @State private var compareNote = ""

    var body: some View {
        SettingsPage(title: "Library") {
            trashSection

            SettingsGroup {
                SettingsControlRow(
                    title: "Favorites",
                    subtitle: "Pinned folders for quick access in Finder.",
                    showsDivider: false
                ) {
                    Button("Add…") { addFavorite() }
                        .buttonStyle(.bordered)
                }
            }

            if favorites.isEmpty {
                emptyRow("No favorites yet")
            } else {
                SettingsGroup {
                    ForEach(Array(favorites.enumerated()), id: \.element.id) { index, entry in
                        libraryRow(
                            title: entry.name,
                            subtitle: entry.path,
                            showsDivider: index < favorites.count - 1,
                            onReveal: { reveal(entry.url) },
                            onRemove: { FavoritesStore.remove(path: entry.path); reload() }
                        )
                    }
                }
            }

            SettingsGroup {
                SettingsControlRow(
                    title: "Recents",
                    subtitle: "Folders and archives opened recently in Quick Look.",
                    showsDivider: false
                ) {
                    EmptyView()
                }
            }

            if recents.isEmpty {
                emptyRow("No recent previews yet — press Space on a folder in Finder.")
            } else {
                SettingsGroup {
                    ForEach(Array(recents.enumerated()), id: \.element.id) { index, entry in
                        libraryRow(
                            title: entry.name,
                            subtitle: entry.path,
                            showsDivider: index < recents.count - 1,
                            onReveal: { reveal(entry.url) },
                            onRemove: { RecentPreviewBridge.remove(path: entry.path); reload() }
                        )
                    }
                }
            }

            pathClipboardSection
            archiveBookmarksSection
            compareSection
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name(RecentPreviewBridge.darwinName))) { _ in
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name(FavoritesStore.darwinName))) { _ in
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name(PathClipboardStore.darwinName))) { _ in
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name(ArchiveBookmarksStore.darwinName))) { _ in
            reload()
        }
        .sheet(isPresented: $showCompareSheet) {
            compareSheet
        }
    }

    private var trashSection: some View {
        SettingsGroup {
            SettingsControlRow(
                title: "Trash",
                subtitle: "Open the user Trash folder or empty it via Finder.",
                showsDivider: false
            ) {
                HStack(spacing: 8) {
                    Button("Open Trash") { openTrash() }
                        .buttonStyle(.bordered)
                    Button("Empty Trash…") { confirmEmptyTrash() }
                        .buttonStyle(.borderless)
                }
            }
        }
        .padding(.bottom, 18)
    }

    private var pathClipboardSection: some View {
        Group {
            SettingsGroup {
                SettingsControlRow(
                    title: "Path clipboard",
                    subtitle: "Recent paths copied from Quick Look.",
                    showsDivider: false
                ) {
                    if !pathClipboard.isEmpty {
                        Button("Clear") {
                            PathClipboardStore.clear()
                            reload()
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            .padding(.top, 18)

            if pathClipboard.isEmpty {
                emptyRow("No copied paths yet.")
            } else {
                SettingsGroup {
                    ForEach(Array(pathClipboard.enumerated()), id: \.offset) { index, path in
                        libraryRow(
                            title: URL(fileURLWithPath: path).lastPathComponent,
                            subtitle: path,
                            showsDivider: index < pathClipboard.count - 1,
                            onReveal: { reveal(URL(fileURLWithPath: path)) },
                            onRemove: { PathClipboardStore.remove(path: path); reload() }
                        )
                    }
                }
            }
        }
    }

    private var archiveBookmarksSection: some View {
        Group {
            SettingsGroup {
                SettingsControlRow(
                    title: "Archive bookmarks",
                    subtitle: "Pinned paths inside zip and other archives.",
                    showsDivider: false
                ) {
                    EmptyView()
                }
            }
            .padding(.top, 18)

            if archiveBookmarks.isEmpty {
                emptyRow("No archive bookmarks yet.")
            } else {
                SettingsGroup {
                    ForEach(Array(archiveBookmarks.enumerated()), id: \.element.id) { index, entry in
                        libraryRow(
                            title: entry.label,
                            subtitle: "\(entry.archivePath) → \(entry.entryPath)",
                            showsDivider: index < archiveBookmarks.count - 1,
                            onReveal: { reveal(URL(fileURLWithPath: entry.archivePath)) },
                            onRemove: { ArchiveBookmarksStore.remove(id: entry.id); reload() }
                        )
                    }
                }
            }
        }
    }

    private var compareSection: some View {
        SettingsGroup {
            SettingsControlRow(
                title: "Compare folders",
                subtitle: "Diff first-level children by name, size, and modified date.",
                showsDivider: false
            ) {
                Button("Compare…") { runCompareFolders() }
                    .buttonStyle(.bordered)
            }
        }
        .padding(.top, 18)
    }

    private var compareSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Folder comparison")
                .font(.headline)
            if !compareNote.isEmpty {
                Text(compareNote)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            if let result = compareResult {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        compareBlock(title: "Added (\(result.added.count))", lines: result.added)
                        compareBlock(title: "Removed (\(result.removed.count))", lines: result.removed)
                        if !result.changed.isEmpty {
                            Text("Changed (\(result.changed.count))")
                                .font(.system(size: 13, weight: .semibold))
                            ForEach(Array(result.changed.enumerated()), id: \.offset) { _, item in
                                Text("\(item.name) — size \(formatSize(item.leftSize)) → \(formatSize(item.rightSize))")
                                    .font(.system(size: 12, design: .monospaced))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack {
                Spacer()
                Button("Done") { showCompareSheet = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480, height: 360)
    }

    private func compareBlock(title: String, lines: [String]) -> some View {
        Group {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            if lines.isEmpty {
                Text("(none)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(.system(size: 12, design: .monospaced))
                }
            }
        }
    }

    private func formatSize(_ size: Int64?) -> String {
        guard let size else { return "—" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .padding(.vertical, 8)
            .padding(.leading, 4)
    }

    private func libraryRow(
        title: String,
        subtitle: String,
        showsDivider: Bool,
        onReveal: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) -> some View {
        SettingsControlRow(title: title, subtitle: subtitle, showsDivider: showsDivider) {
            HStack(spacing: 8) {
                Button("Reveal") { onReveal() }
                    .buttonStyle(.bordered)
                Button("Remove") { onRemove() }
                    .buttonStyle(.borderless)
            }
        }
    }

    private func reload() {
        favorites = FavoritesStore.loadEntries()
        recents = RecentPreviewBridge.loadEntries()
        pathClipboard = PathClipboardStore.load()
        archiveBookmarks = ArchiveBookmarksStore.load()
    }

    private func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func addFavorite() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Favorite"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            _ = FavoritesStore.add(url: url)
            reload()
        }
    }

    private func openTrash() {
        if let trash = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first {
            NSWorkspace.shared.open(trash)
        }
    }

    private func confirmEmptyTrash() {
        let alert = NSAlert()
        alert.messageText = "Empty Trash?"
        alert.informativeText = "This permanently deletes items in the Trash. Finder will perform the operation."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Empty Trash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        emptyTrashViaFinder()
    }

    private func emptyTrashViaFinder() {
        let source = #"tell application "Finder" to empty trash"#
        guard let script = NSAppleScript(source: source) else { return }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
    }

    private func runCompareFolders() {
        let panel = NSOpenPanel()
        panel.title = "Choose left folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.begin { response in
            guard response == .OK, let left = panel.url else { return }
            let panel2 = NSOpenPanel()
            panel2.title = "Choose right folder"
            panel2.canChooseFiles = false
            panel2.canChooseDirectories = true
            panel2.allowsMultipleSelection = false
            panel2.prompt = "Compare"
            panel2.begin { response2 in
                guard response2 == .OK, let right = panel2.url else { return }
                if let result = FolderCompareEngine.compare(left: left, right: right) {
                    compareResult = result
                    compareNote = "\(left.path)\nvs\n\(right.path)"
                } else {
                    compareResult = nil
                    compareNote = "Could not compare the selected folders."
                }
                showCompareSheet = true
            }
        }
    }
}