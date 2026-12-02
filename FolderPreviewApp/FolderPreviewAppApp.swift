import AppKit
import SwiftUI

@main
struct FolderPreviewAppApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        PreviewSettings.registerDefaults()
        ArchiveEntryOpenBridge.configureLaunchMode()

        if ArchiveEntryOpenBridge.handleEarlyLaunchArguments() {
            exit(0)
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

        // Omitted in helper runs via `.accessory` activation policy (no menu-bar presence).
        MenuBarExtra(AppBranding.name, systemImage: "scope") {
            if ArchiveEntryOpenBridge.isBackgroundOpenHelperMode {
                EmptyView()
            } else {
                DirscopeMenuBarExtra()
            }
        }
    }
}

private struct BackgroundHelperRootView: View {
    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                NSApp.setActivationPolicy(.accessory)
                DispatchQueue.main.async {
                    for window in NSApp.windows where window.canBecomeMain {
                        window.orderOut(nil)
                    }
                }
            }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if ArchiveEntryOpenBridge.isBackgroundOpenHelperMode {
            NSApp.setActivationPolicy(.accessory)
        }
        ArchiveEntryOpenBridge.processPendingOpenOnLaunch()
        _ = ArchiveDMGMountBridge.processPendingMountIfNeeded()
        _ = ArchiveDMGMountBridge.processPendingDetachIfNeeded()
        // Zip compress helper runs in the Quick Look / shared extension module; the host
        // reloads pending archive opens via ArchiveEntryOpenBridge above.
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if !ArchiveEntryOpenBridge.isBackgroundOpenHelperMode {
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
}
