import AppKit
import CoreGraphics

/// Owns a real search field above the Quick Look preview. Finder keeps keyboard
/// focus in the preview itself, so this Dirscope panel is what actually receives
/// typing after the user clicks search.
final class SearchHUDController: NSObject, NSSearchFieldDelegate {
    static let shared = SearchHUDController()

    private var panel: SearchPanel?
    private var field: ClickableSearchField?
    private var pollTimer: Timer?
    private var observer: UnsafeMutableRawPointer?
    private var mouseMonitor: Any?
    private var hostLaunchRequestedAt: Date?
    private var keepSearchKeyUntil: Date?
    private var idlePollTick = 0
    private var previewWindowID: CGWindowID?
    private var lastWindowScan: Date?
    private var knownPIDs: [String: (pids: Set<Int>, checkedAt: Date)] = [:]

    private static let hostBundleID = "com.folderpreview.app"
    private static let helperBundleID = "com.folderpreview.app.openhelper"
    private static let previewBundleID = "com.folderpreview.app.preview"

    /// Room around the field for the keyboard focus ring.
    private static let focusRingMargin: CGFloat = 5
    private static let hostLaunchRetryInterval: TimeInterval = 5

    func start() {
        if ArchiveEntryOpenBridge.isBackgroundOpenHelperMode {
            launchHostIfNeeded()
            pollTimer?.invalidate()
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.launchHostIfNeeded()
            }
            return
        }

