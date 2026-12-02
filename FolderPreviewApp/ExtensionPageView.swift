import SwiftUI

struct ExtensionPageView: View {
    var body: some View {
        SettingsPage(
            title: "Extension",
            systemImage: "puzzlepiece.extension",
            subtitle: "Turn Dirscope on so Finder can use it."
        ) {
            SettingsGroup {
                SettingsBlock(
                    title: "Go to System Settings",
                    message: "Open General → Login Items & Extensions, then open the Quick Look section (not only Login Items).",
                    systemImage: "1.circle"
                )
                SettingsBlock(
                    title: "Activate Dirscope under Quick Look",
                    message: "Switch on \(AppBranding.extensionDisplayName) in Quick Look. A Login Items toggle alone does not load folder previews.",
                    systemImage: "2.circle",
                    showsDivider: true
                )
                SettingsBlock(
                    title: "Adjust Appearance and Behaviors",
                    message: "Set the default layout, text size, and folder listing rules. They apply the next time Quick Look opens.",
                    systemImage: "3.circle",
                    showsDivider: true
                )
            }

            SettingsActionButton(title: "Open System Settings") {
                ExtensionSettings.openQuickLookExtensions()
            }
            .padding(.top, 18)

            SettingsSectionLabel(title: "After enabling")

            SettingsGroup {
                SettingsBlock(
                    title: "If the old preview is still showing",
                    message: "Close Quick Look, confirm Dirscope is on under Quick Look (not just Login Items), then press Space again. If needed: qlmanage -r && killall Finder.",
                    systemImage: "arrow.clockwise"
                )
                SettingsBlock(
                    title: "Archives and the background helper",
                    message: "Opening a file from inside an archive uses a lightweight Launch Agent installed with the app. Behaviors shows whether that helper is running.",
                    systemImage: "gearshape",
                    showsDivider: true
                )
            }
        }
    }
}
