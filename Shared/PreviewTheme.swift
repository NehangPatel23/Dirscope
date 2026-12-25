import AppKit

enum PreviewTheme {
    static var backgroundColor: NSColor { listBackground }
    static var secondaryBackground: NSColor { .controlBackgroundColor }
    static var separatorColor: NSColor { hairlineColor }
    static var accentColor: NSColor { brandAccent }

    static var toolbarHeight: CGFloat { 52 }
    static var inspectHeaderHeight: CGFloat { 52 }
    static var contentInset: CGFloat { 16 }
    static var cornerRadius: CGFloat { 10 }

    /// Dirscope teal, used for selection, size bars, and empty-state wells.
    static var brandAccent: NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return dark
                ? NSColor(srgbRed: 0.28, green: 0.80, blue: 0.74, alpha: 1)
                : NSColor(srgbRed: 0.12, green: 0.62, blue: 0.58, alpha: 1)
        }
    }

    static var listBackground: NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return dark
                ? NSColor(srgbRed: 0.13, green: 0.13, blue: 0.14, alpha: 1)
                : NSColor(srgbRed: 0.995, green: 0.995, blue: 0.997, alpha: 1)
        }
    }

    static var chromeBackground: NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return dark
                ? NSColor(srgbRed: 0.16, green: 0.16, blue: 0.17, alpha: 1)
                : NSColor(srgbRed: 0.965, green: 0.968, blue: 0.972, alpha: 1)
        }
    }

    static var inspectBackground: NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return dark
                ? NSColor(srgbRed: 0.115, green: 0.115, blue: 0.125, alpha: 1)
                : NSColor(srgbRed: 0.976, green: 0.978, blue: 0.982, alpha: 1)
        }
    }

    static var hairlineColor: NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return dark
                ? NSColor.white.withAlphaComponent(0.08)
                : NSColor.black.withAlphaComponent(0.08)
        }
    }

    static var rowSelectionFill: NSColor {
        brandAccent.withAlphaComponent(0.24)
    }

    static var rowHoverFill: NSColor {
        NSColor.labelColor.withAlphaComponent(0.05)
    }

    static var iconWellFill: NSColor {
        brandAccent.withAlphaComponent(0.12)
    }

    static var sourceEditorBackground: NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return dark
                ? NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
                : NSColor(srgbRed: 0.975, green: 0.975, blue: 0.98, alpha: 1)
        }
    }

    static var sourceGutterBackground: NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return dark
                ? NSColor(srgbRed: 0.09, green: 0.09, blue: 0.10, alpha: 1)
                : NSColor(srgbRed: 0.94, green: 0.94, blue: 0.95, alpha: 1)
        }
    }

    static var sourceEditorFont: NSFont {
        .monospacedSystemFont(ofSize: 12, weight: .regular)
    }

    /// Horizontal inset per nesting level in the folder tree.
    static var treeIndentPerLevel: CGFloat { 22 }
    static var disclosureColumnWidth: CGFloat { 18 }

    static func treeIndent(for depth: Int) -> CGFloat {
        CGFloat(depth) * treeIndentPerLevel
    }

    static func nestedRowBackground(for depth: Int) -> NSColor {
        guard depth > 0 else { return .clear }
        return NSColor.controlBackgroundColor.withAlphaComponent(0.35 + min(CGFloat(depth) * 0.04, 0.2))
    }

    static func titleFont(size: PreviewTextSize) -> NSFont {
        .systemFont(ofSize: size.pointSize + 2, weight: .semibold)
    }

    static func bodyFont(size: PreviewTextSize) -> NSFont {
        .systemFont(ofSize: size.pointSize, weight: .regular)
    }

    static func folderFont(size: PreviewTextSize) -> NSFont {
        .systemFont(ofSize: size.pointSize, weight: .medium)
    }

    static func captionFont(size: PreviewTextSize) -> NSFont {
        .systemFont(ofSize: max(size.pointSize - 1, 10), weight: .regular)
    }

    static func applyRoundedScrollStyle(_ scrollView: NSScrollView) {
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.contentView.drawsBackground = false
        // Default NSScrollView clipping is off, which lets rows paint into the toolbar after scrolling.
        scrollView.clipsToBounds = true
        scrollView.contentView.clipsToBounds = true
    }

    /// Fills a view with `windowBackgroundColor`, refreshing when light/dark mode changes.
    static func applySurfaceBackground(to view: NSView) {
        applyFill(listBackground, to: view)
    }

    static func refreshSurfaceBackground(on view: NSView) {
        refreshFill(listBackground, on: view)
    }

    static func applyChromeBackground(to view: NSView) {
        applyFill(chromeBackground, to: view)
    }

    static func refreshChromeBackground(on view: NSView) {
        refreshFill(chromeBackground, on: view)
    }

    static func applyInspectBackground(to view: NSView) {
        applyFill(inspectBackground, to: view)
    }

    static func refreshInspectBackground(on view: NSView) {
        refreshFill(inspectBackground, on: view)
    }

    static func applyHairline(_ box: NSBox) {
        box.boxType = .custom
        box.borderWidth = 0
        box.fillColor = hairlineColor
    }

    private static func applyFill(_ color: NSColor, to view: NSView) {
        view.wantsLayer = true
        view.layerContentsRedrawPolicy = .onSetNeedsDisplay
        refreshFill(color, on: view)
    }

    private static func refreshFill(_ color: NSColor, on view: NSView) {
        view.layer?.backgroundColor = color.cgColor
    }
}

enum PreviewLayout {
    /// Default Quick Look panel size — list + preview pane without manual resizing.
    static let defaultWidth: CGFloat = 1240
    static let defaultHeight: CGFloat = 720

    /// Right-hand file preview column (~36% of default width).
    static let previewPaneWidth: CGFloat = 520
    static let minPreviewPaneWidth: CGFloat = 360
    static let minListPaneWidth: CGFloat = 320
    static let maxPreviewPaneFraction: CGFloat = 0.65
    static let dividerHitWidth: CGFloat = 9

    static var defaultPreviewPaneFraction: CGFloat {
        previewPaneWidth / defaultWidth
    }

    static var contentSize: NSSize {
        NSSize(width: defaultWidth, height: defaultHeight)
    }

    static var listPaneWidth: CGFloat {
        defaultWidth - previewPaneWidth - dividerHitWidth
    }

    static func clampedPreviewPaneWidth(_ proposed: CGFloat, panelWidth: CGFloat) -> CGFloat {
        guard panelWidth > 0 else { return previewPaneWidth }
        let maxByFraction = panelWidth * maxPreviewPaneFraction
        let maxByList = panelWidth - minListPaneWidth - dividerHitWidth
        let maxWidth = max(minPreviewPaneWidth, min(maxByFraction, maxByList))
        let minWidth = min(minPreviewPaneWidth, maxWidth)
        return min(max(proposed, minWidth), maxWidth)
    }

    static var footerZoneHeight: CGFloat {
        PreviewFooterView.totalHeight
    }
}