        if observer == nil {
            observer = PreviewSearchKeyBridge.addObserver { [weak self] in
                self?.refresh()
            }
        }
        pollTimer?.invalidate()
        // Check often while the overlay is showing so it leaves with the
        // preview window, and less often while there is nothing to hide.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.idlePollTick += 1
            guard self.panel?.isVisible == true || self.idlePollTick >= 5 else { return }
            self.idlePollTick = 0
            self.refresh()
        }
        installMouseMonitorIfNeeded()
        refresh()
    }

    /// Quick Look can sit above the overlay for event delivery even when the
    /// panel is visible, so a click on search may land in the preview instead.
    /// Catch that click and take keyboard focus before Finder type-ahead runs.
    private func installMouseMonitorIfNeeded() {
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            self?.focusSearchIfClickLandedInField()
        }
    }

    private func focusSearchIfClickLandedInField() {
        guard previewSessionIsLive(),
              let frame = PreviewSearchKeyBridge.searchFieldFrame(),
              frame.contains(NSEvent.mouseLocation),
              previewWindowContains(frame) else { return }
        DispatchQueue.main.async { [weak self] in
            self?.focusSearchField()
        }
    }

    private func launchHostIfNeeded() {
        guard previewSessionIsLive() else { return }
        guard runningPIDs(of: Self.hostBundleID, maxAge: 0).isEmpty else {
            hostLaunchRequestedAt = nil
            return
        }
        // Give a requested launch time to finish, but ask again after that:
        // the app may have been quit since, and search needs it back.
        if let hostLaunchRequestedAt,
           Date().timeIntervalSince(hostLaunchRequestedAt) < Self.hostLaunchRetryInterval {
            return
        }
        guard let hostURL = ArchiveEntryOpenBridge.hostAppURL() else { return }
        hostLaunchRequestedAt = Date()
        // Start hidden so the main Dirscope window does not appear just
        // because someone pressed Space on a folder. The host shows only the
        // search overlay; see revealHostForSearchOverlay().
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: hostURL, configuration: configuration)
    }

    private func refresh() {
        guard previewSessionIsLive(),
              let frame = PreviewSearchKeyBridge.searchFieldFrame(),
              previewWindowContains(frame) else {
            hide()
            return
        }

        // A hidden host app swallows the overlay, so clicks fall through to
        // Quick Look and Finder type-ahead jumps to another file or folder.
        revealHostForSearchOverlay()

        let panel = ensurePanel()
        // The focus ring draws outside the field, so the window needs a margin
        // around it or the ring is clipped at the window edge.
        let panelFrame = frame.insetBy(dx: -Self.focusRingMargin, dy: -Self.focusRingMargin)
        if panel.frame != panelFrame {
            panel.setFrame(panelFrame, display: true)
        }
        if field?.stringValue != PreviewSearchKeyBridge.hostQuery(),
           field?.currentEditor() == nil {
            field?.stringValue = PreviewSearchKeyBridge.hostQuery()
        }
        panel.ignoresMouseEvents = false
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }

        if PreviewSearchKeyBridge.consumeSearchFocusRequest() {
            focusSearchField()
        } else if let keepSearchKeyUntil, Date() < keepSearchKeyUntil, panel.isKeyWindow == false {
            // Finder often reclaims key status right after the search click.
            focusSearchField(extendHold: false)
        }
    }

    /// Hidden apps do not show panels. Unhide without activating so Quick Look
    /// stays open, and keep the main Dirscope window from covering the preview.
    private func revealHostForSearchOverlay() {
        guard NSApp.isHidden else { return }
        // Take the main window off screen first so it does not flash when
        // the app is unhidden.
        for window in NSApp.windows where !(window is SearchPanel) && window.level == .normal {
            window.orderOut(nil)
        }
        NSApp.unhideWithoutActivation()
        for window in NSApp.windows where !(window is SearchPanel) && window.level == .normal {
            window.orderOut(nil)
        }
    }

    private func ensurePanel() -> SearchPanel {
        if let panel { return panel }

        let margin = Self.focusRingMargin
        let fieldSize = NSSize(width: 220, height: 28)
        let panel = SearchPanel(
            contentRect: NSRect(x: 0, y: 0, width: fieldSize.width + margin * 2, height: fieldSize.height + margin * 2),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        // Quick Look and Finder place small chrome windows at level 103.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)) + 3)
        // Clear so the margin around the field shows the preview behind it.
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Panels fade and shrink out by default, which leaves the field
        // visible for a moment after the preview has closed.
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        // Stay with the preview's desktop instead of following the user to
        // every desktop and full-screen app.
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isMovable = false
        panel.ignoresMouseEvents = false
        panel.onMouseDown = { [weak self] in
            self?.focusSearchField()
        }

        let container = NSView(frame: NSRect(origin: .zero, size: panel.frame.size))
        container.autoresizingMask = [.width, .height]
        let field = ClickableSearchField(frame: NSRect(origin: NSPoint(x: margin, y: margin), size: fieldSize))
        field.autoresizingMask = [.width, .height]
        field.placeholderString = "Search names"
        field.font = .systemFont(ofSize: 13)
        field.delegate = self
        field.target = self
        field.action = #selector(searchChanged(_:))
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.focusRingType = .default
        field.onMouseDown = { [weak self] in
            self?.focusSearchField()
        }
        container.addSubview(field)
        panel.contentView = container

        self.panel = panel
        self.field = field
        return panel
    }

    private func focusSearchField(extendHold: Bool = true) {
        revealHostForSearchOverlay()
        guard let panel, let field else { return }
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        if extendHold {
            keepSearchKeyUntil = Date().addingTimeInterval(1.5)
        }
    }

    private func hide() {
        keepSearchKeyUntil = nil
        panel?.orderOut(nil)
    }

    /// Quick Look can tear the extension down without clearing the shared
    /// search state. Hide the overlay as soon as that preview session ends.
    private func previewSessionIsLive() -> Bool {
        guard PreviewSearchKeyBridge.isPreviewActive() else { return false }
        if !runningPIDs(of: Self.previewBundleID, maxAge: 2).isEmpty { return true }
        // The remembered extension process is gone. Look again in case
        // Quick Look has started a new one.
        return !runningPIDs(of: Self.previewBundleID, maxAge: 0.2).isEmpty
    }

    /// Processes of an app that are running now. Asking the system which apps
    /// are running is slow, and the overlay checks many times a second, so the
    /// answer is kept for `maxAge` and only the remembered processes are
    /// re-checked in between.
    private func runningPIDs(of bundleID: String, maxAge: TimeInterval) -> Set<Int> {
        let now = Date()
        if let known = knownPIDs[bundleID], now.timeIntervalSince(known.checkedAt) < maxAge {
            return known.pids.filter { kill(pid_t($0), 0) == 0 }
        }
        let pids = Set(
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .map { Int($0.processIdentifier) }
                .filter { $0 > 0 && kill(pid_t($0), 0) == 0 }
        )
        knownPIDs[bundleID] = (pids, now)
        return pids
    }

    /// The overlay is a separate window that floats above everything, so it
    /// must only show where the preview's own search field is visible: a
    /// Quick Look window is on this desktop around the field, and no other
    /// window is in front of it there. Quick Look keeps the extension alive,
    /// still reporting the old field position, for a while after the preview
    /// closes, so the extension alone cannot be trusted.
    private func previewWindowContains(_ field: CGRect) -> Bool {
        let fieldOnScreen = cocoaRectToCG(field)
        let finder = finderPIDs()

        // Listing every window is costly, so once the preview window is
        // known, only that one window is checked on each pass.
        if let previewWindowID {
            if let window = (CGWindowListCopyWindowInfo([.optionIncludingWindow], previewWindowID) as? [[String: Any]])?.first,
               isPreviewWindow(window, containing: fieldOnScreen, finderPIDs: finder) {
                return !isFieldCovered(fieldOnScreen, inFrontOf: window)
            }
            self.previewWindowID = nil
        }

        let now = Date()
        if let lastWindowScan, now.timeIntervalSince(lastWindowScan) < 0.15 {
            return false
        }
        lastWindowScan = now
        guard let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return true
        }
        for window in windows where isPreviewWindow(window, containing: fieldOnScreen, finderPIDs: finder) {
            if let number = window[kCGWindowNumber as String] as? Int {
                previewWindowID = CGWindowID(number)
            }
            return !isFieldCovered(fieldOnScreen, inFrontOf: window)
        }
        return false
    }

    private func isPreviewWindow(_ window: [String: Any], containing fieldOnScreen: CGRect, finderPIDs: Set<Int>) -> Bool {
        // Windows on another desktop or full-screen space are not on screen.
        guard window[kCGWindowIsOnscreen as String] as? Bool == true else { return false }
        let owner = window[kCGWindowOwnerName as String] as? String ?? ""
        let ownerPID = window[kCGWindowOwnerPID as String] as? Int ?? -1
        let layer = window[kCGWindowLayer as String] as? Int ?? 0
        let rect = windowBounds(window)
        guard rect.width > 400, rect.height > 200 else { return false }
        // Finder's normal windows can sit under the preview. Only the
        // Quick Look panel itself (a floating Finder window) counts.
        // Finder's window owner name is translated in some languages, so
        // match it by process instead of by name.
        let isFinder = owner == "Finder" || finderPIDs.contains(ownerPID)
        let isPreviewOwner = owner == "qlmanage"
            || owner.localizedCaseInsensitiveContains("QuickLook")
            || (isFinder && layer >= 3)
        guard isPreviewOwner else { return false }
        return rect.insetBy(dx: -8, dy: -8).contains(fieldOnScreen.insetBy(dx: -6, dy: -6))
    }

    /// True when another app's window sits in front of the preview window
    /// over the search field, so the overlay would float on top of that app.
    private func isFieldCovered(_ fieldOnScreen: CGRect, inFrontOf previewWindow: [String: Any]) -> Bool {
        guard let number = previewWindow[kCGWindowNumber as String] as? Int,
              let windowsInFront = CGWindowListCopyWindowInfo(
                [.optionOnScreenAboveWindow, .excludeDesktopElements],
                CGWindowID(number)
              ) as? [[String: Any]] else {
            return false
        }
        let previewOwnerPID = previewWindow[kCGWindowOwnerPID as String] as? Int ?? -1
        let ownPIDs = dirscopePIDs()
        for window in windowsInFront {
            // Skip the overlay itself and the pieces Quick Look and the
            // preview draw over their own window.
            let pid = window[kCGWindowOwnerPID as String] as? Int ?? 0
            guard !ownPIDs.contains(pid), pid != previewOwnerPID else { continue }
            let owner = window[kCGWindowOwnerName as String] as? String ?? ""
            guard owner != "Dirscope", !owner.localizedCaseInsensitiveContains("QuickLook") else { continue }
            // Only ordinary app windows count. The menu bar, Dock, and other
            // system layers are often see-through and span the whole screen.
            let layer = window[kCGWindowLayer as String] as? Int ?? 0
            guard layer >= 0, layer < Int(CGWindowLevelForKey(.dockWindow)) else { continue }
            let alpha = window[kCGWindowAlpha as String] as? Double ?? 1
            guard alpha > 0.05 else { continue }
            if windowBounds(window).intersects(fieldOnScreen) {
                return true
            }
        }
        return false
    }

    private func finderPIDs() -> Set<Int> {
        runningPIDs(of: "com.apple.finder", maxAge: 5)
    }

    /// This app, its helper, and its Quick Look extension.
    private func dirscopePIDs() -> Set<Int> {
        var pids: Set<Int> = [Int(ProcessInfo.processInfo.processIdentifier)]
        for bundleID in [Self.hostBundleID, Self.helperBundleID, Self.previewBundleID] {
            pids.formUnion(runningPIDs(of: bundleID, maxAge: 2))
        }
        return pids
    }

    private func windowBounds(_ window: [String: Any]) -> CGRect {
        let bounds = window[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
        return CGRect(
            x: bounds["X"] ?? 0,
            y: bounds["Y"] ?? 0,
            width: bounds["Width"] ?? 0,
            height: bounds["Height"] ?? 0
        )
    }

    private func cocoaRectToCG(_ rect: CGRect) -> CGRect {
        let mainHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? 0
        return CGRect(
            x: rect.origin.x,
            y: mainHeight - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }

    @objc private func searchChanged(_ sender: NSSearchField) {
        PreviewSearchKeyBridge.setHostQuery(sender.stringValue)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField else { return }
        PreviewSearchKeyBridge.setHostQuery(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            field?.stringValue = ""
            PreviewSearchKeyBridge.setHostQuery("")
            panel?.resignKey()
            return true
        }
        return false
    }
}

private final class SearchPanel: NSPanel {
    var onMouseDown: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        super.mouseDown(with: event)
    }
}

private final class ClickableSearchField: NSSearchField {
    var onMouseDown: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        super.mouseDown(with: event)
    }
}
