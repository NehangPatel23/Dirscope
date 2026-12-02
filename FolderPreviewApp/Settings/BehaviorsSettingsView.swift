import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BehaviorsSettingsView: View {
    @State private var showHiddenFiles = PreviewSettings.showHiddenFiles
    @State private var followSymlinks = PreviewSettings.followSymlinks
    @State private var keepFoldersOnTop = PreviewSettings.keepFoldersOnTop
    @State private var expandChildFolders = PreviewSettings.expandChildFolders
    @State private var folderDepth = PreviewSettings.folderDepth
    @State private var helperInstalled = false
    @State private var helperRunning = false
    @State private var helperPath: String?
    @State private var helperMessage: String?
    @State private var mountHelperRunning = false
    @State private var activeMounts = 0
    @State private var terminalBundleID = PreviewSettings.terminalBundleID
    @State private var editorBundleID = PreviewSettings.editorBundleID
    @State private var terminalAppName = PreviewSettings.applicationDisplayName(forBundleID: PreviewSettings.terminalBundleID)
    @State private var editorAppName = PreviewSettings.applicationDisplayName(forBundleID: PreviewSettings.editorBundleID)

    var body: some View {
        Form {
            Section("Listing") {
                Toggle(isOn: $showHiddenFiles) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Include hidden items")
                        SettingHint("Shows files and folders whose names begin with a period.")
                    }
                }
                .onChange(of: showHiddenFiles) { PreviewSettings.showHiddenFiles = $0 }

                Toggle(isOn: $followSymlinks) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Follow symlinks when opening folders")
                        SettingHint("Resolves the folder path to its target before listing contents.")
                    }
                }
                .onChange(of: followSymlinks) { PreviewSettings.followSymlinks = $0 }

                Toggle(isOn: $keepFoldersOnTop) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sort folders first")
                        SettingHint("Keeps directories grouped above regular files when sorting.")
                    }
                }
                .onChange(of: keepFoldersOnTop) { PreviewSettings.keepFoldersOnTop = $0 }

                Toggle(isOn: $expandChildFolders) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-expand subfolders")
                        SettingHint("Opens nested folders automatically so you can browse deeper levels inline.")
                    }
                }
                .onChange(of: expandChildFolders) { PreviewSettings.expandChildFolders = $0 }
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Stepper(value: $folderDepth, in: 1...7) {
                        HStack {
                            Text("Maximum nesting depth")
                            Spacer()
                            Text("\(folderDepth)")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    .onChange(of: folderDepth) { PreviewSettings.folderDepth = $0 }

                    SettingHint("Limits how many folder levels Dirscope expands inside the preview.")
                }
            } footer: {
                Text("Higher values reveal deeper folder trees but may take longer to load in very large directories.")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("LaunchAgent")
                        Spacer()
                        Text(helperInstalled ? "Installed" : "Missing")
                            .foregroundStyle(helperInstalled ? Color.secondary : Color.orange)
                    }

                    HStack {
                        Text("Helper process")
                        Spacer()
                        Text(helperRunning ? "Running" : "Not running")
                            .foregroundStyle(helperRunning ? Color.secondary : Color.orange)
                    }

                    if let helperPath {
                        SettingHint(helperPath)
                    } else {
                        SettingHint("Install Dirscope to /Applications to enable archive file opens.")
                    }

                    Button("Reinstall background helper") {
                        reinstallHelper()
                    }
                    .disabled(helperPath == nil)

                    if let helperMessage {
                        Text(helperMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Archive file opens")
            } footer: {
                Text("Quick Look uses a headless helper to open files inside archives in their default apps.")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Terminal application")
                            SettingHint(terminalAppName)
                        }
                        Spacer()
                        Button("Choose…") { chooseTerminalApp() }
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Code editor")
                            SettingHint(editorAppName)
                        }
                        Spacer()
                        Button("Choose…") { chooseEditorApp() }
                    }

                    HStack(spacing: 12) {
                        Button("Restore defaults") {
                            PreviewSettings.terminalBundleID = PreviewSettings.defaultTerminalBundleID
                            PreviewSettings.editorBundleID = PreviewSettings.defaultEditorBundleID()
                            reloadExternalApps()
                        }
                        .buttonStyle(.borderless)
                    }

                    SettingHint("Quick Look context menus use these apps for Open in Terminal and Open in Editor.")
                }
            } header: {
                Text("External applications")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Mount helper process")
                        Spacer()
                        Text(mountHelperRunning ? "Running" : "Not running")
                            .foregroundStyle(mountHelperRunning ? Color.secondary : Color.orange)
                    }

                    HStack {
                        Text("Active DMG mounts")
                        Spacer()
                        Text("\(activeMounts)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    SettingHint("The same background helper attaches .dmg files for Quick Look listings.")
                }
            } header: {
                Text("Disk image mounts")
            } footer: {
                Text("Mounts are read-only, auto-detach after a timeout, and detach when the preview closes.")
            }

            Section {
                Button("Export Diagnostics…") {
                    DiagnosticsExporter.presentExportPanel()
                }
            } header: {
                Text("Support")
            } footer: {
                Text("Writes a zip with app version, redacted preferences, helper status, system summary, and log paths. Passwords are never included.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollDisabled(true)
        .background(Color.clear)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onReceive(NotificationCenter.default.publisher(for: .previewSettingsDidChange)) { _ in
            reloadFromStore()
        }
        .onAppear {
            reloadFromStore()
            refreshHelperStatus()
            reloadExternalApps()
        }
    }

    private func refreshHelperStatus() {
        let status = ArchiveEntryOpenBridge.backgroundOpenHelperStatus()
        helperInstalled = status.isLaunchAgentInstalled
        helperRunning = status.isRunning
        helperPath = status.helperExecutablePath

        let mountStatus = ArchiveDMGMountBridge.mountHelperStatus()
        mountHelperRunning = mountStatus.helperRunning
        activeMounts = mountStatus.activeMounts
    }

    private func reinstallHelper() {
        helperMessage = nil
        if ArchiveEntryOpenBridge.reinstallBackgroundOpenHelper() {
            helperMessage = "Background helper reinstalled."
        } else {
            helperMessage = "Could not reinstall the helper. Try running ./install-app.sh."
        }
        refreshHelperStatus()
    }

    private func reloadFromStore() {
        PreviewSettings.reloadFromDisk()
        showHiddenFiles = PreviewSettings.showHiddenFiles
        followSymlinks = PreviewSettings.followSymlinks
        keepFoldersOnTop = PreviewSettings.keepFoldersOnTop
        expandChildFolders = PreviewSettings.expandChildFolders
        folderDepth = PreviewSettings.folderDepth
        reloadExternalApps()
    }

    private func reloadExternalApps() {
        terminalBundleID = PreviewSettings.terminalBundleID
        editorBundleID = PreviewSettings.editorBundleID
        terminalAppName = PreviewSettings.applicationDisplayName(forBundleID: terminalBundleID)
        editorAppName = PreviewSettings.applicationDisplayName(forBundleID: editorBundleID)
    }

    private func chooseTerminalApp() {
        pickApplication { bundleID in
            PreviewSettings.terminalBundleID = bundleID
            reloadExternalApps()
        }
    }

    private func chooseEditorApp() {
        pickApplication { bundleID in
            PreviewSettings.editorBundleID = bundleID
            reloadExternalApps()
        }
    }

    private func pickApplication(onPick: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "Choose Application"
        panel.message = "Select a macOS application."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.begin { response in
            guard response == .OK,
                  let url = panel.url,
                  let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
            onPick(bundleID)
        }
    }
}

#Preview {
    BehaviorsSettingsView()
        .padding()
}
