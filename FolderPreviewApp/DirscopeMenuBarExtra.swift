import AppKit
import SwiftUI

@MainActor
final class DirscopeMenuBarState: ObservableObject {
    @Published var recents: [RecentEntry] = []
    @Published var pathClipboard: [String] = []
    @Published var helperInstalled = false
    @Published var helperRunning = false

    func reload() {
        recents = RecentPreviewBridge.loadEntries()
        pathClipboard = PathClipboardStore.load()
        let status = ArchiveEntryOpenBridge.backgroundOpenHelperStatus()
        helperInstalled = status.isLaunchAgentInstalled
        helperRunning = status.isRunning
    }
}

struct DirscopeMenuBarExtra: View {
    @StateObject private var state = DirscopeMenuBarState()

    var body: some View {
        Group {
            if state.recents.isEmpty {
                Button("No Recent Previews") {}
                    .disabled(true)
            } else {
                ForEach(state.recents) { entry in
                    Button(entry.name) {
                        reveal(entry.url)
                    }
                }
            }

            Button("Reveal Recent") {
                revealMostRecent()
            }
            .disabled(state.recents.isEmpty)

            if state.pathClipboard.isEmpty {
                Button("Path Clipboard (empty)") {}
                    .disabled(true)
            } else {
                Menu("Path Clipboard") {
                    ForEach(Array(state.pathClipboard.prefix(10).enumerated()), id: \.offset) { _, path in
                        Button(URL(fileURLWithPath: path).lastPathComponent) {
                            reveal(URL(fileURLWithPath: path))
                        }
                    }
                }
            }

            Divider()

            if state.helperInstalled {
                Button("Helper: \(state.helperRunning ? "Running" : "Not running")") {}
                    .disabled(true)
            } else {
                Button("Helper: LaunchAgent missing") {}
                    .disabled(true)
            }

            Divider()

            Button("Open Dirscope") {
                ArchiveEntryOpenBridge.promoteToForegroundApp()
                for window in NSApp.windows where window.canBecomeMain {
                    window.makeKeyAndOrderFront(nil)
                }
            }

            Button("Quit") {
                NSApp.terminate(nil)
            }
        }
        .onAppear {
            state.reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name(RecentPreviewBridge.darwinName))) { _ in
            state.reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name(PathClipboardStore.darwinName))) { _ in
            state.reload()
        }
    }

    private func revealMostRecent() {
        guard let url = state.recents.first?.url else { return }
        reveal(url)
    }

    private func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}