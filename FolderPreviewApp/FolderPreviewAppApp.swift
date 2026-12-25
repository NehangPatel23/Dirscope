import AppKit
import SwiftUI

@main
struct FolderPreviewAppApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var showsMenuBarExtra = true

    init() {
        PreviewSettings.registerDefaults()
        ArchiveEntryOpenBridge.configureLaunchMode()

        if ArchiveEntryOpenBridge.handleEarlyLaunchArguments() {
            exit(0)
        }

        // The archive-open helper is a second copy of this app. Keep it out of
        // the Dock and menu bar. Accessory is not enough: SwiftUI still shows a
        // Dock icon for a helper that owns a window.
        if ArchiveEntryOpenBridge.isBackgroundOpenHelperMode {
            Self.hideBackgroundHelper()
            _showsMenuBarExtra = State(initialValue: false)
        }

        ArchiveEntryOpenBridge.installHostOpenHandler()
    }

    var body: some Scene {
        appScenes
    }

    @SceneBuilder
    private var appScenes: some Scene {
        WindowGroup {
            if ArchiveEntryOpenBridge.isBackgroundOpenHelperMode {
                BackgroundHelperRootView()
            } else {
                ContentView()
                    .onOpenURL { url in
                        ArchiveEntryOpenBridge.handleIncomingURL(url)
                    }
            }
        }
        .defaultSize(width: 960, height: 640)
        .windowResizability(.contentMinSize)

        Settings {
            if ArchiveEntryOpenBridge.isBackgroundOpenHelperMode {
                EmptyView()
            } else {
                SettingsView()
            }
        }

        MenuBarExtra(
            AppBranding.name,
            systemImage: "scope",
            isInserted: $showsMenuBarExtra
        ) {
            if ArchiveEntryOpenBridge.isBackgroundOpenHelperMode {
                EmptyView()
            } else {
                DirscopeMenuBarExtra()
            }
        }
    }

    static func hideBackgroundHelper() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        for window in NSApplication.shared.windows {
            window.orderOut(nil)
        }
    }
}

private struct BackgroundHelperRootView: View {
    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                FolderPreviewAppApp.hideBackgroundHelper()
                DispatchQueue.main.async {
                    FolderPreviewAppApp.hideBackgroundHelper()
                }
            }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        hideHelperIfNeeded()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        hideHelperIfNeeded()
        // SwiftUI can restore a Dock icon after the first window is created.
        for delay in [0.05, 0.2, 0.6, 1.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.hideHelperIfNeeded()
            }
        }
        ArchiveEntryOpenBridge.processPendingOpenOnLaunch()
        _ = ArchiveDMGMountBridge.processPendingMountIfNeeded()
        _ = ArchiveDMGMountBridge.processPendingDetachIfNeeded()
        SearchHUDController.shared.start()
        // Zip compress helper runs in the Quick Look / shared extension module; the host
        // reloads pending archive opens via ArchiveEntryOpenBridge above.
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if ArchiveEntryOpenBridge.isBackgroundOpenHelperMode {
            hideHelperIfNeeded()
        } else {
            ArchiveEntryOpenBridge.promoteToForegroundApp()
        }
        _ = ArchiveEntryOpenBridge.processPendingOpenIfNeeded()
        _ = ArchiveDMGMountBridge.processPendingMountIfNeeded()
        _ = ArchiveDMGMountBridge.processPendingDetachIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        ArchiveEntryOpenBridge.applicationWillTerminate()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if ArchiveEntryOpenBridge.isBackgroundOpenHelperMode {
            return false
        }
        ArchiveEntryOpenBridge.promoteToForegroundApp()
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            ArchiveEntryOpenBridge.handleIncomingURL(url)
        }
    }

    private func hideHelperIfNeeded() {
        guard ArchiveEntryOpenBridge.isBackgroundOpenHelperMode else { return }
        FolderPreviewAppApp.hideBackgroundHelper()
    }
}
