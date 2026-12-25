import AppKit
import QuickLookUI
import UniformTypeIdentifiers

final class PreviewViewController: NSViewController, QLPreviewingController, QLPreviewPanelDelegate, NSSearchFieldDelegate {
    private let tableView = FolderContentsTableView()
    private let collectionView = FolderContentsCollectionView()
    private let previewPane = FilePreviewPaneView()
    private let paneSeparator = PaneDividerView()
    private var previewPaneWidthConstraint: NSLayoutConstraint?
    private var previewPaneWidth = PreviewLayout.previewPaneWidth
    private var dividerDragStartX: CGFloat = 0
    private var dividerDragStartWidth: CGFloat = 0
    private var isDraggingDivider = false
    private var lastLaidOutPanelWidth: CGFloat = 0
    private let filterBar = PreviewFilterBarView()
    private let filterBarHairline = NSBox()
    private let columnHeader = PreviewDetachedColumnHeaderView()
    private let footerView = PreviewFooterView()
    private let emptyStateView = EmptyStateView()
    private let filterField = PreviewSearchField()
    private let filterModeControl = NSSegmentedControl(labels: ["Name", "Contents"], trackingMode: .selectOne, target: nil, action: nil)
    private let filterKindPopup = NSPopUpButton()
    private let filterTagPopup = NSPopUpButton()
    private let smartViewsPopup = NSPopUpButton()
    private var smartFilter: PreviewSmartFilter = .all
    private var tagFilter: String = ""
    private let duplicateFinder = DuplicateFinder()
    private var smartViewsDarwinObserver: UnsafeMutableRawPointer?
    private var isShowingDuplicateResults = false
    private var duplicateResultsStatus: String?
    private var folderSizeListingGeneration = 0
    private var tableScrollView: NSScrollView!
    private var listTopConstraint: NSLayoutConstraint?
    private var collectionTopConstraint: NSLayoutConstraint?
    private var currentURL: URL?
    private var securityScopedURL: URL?
    private var isArchive = false
    private var rootItems: [FileItem] = []
    private var selectedItem: FileItem?
    private var selectedItems: [FileItem] = []
    private let gitStatusIndex = GitStatusIndex()
    private let contentSearchRunner = ContentSearchRunner()
    private var isShowingContentSearchResults = false
    private var settingsDarwinObserver: UnsafeMutableRawPointer?
    private var isApplyingSettingsChange = false
    private var archiveDoubleClickMonitor: Any?
    private var keyMonitor: Any?
    private var searchKeyObserver: UnsafeMutableRawPointer?
    private var searchKeyHeartbeat: Timer?
    private var lastHandledArrow: (time: TimeInterval, keyCode: UInt16)?
    private var listingGeneration = 0
    private var dimensionBackfillGeneration = 0
    private var dmgSourceURL: URL?
    private var dmgMountPath: String?
    private var dmgMountObserver: UnsafeMutableRawPointer?
    private var pendingDMGMountURL: URL?
    private var filterDebounceWorkItem: DispatchWorkItem?
    private var folderWatcher: FolderWatcher?
    private var isWatchReloading = false
    private var contentSearchStatus: String?

    override var nibName: NSNib.Name? { nil }

    override var preferredContentSize: NSSize {
        get { PreviewLayout.contentSize }
        set { super.preferredContentSize = newValue }
    }

    override func loadView() {
        let rootView = PreviewRootView(frame: NSRect(origin: .zero, size: PreviewLayout.contentSize))
        view = rootView
        preferredContentSize = PreviewLayout.contentSize
        PreviewSettings.registerDefaults()
        setupUI()
        rootView.onEffectiveAppearanceChanged = { [weak self] in
            guard let self else { return }
            PreviewTheme.refreshSurfaceBackground(on: self.view)
            PreviewTheme.refreshChromeBackground(on: self.filterBar)
            self.filterBar.needsDisplay = true
            self.columnHeader.needsDisplay = true
            PreviewTheme.applyHairline(self.filterBarHairline)
            self.paneSeparator.needsDisplay = true
            self.previewPane.refreshAppearance()
            self.footerView.refreshAppearance()
        }
        rootView.onKeyDown = { [weak self] event in
            self?.handleNavigationKey(event) ?? false
        }
        rootView.onMoveToWindow = { [weak self] in
            self?.installKeyMonitor()
            self?.focusFileList()
        }
        installKeyMonitor()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sharedSettingsDidChange),
            name: .previewSettingsDidChange,
            object: nil
        )

        settingsDarwinObserver = SharedPreferencesStore.addDarwinObserver { [weak self] in
            self?.sharedSettingsDidChange()
        }

        searchKeyObserver = PreviewSearchKeyBridge.addObserver { [weak self] in
            self?.applyForwardedSearchKeys()
            self?.applyHostSearchQuery()
        }

        dmgMountObserver = ArchiveDMGMountBridge.addResultObserver { [weak self] in
            self?.handleDMGMountResult()
        }

        smartViewsDarwinObserver = SmartViewsStore.addDarwinObserver { [weak self] in
            self?.reloadSmartViewsPopup()
        }
        reloadSmartViewsPopup()
    }

    func preparePreviewOfFile(at url: URL) async throws {
        contentSearchRunner.cancel()
        duplicateFinder.cancel()
        FolderSizeRollup.shared.cancelAll()
        folderWatcher?.stop()
        folderWatcher = nil
        isWatchReloading = false
        contentSearchStatus = nil
        folderSizeListingGeneration += 1
        isShowingDuplicateResults = false
        duplicateResultsStatus = nil
        dimensionBackfillGeneration += 1
        securityScopedURL?.stopAccessingSecurityScopedResource()
        securityScopedURL = nil
        if url.startAccessingSecurityScopedResource() {
            securityScopedURL = url
        }

        let previewURL = PreviewSettings.followSymlinks ? url.resolvingSymlinksInPath() : url
        let archive = ArchiveContentLoader.isArchive(url)
        listingGeneration += 1
        let generation = listingGeneration

        let sorted = await Self.loadListing(of: previewURL, archive: archive)
        await MainActor.run {
            self.applyLoadedListing(url: previewURL, archive: archive, items: sorted, generation: generation)
        }
    }

    @MainActor
    private func applyLoadedListing(url: URL, archive: Bool, items: [FileItem], generation: Int) {
        guard generation == listingGeneration else { return }

        currentURL = url
        isArchive = archive
        PreviewSettings.reloadFromDisk()

        if items.isEmpty, archive {
            if ArchiveContentLoader.listingNeedsPassword(for: url) {
                rootItems = []
                clearNameFilter()
                tableView.setRootItems([])
                collectionView.items = []
                showPreview(nil)
                emptyStateView.configure(
                    title: "Password required",
                    message: "Enter the password to list this archive."
                )
                updateVisibleContent(itemsEmpty: true)
                requestArchivePassword(for: url)
                return
            }
            if ArchiveContentLoader.listingIsUnsupportedDMG(for: url) {
                if let mountPath = ArchiveDMGMountBridge.mountPath(for: url) {
                    applyMountedDMGContents(dmgURL: url, mountPath: mountPath)
                    return
                }
                presentUnsupportedDMGState(for: url)
                return
            }
        }

        rootItems = items
        resetFiltersForNewPreview()
        updateContentSearchAvailability()
        applySettings(reloadColumns: false)
        tableView.setRootItems(items)
        collectionView.items = items
        selectedItems = []
        showPreview(nil)
        refreshTagFilterPopup(from: items)
        refreshFooter()
        let isTrash = Self.isTrashURL(url)
        emptyStateView.configure(
            title: isTrash ? "Trash is empty" : "No items here",
            message: isTrash ? "Items you delete in Finder appear here." : nil
        )
        updateVisibleContent(itemsEmpty: items.isEmpty)
        applyPreferredPanelSize()
        syncTableScrollerInsets()
        syncTableDocumentFrame()
        updateArchiveDoubleClickGuard()
        updateArchivePanelControl()
        RecentPreviewBridge.record(url: url)
        refreshGitStatus(for: url)
        focusFileList()
        scheduleDimensionBackfillIfNeeded(items: items, listingGeneration: generation)
        scheduleFolderSizeRollupIfNeeded(items: items, listingGeneration: generation)
        startFolderWatcherIfNeeded(for: url, archive: archive)
        beginSearchKeyForwarding()
        publishSearchFieldFrame()
    }

    private static func isTrashURL(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let trash = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash", isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL.path
        return path == trash
    }

    private func startFolderWatcherIfNeeded(for url: URL, archive: Bool) {
        folderWatcher?.stop()
        folderWatcher = nil
        guard !archive, url.hasDirectoryPath else { return }
        let watcher = FolderWatcher()
        watcher.start(url: url) { [weak self] in
            self?.handleFolderWatchEvent()
        }
        folderWatcher = watcher
    }

    private func handleFolderWatchEvent() {
        guard let currentURL, !isArchive, !isWatchReloading else { return }
        isWatchReloading = true
        refreshFooter()
        listingGeneration += 1
        let generation = listingGeneration
        let url = currentURL
        let selectedIDs = Set(selectedItems.map(\.id))
        Task {
            let sorted = await Self.loadListing(of: url, archive: false)
            await MainActor.run {
                guard generation == self.listingGeneration else { return }
                self.isWatchReloading = false
                self.rootItems = sorted
                if self.filterModeControl.selectedSegment == 1 {
                    self.applyActiveFilterQuery()
                } else {
                    self.tableView.setRootItems(sorted)
                    self.collectionView.items = sorted
                    self.tableView.setNameFilter(self.currentFilterQuery())
                    self.collectionView.setNameFilter(self.currentFilterQuery())
                    self.applySmartFilterToViews()
                }
                self.refreshTagFilterPopup(from: sorted)
                if !selectedIDs.isEmpty {
                    let restored = sorted.filter { selectedIDs.contains($0.id) }
                    if let first = restored.first {
                        self.selectedItems = restored
                        self.tableView.selectFileItem(first)
                    }
                }
                self.refreshFooter()
                self.scheduleDimensionBackfillIfNeeded(items: sorted, listingGeneration: generation)
                self.scheduleFolderSizeRollupIfNeeded(items: sorted, listingGeneration: generation)
            }
        }
    }

    private func scheduleDimensionBackfillIfNeeded(items: [FileItem], listingGeneration: Int) {
        guard PreviewSettings.isColumnVisible(.dimensions) else { return }
        guard items.contains(where: { !$0.isDirectory && $0.pixelWidth == nil }) else { return }

        dimensionBackfillGeneration += 1
        let backfillGeneration = dimensionBackfillGeneration

        Task.detached(priority: .utility) {
            let updated = await UtilityWorkLimiter.shared.perform {
                FolderContentLoader.itemsWithImageDimensions(items)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                guard backfillGeneration == self.dimensionBackfillGeneration,
                      listingGeneration == self.listingGeneration else { return }
                guard self.filterModeControl.selectedSegment == 0,
                      !self.isShowingContentSearchResults else { return }

                self.rootItems = updated
                self.tableView.replaceRootItems(updated)
                self.collectionView.replaceRootListing(updated)
            }
        }
    }

    private func refreshGitStatus(for url: URL) {
        gitStatusIndex.refresh(previewRoot: url, isArchivePreview: isArchive) { [weak self] in
            guard let self else { return }
            self.tableView.reloadGitBadges()
            self.collectionView.reloadGitBadges()
        }
    }

    private func requestArchivePassword(for url: URL) {
        ArchivePasswordPrompt.requestPassword(for: url, in: view) { [weak self] password in
            guard let self, let password, !password.isEmpty else { return }
            ArchivePasswordSession.setPassword(password, for: url)
            ArchiveContentLoader.invalidateListingCache(for: url)
            self.reloadListing(for: url, archive: true)
        }
    }

    private func reloadListing(for url: URL, archive: Bool) {
        listingGeneration += 1
        let generation = listingGeneration
        Task {
            let sorted = await Self.loadListing(of: url, archive: archive)
            await MainActor.run {
                self.applyLoadedListing(url: url, archive: archive, items: sorted, generation: generation)
            }
        }
    }

    private static func loadListing(of url: URL, archive: Bool) async -> [FileItem] {
        await Task.detached(priority: .userInitiated) {
            if archive {
                return ArchiveContentLoader.loadContents(of: url)
            }
            return FolderContentLoader.loadContents(of: url)
        }.value
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateArchivePanelControl()
        installKeyMonitor()
        focusFileList()
        beginSearchKeyForwarding()
        publishSearchFieldFrame()
        observePreviewWindowClose()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        endSearchKeyForwarding()
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        if panel.delegate as AnyObject? === self {
            panel.delegate = nil
        }
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        if isArchive,
           (event.type == .leftMouseDown || event.type == .leftMouseUp),
           event.clickCount >= 2 {
            handleArchiveDoubleClick(at: event.locationInWindow)
            return true
        }

        if isArchive, event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76 {
            openSelectedArchiveEntry()
            return true
        }

        if event.type == .keyDown, handleNavigationKey(event) {
            return true
        }

        return false
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            guard event.type == .keyDown else { return event }
            let dropped = event.window != nil && event.window !== self.view.window && self.view.window != nil
            if dropped { return event }
            return self.handleNavigationKey(event) ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    /// Vertical list movement, j/k, expand/collapse, and icon left/right.
    private func handleNavigationKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if flags.contains(.command), event.charactersIgnoringModifiers == "f" {
            view.window?.makeFirstResponder(filterField)
            return true
        }

        if flags.contains(.command) || flags.contains(.option) || flags.contains(.control) {
            return false
        }
        let shiftHeld = flags.contains(.shift)
        if previewPane.isHandlingMediaInteraction(for: view.window?.firstResponder) {
            return false
        }
        if view.window?.firstResponder is NSSlider
            || view.window?.firstResponder is NSSegmentedControl
            || view.window?.firstResponder is NSPopUpButton {
            return false
        }

        if captureSearchTyping(event) {
            return true
        }

        if isEditingFilterField() {
            return false
        }
        if let textView = view.window?.firstResponder as? NSTextView, textView.isEditable {
            return false
        }

        let keyCode = event.keyCode
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if lastHandledArrow?.time == event.timestamp, lastHandledArrow?.keyCode == keyCode {
            return true
        }

        let inIcons = tableScrollView.isHidden

        if chars == "[" || chars == "]" {
            if stepImageGallery(forward: chars == "]") {
                lastHandledArrow = (event.timestamp, keyCode)
                return true
            }
            return false
        }

        // j / k
        if chars == "j" || chars == "k" {
            lastHandledArrow = (event.timestamp, keyCode)
            let delta = chars == "j" ? 1 : -1
            if inIcons {
                collectionView.moveSelection(vertically: delta)
                view.window?.makeFirstResponder(collectionView.keyboardView)
            } else {
                tableView.moveSelection(vertically: delta, extending: shiftHeld)
                view.window?.makeFirstResponder(tableView)
            }
            return true
        }

        // Space or → expand; ← collapse (list) / pop drill (icons)
        if keyCode == 49 || keyCode == 124 || keyCode == 123 {
            lastHandledArrow = (event.timestamp, keyCode)
            if inIcons {
                if keyCode == 123 {
                    _ = collectionView.popDrill()
                    return true
                }
                if keyCode == 124 || keyCode == 49 {
                    if let item = collectionView.selectedItem, item.isContainer {
                        collectionView.openSelectedItem()
                        return true
                    }
                    if keyCode == 124 {
                        collectionView.moveSelection(horizontally: 1)
                        return true
                    }
                }
                return false
            }

            let row = tableView.selectedRow
            guard row >= 0, let item = tableView.selectedItem, item.isContainer else {
                if keyCode == 123 || keyCode == 124 {
                    // left/right without container: ignore
                    return keyCode == 123 || keyCode == 124
                }
                return false
            }
            let expanded = tableView.isExpanded(atRow: row)
            if keyCode == 123 {
                if expanded { tableView.toggleExpansion(atRow: row) }
                return true
            }
            if keyCode == 124 {
                if !expanded { tableView.toggleExpansion(atRow: row) }
                return true
            }
            // Space toggles
            tableView.toggleExpansion(atRow: row)
            return true
        }

        // Icon mode left/right as cell steps when not expanding
        if inIcons, keyCode == 123 || keyCode == 124 {
            lastHandledArrow = (event.timestamp, keyCode)
            collectionView.moveSelection(horizontally: keyCode == 124 ? 1 : -1)
            view.window?.makeFirstResponder(collectionView.keyboardView)
            return true
        }

        let delta: Int
        switch keyCode {
        case 126: delta = -1
        case 125: delta = 1
        default: return false
        }

        lastHandledArrow = (event.timestamp, keyCode)

        if inIcons {
            collectionView.moveSelection(vertically: delta)
            view.window?.makeFirstResponder(collectionView.keyboardView)
        } else {
            tableView.moveSelection(vertically: delta, extending: shiftHeld)
            view.window?.makeFirstResponder(tableView)
        }
        return true
    }

    /// Letter keys go into the search field. List type-ahead was selecting the
    /// first matching Desktop/folder item and previewing it instead of searching.
    private func captureSearchTyping(_ event: NSEvent) -> Bool {
        if event.keyCode == 53, !filterField.displayedQuery.isEmpty {
            filterField.stringValue = ""
            filterField.refreshQueryDisplay()
            PreviewSearchKeyBridge.setHostQuery("")
            lastHostQueryGeneration = PreviewSearchKeyBridge.hostQueryGeneration()
            applyActiveFilterQuery()
            focusFileList()
            return true
        }
        guard shouldCaptureSearchKey(event) else { return false }
        applySearchKey(event)
        return true
    }

    private func shouldCaptureSearchKey(_ event: NSEvent) -> Bool {
        if [36, 48, 53, 76, 115, 116, 117, 119, 121, 123, 124, 125, 126].contains(event.keyCode) {
            return false
        }
        if event.keyCode == 51 {
            return !filterField.displayedQuery.isEmpty || isEditingFilterField()
        }
        guard let characters = event.characters, characters.count == 1,
              let scalar = characters.unicodeScalars.first else { return false }
        if CharacterSet.controlCharacters.contains(scalar) { return false }
        if scalar.value >= 0xF700 && scalar.value <= 0xF8FF { return false }
        if characters == " " {
            return isEditingFilterField() || !filterField.displayedQuery.isEmpty
        }
        if characters == "[" || characters == "]" {
            return isEditingFilterField() || !filterField.displayedQuery.isEmpty
        }
        return true
    }

    private func applySearchKey(_ event: NSEvent) {
        var query = filterField.displayedQuery
        if event.keyCode == 51 {
            if !query.isEmpty { query.removeLast() }
        } else if let characters = event.characters, !characters.isEmpty {
            query += characters
        }
        view.window?.makeFirstResponder(filterField)
        filterField.stringValue = query
        if let editor = filterField.currentEditor() {
            editor.string = query
            if let textView = editor as? NSTextView {
                let end = (query as NSString).length
                textView.setSelectedRange(NSRange(location: end, length: 0))
            }
        }
        filterField.refreshQueryDisplay()
        PreviewSearchKeyBridge.heartbeat(hasQuery: !query.isEmpty)
        filterFieldChanged()
    }

    private func beginSearchKeyForwarding() {
        PreviewSearchKeyBridge.setPreviewActive(true, hasQuery: !currentFilterQuery().isEmpty)
        searchKeyHeartbeat?.invalidate()
        searchKeyHeartbeat = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard self.view.window?.isVisible == true else {
                self.endSearchKeyForwarding()
                return
            }
            PreviewSearchKeyBridge.heartbeat(hasQuery: !self.currentFilterQuery().isEmpty)
            self.publishSearchFieldFrame()
            self.applyHostSearchQuery()
        }
        applyForwardedSearchKeys()
        applyHostSearchQuery()
    }

    private func observePreviewWindowClose() {
        guard let window = view.window else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(previewWindowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: window
        )
    }

    @objc private func previewWindowWillClose(_ notification: Notification) {
        endSearchKeyForwarding()
    }

    private func endSearchKeyForwarding() {
        searchKeyHeartbeat?.invalidate()
        searchKeyHeartbeat = nil
        PreviewSearchKeyBridge.publishSearchFieldFrame(nil)
        PreviewSearchKeyBridge.setPreviewActive(false, hasQuery: false)
    }

    private var lastHostQueryGeneration = -1
    private var isApplyingHostQuery = false

    private func applyHostSearchQuery() {
        let generation = PreviewSearchKeyBridge.hostQueryGeneration()
        guard generation != lastHostQueryGeneration else { return }
        lastHostQueryGeneration = generation
        let query = PreviewSearchKeyBridge.hostQuery()
        // Ending editing can send the field's action with its old text. That
        // must not be shared back as if it had just been typed here.
        isApplyingHostQuery = true
        defer { isApplyingHostQuery = false }
        if filterField.currentEditor() != nil {
            view.window?.makeFirstResponder(nil)
        }
        filterField.stringValue = query
        filterField.refreshQueryDisplay()
        PreviewSearchKeyBridge.heartbeat(hasQuery: !query.isEmpty)
        applyActiveFilterQuery()
    }

    /// The Quick Look field cannot own typing, so the host search field is the
    /// source of truth while a preview is open.
    private func currentFilterQuery() -> String {
        if PreviewSearchKeyBridge.isPreviewActive() {
            return PreviewSearchKeyBridge.hostQuery()
        }
        return filterField.displayedQuery
    }

    private func publishSearchFieldFrame() {
        guard let window = filterField.window, filterField.bounds.width > 8 else {
            PreviewSearchKeyBridge.publishSearchFieldFrame(nil)
            return
        }
        let rectInWindow = filterField.convert(filterField.bounds, to: nil)
        PreviewSearchKeyBridge.publishSearchFieldFrame(window.convertToScreen(rectInWindow))
    }

    private func applyForwardedSearchKeys() {
        for event in PreviewSearchKeyBridge.dequeueAll() {
            applyForwardedSearchKey(event)
        }
    }

    private func applyForwardedSearchKey(_ event: PreviewSearchKeyBridge.KeyEvent) {
        if event.keyCode == 53 {
            filterField.stringValue = ""
            filterField.refreshQueryDisplay()
            applyActiveFilterQuery()
            PreviewSearchKeyBridge.heartbeat(hasQuery: false)
            return
        }

        var query = filterField.displayedQuery
        if event.keyCode == 51 {
            if !query.isEmpty { query.removeLast() }
        } else if !event.characters.isEmpty {
            query += event.characters
        } else {
            return
        }
        filterField.stringValue = query
        filterField.refreshQueryDisplay()
        PreviewSearchKeyBridge.heartbeat(hasQuery: !query.isEmpty)
        filterFieldChanged()
    }

    private func focusFileList() {
        guard view.window != nil else { return }
        let target: NSView = tableScrollView.isHidden ? collectionView.keyboardView : tableView
        view.window?.makeFirstResponder(target)
    }

    private func applyPreferredPanelSize() {
        preferredContentSize = PreviewLayout.contentSize
        view.setFrameSize(PreviewLayout.contentSize)
        if let window = view.window {
            window.setContentSize(PreviewLayout.contentSize)
        }
        applyStoredPreviewPaneWidth()
    }

    private func applyStoredPreviewPaneWidth() {
        let panelWidth = view.bounds.width
        guard panelWidth > 0 else { return }
        let proposed = CGFloat(PreviewSettings.previewPaneFraction) * panelWidth
        setPreviewPaneWidth(proposed, persist: false)
    }

    private func setPreviewPaneWidth(_ proposed: CGFloat, persist: Bool) {
        let panelWidth = max(view.bounds.width, PreviewLayout.defaultWidth)
        let clamped = PreviewLayout.clampedPreviewPaneWidth(proposed, panelWidth: panelWidth)
        previewPaneWidth = clamped
        if previewPaneWidthConstraint?.constant != clamped {
            previewPaneWidthConstraint?.constant = clamped
            view.layoutSubtreeIfNeeded()
            syncTableScrollerInsets()
            syncTableDocumentFrame()
        }
        if persist {
            persistPreviewPaneWidth()
        }
    }

    private func persistPreviewPaneWidth() {
        let panelWidth = view.bounds.width
        guard panelWidth > 0 else { return }
        PreviewSettings.previewPaneFraction = Double(previewPaneWidth / panelWidth)
    }

    private func setupUI() {
        PreviewTheme.applySurfaceBackground(to: view)

        tableScrollView = NSScrollView()
        tableScrollView.translatesAutoresizingMaskIntoConstraints = false
        PreviewTheme.applyRoundedScrollStyle(tableScrollView)
        tableScrollView.hasVerticalScroller = true
        tableScrollView.hasHorizontalScroller = false
        tableScrollView.autohidesScrollers = true
        tableScrollView.scrollerStyle = .overlay
        tableScrollView.documentView = tableView
        tableView.frame = NSRect(
            x: 0,
            y: 0,
            width: PreviewLayout.listPaneWidth,
            height: PreviewLayout.defaultHeight - PreviewTheme.toolbarHeight - PreviewFooterView.totalHeight
        )

        collectionView.translatesAutoresizingMaskIntoConstraints = false

        paneSeparator.translatesAutoresizingMaskIntoConstraints = false
        paneSeparator.onDragBegan = { [weak self] windowX in
            guard let self else { return }
            self.isDraggingDivider = true
            self.dividerDragStartX = windowX
            self.dividerDragStartWidth = self.previewPaneWidth
        }
        paneSeparator.onDragMoved = { [weak self] windowX in
            guard let self else { return }
            let delta = self.dividerDragStartX - windowX
            self.setPreviewPaneWidth(self.dividerDragStartWidth + delta, persist: false)
        }
        paneSeparator.onDragEnded = { [weak self] in
            guard let self else { return }
            self.isDraggingDivider = false
            self.persistPreviewPaneWidth()
        }

        filterBar.translatesAutoresizingMaskIntoConstraints = false
        PreviewTheme.applyChromeBackground(to: filterBar)

        filterBarHairline.translatesAutoresizingMaskIntoConstraints = false
        PreviewTheme.applyHairline(filterBarHairline)

        previewPane.translatesAutoresizingMaskIntoConstraints = false
        footerView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false

        filterField.translatesAutoresizingMaskIntoConstraints = false
        filterField.placeholderString = "Search names"
        filterField.toolTip = "Search names, or switch to Contents to search inside files"
        filterField.sendsSearchStringImmediately = true
        filterField.sendsWholeSearchString = false
        filterField.target = self
        filterField.action = #selector(filterFieldChanged)
        filterField.delegate = self
        filterField.font = .systemFont(ofSize: 13)
        filterField.controlSize = .regular
        filterField.focusRingType = .default

        filterModeControl.translatesAutoresizingMaskIntoConstraints = false
        filterModeControl.segmentCount = 2
        filterModeControl.setLabel("Name", forSegment: 0)
        filterModeControl.setLabel("Contents", forSegment: 1)
        filterModeControl.selectedSegment = 0
        filterModeControl.segmentStyle = .rounded
        filterModeControl.controlSize = .regular
        filterModeControl.target = self
        filterModeControl.action = #selector(filterModeChanged)
        filterModeControl.setToolTip("Filter by file name", forSegment: 0)
        filterModeControl.setToolTip("Search inside file contents", forSegment: 1)

        filterKindPopup.translatesAutoresizingMaskIntoConstraints = false
        filterKindPopup.controlSize = .regular
        filterKindPopup.font = .systemFont(ofSize: 12)
        filterKindPopup.target = self
        filterKindPopup.action = #selector(filterKindChanged)
        filterKindPopup.toolTip = "Filter by kind"
        for filter in PreviewSmartFilter.allCases {
            filterKindPopup.addItem(withTitle: filter.title)
            filterKindPopup.lastItem?.representedObject = filter.rawValue
        }
        filterKindPopup.selectItem(at: 0)

        filterTagPopup.translatesAutoresizingMaskIntoConstraints = false
        filterTagPopup.controlSize = .regular
        filterTagPopup.font = .systemFont(ofSize: 12)
        filterTagPopup.target = self
        filterTagPopup.action = #selector(filterTagChanged)
        filterTagPopup.toolTip = "Filter by Finder tag"
        rebuildTagFilterPopup(tags: [])

        smartViewsPopup.translatesAutoresizingMaskIntoConstraints = false
        smartViewsPopup.controlSize = .regular
        smartViewsPopup.font = .systemFont(ofSize: 12)
        smartViewsPopup.target = self
        smartViewsPopup.action = #selector(smartViewSelected)
        smartViewsPopup.toolTip = "Apply a saved view"
        smartViewsPopup.addItem(withTitle: "Views")
        smartViewsPopup.lastItem?.representedObject = nil

        configureFilterBarAccessibility()

        footerView.onViewModeChanged = { [weak self] mode in
            self?.switchViewMode(mode)
        }
        footerView.onIconZoomChanged = { [weak self] value in
            self?.collectionView.applyZoom(value)
            self?.tableView.applyZoom(value)
        }
        footerView.onOpenRequested = { [weak self] in
            self?.openSelectedArchiveEntry()
        }
        footerView.onCancelInFlightWork = { [weak self] in
            self?.cancelInFlightWork()
        }
        footerView.onMoveSelection = { [weak self] delta in
            guard let self else { return }
            if self.tableScrollView.isHidden {
                self.collectionView.moveSelection(vertically: delta)
            } else {
                self.tableView.moveSelection(vertically: delta)
            }
        }
        footerView.onActionsMenuRequested = { [weak self] in
            self?.makeSelectionActionsMenu()
        }
        footerView.onPathSegmentActivated = { [weak self] index in
            self?.handlePathSegmentActivated(index: index)
        }

        tableView.onSearchTyping = { [weak self] event in
            self?.handleNavigationKey(event) ?? false
        }
        collectionView.onSearchTyping = { [weak self] event in
            self?.handleNavigationKey(event) ?? false
        }
        tableView.onSortColumn = { [weak self] column in
            self?.handleSort(column)
        }
        tableView.onColumnLayoutChanged = { [weak self] in
            self?.columnHeader.reloadFromTable()
        }
        columnHeader.tableView = tableView
        columnHeader.columnMenuProvider = { [weak self] in self?.tableView.columnMenu() }
        columnHeader.onSortColumn = { [weak self] column in
            self?.handleSort(column)
        }
        tableView.onRowCountChanged = { [weak self] _ in
            self?.refreshFooter()
            self?.syncTableScrollerInsets()
            self?.syncTableDocumentFrame()
        }
        tableView.onItemsSelected = { [weak self] items in
            guard let self else { return }
            self.selectedItems = items
            if items.isEmpty {
                self.showPreview(nil)
            } else {
                self.updatePreviewForCurrentSelection()
            }
        }
        tableView.gitStatusProvider = { [weak self] item in
            self?.gitStatusIndex.status(for: item)
        }
        tableView.onRootItemsUpdated = { [weak self] items in
            self?.rootItems = items
            self?.collectionView.items = items
            self?.refreshFooter()
        }
        tableView.onArchivePasswordNeeded = { [weak self] url in
            self?.requestArchivePassword(for: url)
        }
        tableView.contextMenuTarget = self
        tableView.contextExtractAction = #selector(actionExtract)
        tableView.contextCopySHA256Action = #selector(actionCopySHA256)
        tableView.contextCompressZipAction = #selector(actionCompressZip)
        tableView.setListingGenerationProvider { [weak self] in self?.listingGeneration ?? 0 }
        tableView.onFolderExpanded = { [weak self] item in
            self?.scheduleFolderSizeRollup(for: item)
        }

        previewPane.onArchivePasswordNeeded = { [weak self] url in
            self?.requestArchivePassword(for: url)
        }

        collectionView.onItemsSelected = { [weak self] items in
            guard let self else { return }
            self.selectedItems = items
            if items.isEmpty {
                self.showPreview(nil)
            } else {
                self.updatePreviewForCurrentSelection()
            }
        }
        collectionView.gitStatusProvider = { [weak self] item in
            self?.gitStatusIndex.status(for: item)
        }
        collectionView.onDrillStackChanged = { [weak self] in
            self?.refreshFooter()
        }
        collectionView.contextMenuTarget = self
        collectionView.contextExtractAction = #selector(actionExtract)
        collectionView.contextCopySHA256Action = #selector(actionCopySHA256)
        collectionView.contextCompressZipAction = #selector(actionCompressZip)

        view.addSubview(filterBar)
        filterBar.addSubview(filterModeControl)
        filterBar.addSubview(filterKindPopup)
        filterBar.addSubview(filterTagPopup)
        filterBar.addSubview(smartViewsPopup)
        filterBar.addSubview(filterField)
        view.addSubview(filterBarHairline)
        columnHeader.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(columnHeader)
        view.addSubview(tableScrollView)
        view.addSubview(collectionView)
        view.addSubview(paneSeparator)
        view.addSubview(previewPane)
        view.addSubview(paneSeparator, positioned: .above, relativeTo: previewPane)
        view.addSubview(footerView)
        view.addSubview(emptyStateView)
        // Keep chrome above the list so scrolled rows cannot paint through the toolbar.
        view.addSubview(filterBar, positioned: .above, relativeTo: nil)
        view.addSubview(filterBarHairline, positioned: .above, relativeTo: filterBar)
        view.addSubview(columnHeader, positioned: .above, relativeTo: tableScrollView)
        view.addSubview(footerView, positioned: .above, relativeTo: nil)
        view.addSubview(paneSeparator, positioned: .above, relativeTo: previewPane)

        let listTop = tableScrollView.topAnchor.constraint(equalTo: columnHeader.bottomAnchor)
        let collectionTop = collectionView.topAnchor.constraint(equalTo: filterBarHairline.bottomAnchor)
        listTopConstraint = listTop
        collectionTopConstraint = collectionTop

        NSLayoutConstraint.activate([
            filterBar.topAnchor.constraint(equalTo: view.topAnchor),
            filterBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            filterBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            filterBar.heightAnchor.constraint(equalToConstant: PreviewTheme.toolbarHeight),

            filterModeControl.centerYAnchor.constraint(equalTo: filterBar.centerYAnchor),
            filterModeControl.leadingAnchor.constraint(equalTo: filterBar.leadingAnchor, constant: 16),
            filterModeControl.widthAnchor.constraint(equalToConstant: 148),

            filterKindPopup.centerYAnchor.constraint(equalTo: filterBar.centerYAnchor),
            filterKindPopup.leadingAnchor.constraint(equalTo: filterModeControl.trailingAnchor, constant: 8),
            filterKindPopup.widthAnchor.constraint(equalToConstant: 124),

            filterTagPopup.centerYAnchor.constraint(equalTo: filterBar.centerYAnchor),
            filterTagPopup.leadingAnchor.constraint(equalTo: filterKindPopup.trailingAnchor, constant: 6),
            filterTagPopup.widthAnchor.constraint(equalToConstant: 100),

            smartViewsPopup.centerYAnchor.constraint(equalTo: filterBar.centerYAnchor),
            smartViewsPopup.leadingAnchor.constraint(equalTo: filterTagPopup.trailingAnchor, constant: 6),
            smartViewsPopup.widthAnchor.constraint(equalToConstant: 96),

            filterField.centerYAnchor.constraint(equalTo: filterBar.centerYAnchor),
            filterField.leadingAnchor.constraint(equalTo: smartViewsPopup.trailingAnchor, constant: 10),
            filterField.trailingAnchor.constraint(equalTo: filterBar.trailingAnchor, constant: -16),
            filterField.heightAnchor.constraint(equalToConstant: 28),
            filterField.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),

            filterBarHairline.topAnchor.constraint(equalTo: filterBar.bottomAnchor),
            filterBarHairline.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            filterBarHairline.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            filterBarHairline.heightAnchor.constraint(equalToConstant: 1),

            columnHeader.topAnchor.constraint(equalTo: filterBarHairline.bottomAnchor),
            columnHeader.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            columnHeader.trailingAnchor.constraint(equalTo: paneSeparator.leadingAnchor),
            columnHeader.heightAnchor.constraint(equalToConstant: 28),

            listTop,
            tableScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableScrollView.trailingAnchor.constraint(equalTo: paneSeparator.leadingAnchor),
            tableScrollView.bottomAnchor.constraint(equalTo: footerView.topAnchor),

            collectionTop,
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: paneSeparator.leadingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: footerView.topAnchor),

            paneSeparator.topAnchor.constraint(equalTo: filterBarHairline.bottomAnchor),
            paneSeparator.bottomAnchor.constraint(equalTo: footerView.topAnchor),
            paneSeparator.widthAnchor.constraint(equalToConstant: PreviewLayout.dividerHitWidth),

            previewPane.topAnchor.constraint(equalTo: filterBarHairline.bottomAnchor),
            previewPane.leadingAnchor.constraint(equalTo: paneSeparator.trailingAnchor),
            previewPane.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            previewPane.bottomAnchor.constraint(equalTo: footerView.topAnchor),

            footerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            footerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footerView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -PreviewFooterView.bottomInset),

            emptyStateView.centerXAnchor.constraint(equalTo: tableScrollView.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: tableScrollView.centerYAnchor)
        ])

        let widthConstraint = previewPane.widthAnchor.constraint(equalToConstant: PreviewLayout.previewPaneWidth)
        widthConstraint.isActive = true
        previewPaneWidthConstraint = widthConstraint
        previewPaneWidth = PreviewLayout.previewPaneWidth

        applySettings(reloadColumns: true)
        switchViewMode(PreviewSettings.viewMode)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollViewDidResize),
            name: NSView.frameDidChangeNotification,
            object: tableScrollView.contentView
        )
        tableScrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(listDidScroll),
            name: NSView.boundsDidChangeNotification,
            object: tableScrollView.contentView
        )

    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let panelWidth = view.bounds.width
        if panelWidth > 0, abs(panelWidth - lastLaidOutPanelWidth) > 0.5 {
            lastLaidOutPanelWidth = panelWidth
            if isDraggingDivider {
                setPreviewPaneWidth(previewPaneWidth, persist: false)
            } else {
                applyStoredPreviewPaneWidth()
            }
        }
        syncTableScrollerInsets()
        syncTableDocumentFrame()
        publishSearchFieldFrame()
    }

    @objc private func scrollViewDidResize() {
        syncTableScrollerInsets()
        syncTableDocumentFrame()
        refreshChromeAfterScroll()
    }

    @objc private func listDidScroll() {
        refreshChromeAfterScroll()
    }

    private func refreshChromeAfterScroll() {
        PreviewTheme.refreshChromeBackground(on: filterBar)
        filterBar.needsDisplay = true
        columnHeader.reloadFromTable()
    }

    @objc private func sharedSettingsDidChange() {
        guard !isApplyingSettingsChange else { return }
        isApplyingSettingsChange = true
        defer { isApplyingSettingsChange = false }

        PreviewSettings.reloadFromDisk()
        guard currentURL != nil else { return }
        reloadFromCurrentSettings()
    }

    private func reloadFromCurrentSettings() {
        guard let currentURL else { return }
        syncSmartFilterFromSettings()
        listingGeneration += 1
        let generation = listingGeneration
        let archive = isArchive
        let url = currentURL

        Task {
            let sorted = await Self.loadListing(of: url, archive: archive)
            await MainActor.run {
                guard generation == self.listingGeneration else { return }
                self.rootItems = sorted
                self.applySettings(reloadColumns: true)
                if self.filterModeControl.selectedSegment == 1 {
                    self.applyActiveFilterQuery()
                } else {
                    self.isShowingContentSearchResults = false
                    self.tableView.setRootItems(sorted)
                    self.collectionView.items = sorted
                    self.tableView.setNameFilter(self.currentFilterQuery())
                    self.collectionView.setNameFilter(self.currentFilterQuery())
                    self.applySmartFilterToViews()
                }
                self.refreshTagFilterPopup(from: sorted)
                self.tableView.applySort()
                self.tableView.updateSortIndicators()
                self.switchViewMode(PreviewSettings.viewMode)
                self.refreshFooter()
                self.updateVisibleContent(itemsEmpty: sorted.isEmpty)
                self.syncTableScrollerInsets()
                self.syncTableDocumentFrame()
                if self.filterModeControl.selectedSegment == 0, !self.isShowingContentSearchResults {
                    self.scheduleDimensionBackfillIfNeeded(items: sorted, listingGeneration: generation)
                }
            }
        }
    }

    private func syncSmartFilterFromSettings() {
        let raw = PreviewSettings.smartFilterRaw
        smartFilter = PreviewSmartFilter(rawValue: raw) ?? .all
        if let index = PreviewSmartFilter.allCases.firstIndex(of: smartFilter) {
            filterKindPopup.selectItem(at: index)
        }
        tagFilter = PreviewSettings.activeTagFilter
        applySmartFilterToViews()
    }

    private func syncTableScrollerInsets() {
        guard tableScrollView != nil, !tableScrollView.isHidden else { return }
        tableView.layoutSubtreeIfNeeded()
        tableScrollView.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        columnHeader.reloadFromTable()
    }

    private static let tableBottomScrollPadding: CGFloat = 16

    private func syncTableDocumentFrame() {
        guard tableScrollView != nil, !tableScrollView.isHidden else { return }
        let clipSize = tableScrollView.contentView.bounds.size
        guard clipSize.width > 1, clipSize.height > 1 else { return }

        tableView.layoutSubtreeIfNeeded()
        tableView.frame.size.width = clipSize.width

        let rows = tableView.numberOfRows
        let bottomPadding = tableView.rowHeight * 0.5 + Self.tableBottomScrollPadding
        let contentHeight: CGFloat
        if rows > 0 {
            let lastRowMaxY = tableView.rect(ofRow: rows - 1).maxY
            contentHeight = lastRowMaxY + bottomPadding
        } else {
            contentHeight = bottomPadding
        }

        tableView.frame.size.height = max(contentHeight, clipSize.height)
        tableView.needsDisplay = true
        columnHeader.reloadFromTable()
    }

    private func applySettings(reloadColumns: Bool = false) {
        let textSize = PreviewSettings.textSize
        tableView.textSize = textSize
        tableView.showThumbnails = PreviewSettings.showThumbnails
        if reloadColumns {
            tableView.reloadColumnLayout()
            syncTableDocumentFrame()
        }
        collectionView.textSize = textSize
        collectionView.applyZoom(PreviewSettings.iconZoom)
        tableView.zoom = PreviewSettings.iconZoom
    }

    private func showPreview(_ item: FileItem?) {
        selectedItem = item
        previewPane.show(item: item)
        let canOpen = isArchive && item != nil && item?.isContainer == false
        footerView.setOpenEnabled(canOpen)
        refreshFooter()
    }

    private func updatePreviewForCurrentSelection() {
        let items = selectedItems
        selectedItem = items.last
        let canOpen = isArchive && items.last != nil && items.last?.isContainer == false
        footerView.setOpenEnabled(canOpen)

        if items.count == 2,
           items.allSatisfy({ !$0.isDirectory && !$0.isLoadMoreRow }),
           items.allSatisfy({ textPreviewable($0) }) {
            previewPane.showDiff(between: items[0], and: items[1])
        } else {
            previewPane.show(item: items.last)
        }
        refreshFooter()
    }

    private func textPreviewable(_ item: FileItem) -> Bool {
        if item.isArchiveEntry {
            return InlineFilePreviewLoader.isTextPreviewable(fileName: item.name)
        }
        return InlineFilePreviewLoader.isTextPreviewable(item.url)
    }

    private func visibleImageFileItems() -> [FileItem] {
        let visible = tableScrollView.isHidden ? collectionView.items : tableView.visibleItemsForSummary()
        return visible.filter { item in
            guard !item.isDirectory, !item.isLoadMoreRow else { return false }
            let ext = URL(fileURLWithPath: item.name).pathExtension
            guard let type = UTType(filenameExtension: ext) else { return false }
            return type.conforms(to: .image) && type.identifier != "public.svg-image"
        }
    }

    @discardableResult
    private func stepImageGallery(forward: Bool) -> Bool {
        guard previewPane.isImagePreviewActive, let current = selectedItem else { return false }
        let images = visibleImageFileItems()
        guard let index = images.firstIndex(where: { $0.id == current.id }) else { return false }
        let nextIndex = forward ? index + 1 : index - 1
        guard images.indices.contains(nextIndex) else { return false }
        let next = images[nextIndex]
        if tableScrollView.isHidden {
            collectionView.selectFileItem(next)
        } else {
            tableView.selectFileItem(next)
        }
        showPreview(next)
        return true
    }

    private func refreshFooter() {
        guard let currentURL else { return }
        let visible = tableView.visibleItemsForSummary()
        let summaryItems: [FileItem]
        if isShowingContentSearchResults {
            summaryItems = visible
        } else {
            summaryItems = visible.isEmpty ? rootItems : visible
        }
        let count = summaryItems.count
        let sizeText: String
        if let selected = selectedItem, !selected.isDirectory, let bytes = selected.size {
            sizeText = FileItem.byteCountString(bytes)
        } else {
            sizeText = FileItemSummary.formattedTotalSize(of: summaryItems)
        }
        var status = count == 0
            ? "Nothing here"
            : "\(count) item\(count == 1 ? "" : "s") · \(sizeText)"
        if Self.isTrashURL(currentURL) {
            status = "Trash · " + status
        }
        if selectedItems.count > 1 {
            status += " · \(selectedItems.count) selected"
        }
        if let contentSearchStatus, contentSearchRunner.isRunning {
            status += " · \(contentSearchStatus)"
        } else         if filterModeControl.selectedSegment == 1 {
            let query = currentFilterQuery().trimmingCharacters(in: .whitespacesAndNewlines)
            if query.isEmpty {
                status += isArchive ? " · Contents search needs a folder" : " · Type to search inside files"
            } else if isShowingContentSearchResults, count == 0 {
                status = "No files contain that text"
            }
        }
        if let duplicateResultsStatus, isShowingDuplicateResults || duplicateFinder.isRunning {
            status += " · \(duplicateResultsStatus)"
        }
        if isWatchReloading {
            status += " · Refreshing…"
        }

        let drillTitles = tableScrollView.isHidden ? collectionView.drillTitles : []
        let pathComponents = PathComponent.build(for: currentURL, isArchive: isArchive, iconDrillTitles: drillTitles)
        let filesystemSegmentCount = pathComponents.count - drillTitles.count
        footerView.configure(
            pathComponents: pathComponents,
            previewRootURL: currentURL,
            filesystemSegmentCount: filesystemSegmentCount,
            iconMode: tableScrollView.isHidden,
            statusText: status,
            viewMode: PreviewSettings.viewMode,
            showPathBar: PreviewSettings.showPathBar,
            iconZoom: PreviewSettings.iconZoom
        )
        let cancelVisible = contentSearchRunner.isRunning
            || duplicateFinder.isRunning
            || FolderSizeRollup.shared.isRunning
            || isWatchReloading
        footerView.setCancelVisible(cancelVisible)
    }

    private func cancelInFlightWork() {
        contentSearchRunner.cancel()
        duplicateFinder.cancel()
        FolderSizeRollup.shared.cancelAll()
        contentSearchStatus = nil
        if duplicateFinder.isRunning == false, duplicateResultsStatus?.contains("Scanning") == true {
            duplicateResultsStatus = nil
        }
        isWatchReloading = false
        if filterModeControl.selectedSegment == 1 {
            restoreNameListing()
        }
        refreshFooter()
    }

    private func handlePathSegmentActivated(index: Int) {
        guard let currentURL else { return }
        let drillTitles = tableScrollView.isHidden ? collectionView.drillTitles : []
        let pathComponents = PathComponent.build(for: currentURL, isArchive: isArchive, iconDrillTitles: drillTitles)
        guard pathComponents.indices.contains(index) else { return }
        let component = pathComponents[index]
        guard !component.name.isEmpty else { return }
        let filesystemSegmentCount = pathComponents.count - drillTitles.count

        if tableScrollView.isHidden {
            if index >= filesystemSegmentCount {
                collectionView.popDrill(toDepth: index - filesystemSegmentCount)
            } else if let url = component.url, url.standardizedFileURL == currentURL.standardizedFileURL {
                collectionView.popToRoot()
            }
        } else if let url = component.url {
            if url.standardizedFileURL == currentURL.standardizedFileURL {
                tableView.navigateToPreviewRoot()
            } else {
                tableView.navigateToFolder(url, previewRoot: currentURL)
            }
        }
        refreshFooter()
    }

    private func configureFilterBarAccessibility() {
        filterField.setAccessibilityLabel("Filter")
        filterField.setAccessibilityHelp("Filter by file name, or search inside file contents")
        filterModeControl.setAccessibilityLabel("Filter mode")
        filterModeControl.setAccessibilityHelp("Name filters the list by file name. Contents searches inside file text.")
        filterKindPopup.setAccessibilityLabel("Filter by kind")
        filterKindPopup.setAccessibilityRole(.popUpButton)
        filterKindPopup.setAccessibilityHelp("Limit results to images, code, documents, media, or large files")
    }

    private func resetSelectionForFilterChange() {
        selectedItems = []
        selectedItem = nil
        tableView.selectRowIndexes(IndexSet(), byExtendingSelection: false)
        collectionView.clearSelection()
        showPreview(nil)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard obj.object as? NSSearchField === filterField else { return }
        filterField.refreshQueryDisplay()
        filterFieldChanged()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard obj.object as? NSSearchField === filterField else { return }
        filterField.refreshQueryDisplay()
    }

    /// The Dirscope app's search field normally owns the query. In places
    /// where typing does reach this preview directly, share what was typed
    /// so the filter uses it instead of the app's empty query.
    private func publishLocallyTypedQuery() {
        guard !isApplyingHostQuery else { return }
        let query = filterField.displayedQuery
        guard query != PreviewSearchKeyBridge.hostQuery() else { return }
        PreviewSearchKeyBridge.setHostQuery(query)
        lastHostQueryGeneration = PreviewSearchKeyBridge.hostQueryGeneration()
    }

    @objc private func filterFieldChanged() {
        filterField.refreshQueryDisplay()
        publishLocallyTypedQuery()
        filterDebounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.applyActiveFilterQuery()
        }
        filterDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func isEditingFilterField() -> Bool {
        if filterField.currentEditor() != nil { return true }
        guard let responder = view.window?.firstResponder else { return false }
        if responder === filterField { return true }
        if let textView = responder as? NSTextView, textView.isFieldEditor {
            return true
        }
        return false
    }

    @objc private func filterModeChanged() {
        resetSelectionForFilterChange()
        contentSearchRunner.cancel()
        contentSearchStatus = nil
        if filterModeControl.selectedSegment == 0 {
            filterField.placeholderString = "Search names"
            filterField.toolTip = "Search names, or switch to Contents to search inside files"
            restoreNameListing()
            applyActiveFilterQuery()
        } else {
            filterField.placeholderString = "Search inside files"
            filterField.toolTip = "Search inside file contents"
            isShowingContentSearchResults = false
            applyActiveFilterQuery()
        }
    }

    @objc private func filterKindChanged() {
        let raw = filterKindPopup.selectedItem?.representedObject as? String ?? PreviewSmartFilter.all.rawValue
        smartFilter = PreviewSmartFilter(rawValue: raw) ?? .all
        PreviewSettings.smartFilterRaw = smartFilter.rawValue
        resetSelectionForFilterChange()
        applySmartFilterToViews()
        if filterModeControl.selectedSegment == 1 {
            applyActiveFilterQuery()
        } else {
            refreshFooter()
            syncTableDocumentFrame()
        }
    }

    @objc private func filterTagChanged() {
        let raw = filterTagPopup.selectedItem?.representedObject as? String ?? ""
        tagFilter = raw
        PreviewSettings.activeTagFilter = raw
        resetSelectionForFilterChange()
        applySmartFilterToViews()
        if filterModeControl.selectedSegment == 1 {
            applyActiveFilterQuery()
        } else {
            refreshFooter()
            syncTableDocumentFrame()
        }
    }

    private func applySmartFilterToViews() {
        tableView.setSmartFilter(smartFilter)
        collectionView.setSmartFilter(smartFilter)
        tableView.setTagFilter(tagFilter)
        collectionView.setTagFilter(tagFilter)
    }

    private func applyActiveFilterQuery() {
        let query = currentFilterQuery()
        if filterModeControl.selectedSegment == 1 {
            runContentSearch(query: query)
            return
        }
        isShowingContentSearchResults = false
        contentSearchRunner.cancel()
        contentSearchStatus = nil
        tableView.setNameFilter(query)
        collectionView.setNameFilter(query)
        applySmartFilterToViews()
        refreshFooter()
        syncTableDocumentFrame()
    }

    private func runContentSearch(query: String) {
        contentSearchRunner.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let root = currentURL, !trimmed.isEmpty, !isArchive else {
            isShowingContentSearchResults = false
            contentSearchStatus = nil
            restoreNameListing()
            return
        }

        isShowingContentSearchResults = true
        contentSearchStatus = "Searching…"
        refreshFooter()
        contentSearchRunner.search(root: root, query: trimmed, isArchivePreview: isArchive) { [weak self] items in
            guard let self, self.filterModeControl.selectedSegment == 1 else { return }
            let filtered = items.filter {
                self.smartFilter.matches($0) && TagFilter.matches($0, filter: self.tagFilter)
            }
            self.contentSearchStatus = nil
            self.tableView.setRootItems(filtered)
            self.collectionView.items = filtered
            self.refreshFooter()
            self.syncTableDocumentFrame()
        }
    }

    private func restoreNameListing() {
        isShowingContentSearchResults = false
        contentSearchRunner.cancel()
        contentSearchStatus = nil
        tableView.setRootItems(rootItems)
        collectionView.items = rootItems
        tableView.setNameFilter(currentFilterQuery())
        collectionView.setNameFilter(currentFilterQuery())
        applySmartFilterToViews()
        refreshFooter()
        syncTableDocumentFrame()
    }

    /// Clears name/content filter only — keeps kind/tag unless resetting for a new preview.
    private func clearNameFilter() {
        filterField.stringValue = ""
        filterField.refreshQueryDisplay()
        filterModeControl.selectedSegment = 0
        isShowingContentSearchResults = false
        contentSearchRunner.cancel()
        contentSearchStatus = nil
        tableView.setNameFilter("")
        collectionView.setNameFilter("")
        applySmartFilterToViews()
    }

    private func resetFiltersForNewPreview() {
        PreviewSearchKeyBridge.setHostQuery("")
        lastHostQueryGeneration = PreviewSearchKeyBridge.hostQueryGeneration()
        filterField.stringValue = ""
        filterField.refreshQueryDisplay()
        filterField.placeholderString = "Search names"
        filterModeControl.selectedSegment = 0
        isShowingContentSearchResults = false
        contentSearchRunner.cancel()
        contentSearchStatus = nil
        tableView.setNameFilter("")
        collectionView.setNameFilter("")
        syncSmartFilterFromSettings()
        updateContentSearchAvailability()
    }

    private func updateContentSearchAvailability() {
        let enabled = !isArchive
        filterModeControl.setEnabled(enabled, forSegment: 1)
        filterModeControl.setToolTip(
            enabled ? "Search inside file contents" : "Contents search works in folders on disk",
            forSegment: 1
        )
        if !enabled, filterModeControl.selectedSegment == 1 {
            filterModeControl.selectedSegment = 0
            filterField.placeholderString = "Search names"
        }
    }

    private func rebuildTagFilterPopup(tags: [String]) {
        let previous = tagFilter
        filterTagPopup.removeAllItems()
        filterTagPopup.addItem(withTitle: "Tags")
        filterTagPopup.lastItem?.representedObject = ""
        filterTagPopup.addItem(withTitle: "Any tagged")
        filterTagPopup.lastItem?.representedObject = TagFilter.anyTagged
        for tag in tags.sorted { $0.localizedStandardCompare($1) == .orderedAscending } {
            filterTagPopup.addItem(withTitle: tag)
            filterTagPopup.lastItem?.representedObject = tag
        }
        if previous == TagFilter.anyTagged {
            filterTagPopup.selectItem(at: 1)
        } else if let index = filterTagPopup.itemArray.firstIndex(where: {
            ($0.representedObject as? String) == previous
        }) {
            filterTagPopup.selectItem(at: index)
        } else {
            filterTagPopup.selectItem(at: 0)
            tagFilter = ""
        }
    }

    private func refreshTagFilterPopup(from items: [FileItem]) {
        var tags = Set<String>()
        for item in items {
            for tag in item.tagNames ?? [] where !tag.isEmpty {
                tags.insert(tag)
            }
        }
        rebuildTagFilterPopup(tags: Array(tags))
    }

    private func makeSelectionActionsMenu() -> NSMenu? {
        let menu = NSMenu()

        if !isArchive, currentURL != nil {
            let findDup = NSMenuItem(title: "Find Duplicates", action: #selector(actionFindDuplicates), keyEquivalent: "")
            findDup.target = self
            menu.addItem(findDup)
            if isShowingDuplicateResults {
                let showAll = NSMenuItem(title: "Show All Items", action: #selector(actionClearDuplicateResults), keyEquivalent: "")
                showAll.target = self
                menu.addItem(showAll)
            }
            menu.addItem(.separator())
        }

        let items = selectedItems.isEmpty
            ? [tableView.selectedItem, collectionView.selectedItem].compactMap { $0 }
            : selectedItems

        if let built = items.isEmpty ? nil : FileItemActions.makeContextMenu(
            for: items,
            target: self,
            copySelector: #selector(actionCopyPath),
            revealSelector: #selector(actionReveal),
            openSelector: #selector(actionOpen),
            openWithSelector: #selector(actionOpenWith),
            extractSelector: #selector(actionExtract),
            openInTerminalSelector: #selector(actionOpenInTerminal),
            openInEditorSelector: #selector(actionOpenInEditor)
        ) {
            for item in built.items {
                built.removeItem(item)
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let sha = NSMenuItem(title: "Copy SHA-256", action: #selector(actionCopySHA256), keyEquivalent: "")
            sha.target = self
            sha.isEnabled = items.contains { !$0.isDirectory && !$0.isLoadMoreRow }
            menu.addItem(sha)
            let zip = NSMenuItem(title: "Compress to Zip…", action: #selector(actionCompressZip), keyEquivalent: "")
            zip.target = self
            menu.addItem(zip)
        }

        if menu.items.isEmpty { return nil }

        menu.addItem(.separator())
        let export = NSMenuItem(title: "Copy Listing as CSV", action: #selector(actionExportCSV), keyEquivalent: "")
        export.target = self
        menu.addItem(export)
        let exportJSON = NSMenuItem(title: "Copy Listing as JSON", action: #selector(actionExportJSON), keyEquivalent: "")
        exportJSON.target = self
        menu.addItem(exportJSON)
        let printListing = NSMenuItem(title: "Print Listing…", action: #selector(actionPrintListing), keyEquivalent: "")
        printListing.target = self
        menu.addItem(printListing)
        let exportPDF = NSMenuItem(title: "Export Listing PDF…", action: #selector(actionExportListingPDF), keyEquivalent: "")
        exportPDF.target = self
        menu.addItem(exportPDF)

        if let primary = items.first(where: { $0.isArchiveEntry && !$0.isDirectory && !$0.isLoadMoreRow }) {
            menu.addItem(.separator())
            let bookmarked = ArchiveBookmarksStore.contains(
                archivePath: primary.url.path,
                entryPath: primary.relativePath
            )
            let bookmarkTitle = bookmarked ? "Remove Bookmark" : "Bookmark Entry"
            let bookmark = NSMenuItem(
                title: bookmarkTitle,
                action: #selector(actionToggleArchiveBookmark),
                keyEquivalent: ""
            )
            bookmark.target = self
            menu.addItem(bookmark)
        }

        return menu
    }

    private func reloadSmartViewsPopup() {
        let selected = smartViewsPopup.indexOfSelectedItem
        while smartViewsPopup.numberOfItems > 1 {
            smartViewsPopup.removeItem(at: 1)
        }
        smartViewsPopup.addItem(withTitle: "Save Current View…")
        smartViewsPopup.lastItem?.representedObject = "__save__"
        smartViewsPopup.menu?.addItem(.separator())
        for preset in SmartViewsStore.loadPresets() {
            smartViewsPopup.addItem(withTitle: preset.name)
            smartViewsPopup.lastItem?.representedObject = preset.name
        }
        if selected >= 0, selected < smartViewsPopup.numberOfItems {
            smartViewsPopup.selectItem(at: selected)
        } else {
            smartViewsPopup.selectItem(at: 0)
        }
    }

    @objc private func smartViewSelected() {
        guard smartViewsPopup.indexOfSelectedItem > 0,
              let name = smartViewsPopup.selectedItem?.representedObject as? String else {
            smartViewsPopup.selectItem(at: 0)
            return
        }
        if name == "__save__" {
            smartViewsPopup.selectItem(at: 0)
            presentSaveCurrentView()
            return
        }
        guard let preset = SmartViewsStore.loadPresets().first(where: { $0.name == name }) else {
            smartViewsPopup.selectItem(at: 0)
            return
        }
        applySmartView(preset)
    }

    private func presentSaveCurrentView() {
        let alert = NSAlert()
        alert.messageText = "Save Current View"
        alert.informativeText = "Name this kind filter, column, and sort preset."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "View name"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let preset = SmartViewsStore.snapshotFromLive(
            name: name,
            smartFilterRaw: smartFilter.rawValue
        )
        if SmartViewsStore.addPreset(preset) {
            PreviewSettings.smartFilterRaw = smartFilter.rawValue
            reloadSmartViewsPopup()
        }
    }

    private func applySmartView(_ preset: SmartViewPreset) {
        SmartViewsStore.applyPreset(preset)
        smartFilter = PreviewSmartFilter(rawValue: preset.smartFilter) ?? .all
        PreviewSettings.smartFilterRaw = smartFilter.rawValue
        if let index = PreviewSmartFilter.allCases.firstIndex(of: smartFilter) {
            filterKindPopup.selectItem(at: index)
        }
        applySettings(reloadColumns: true)
        tableView.applySort()
        tableView.updateSortIndicators()
        collectionView.items = FolderContentLoader.sorted(rootItems)
        switchViewMode(PreviewSettings.viewMode)
        applySmartFilterToViews()
        refreshFooter()
        syncTableDocumentFrame()
    }

    private func scheduleFolderSizeRollupIfNeeded(items: [FileItem], listingGeneration: Int) {
        guard !isArchive, PreviewSettings.isColumnVisible(.size) else { return }
        let directories = items.filter { $0.isDirectory && !$0.isArchiveEntry && !$0.isLoadMoreRow }
        guard !directories.isEmpty else { return }
        tableView.markFolderSizePending(for: directories)
        folderSizeListingGeneration = listingGeneration
        for item in directories {
            scheduleFolderSizeRollup(for: item, listingGeneration: listingGeneration)
        }
    }

    private func scheduleFolderSizeRollup(for item: FileItem, listingGeneration: Int? = nil) {
        let generation = listingGeneration ?? folderSizeListingGeneration
        guard !isArchive, PreviewSettings.isColumnVisible(.size), item.isDirectory, !item.isArchiveEntry else { return }
        FolderSizeRollup.shared.schedule(
            directoryURL: item.url,
            itemID: item.id,
            listingGeneration: generation,
            captureGeneration: { [weak self] in self?.listingGeneration ?? 0 }
        ) { [weak self] size in
            guard let self, generation == self.listingGeneration else { return }
            self.tableView.updateItemSize(id: item.id, size: size)
            self.collectionView.updateItemSize(id: item.id, size: size)
            self.refreshFooter()
        }
    }

    @objc private func actionFindDuplicates() {
        guard !isArchive, let root = currentURL else {
            NSSound.beep()
            return
        }
        duplicateFinder.cancel()
        duplicateResultsStatus = "Scanning duplicates…"
        refreshFooter()
        duplicateFinder.findDuplicates(in: root) { [weak self] result in
            guard let self else { return }
            self.isShowingDuplicateResults = !result.duplicateItems.isEmpty
            let ids = Set(result.duplicateItems.map(\.id))
            self.duplicateResultsStatus = self.describeDuplicateScan(result)
            self.tableView.setRootItems(result.duplicateItems)
            self.collectionView.items = result.duplicateItems
            self.tableView.setDuplicateItemFilter(self.isShowingDuplicateResults ? ids : nil)
            self.collectionView.setDuplicateItemFilter(self.isShowingDuplicateResults ? ids : nil)
            self.refreshFooter()
            self.syncTableDocumentFrame()
        }
    }

  private func describeDuplicateScan(_ result: DuplicateFinder.ScanResult) -> String {
        let groups = result.duplicateItems.count
        if groups == 0 { return "No duplicates found" }
        var text = "\(groups) duplicate file\(groups == 1 ? "" : "s")"
        if result.timedOut { text += " · timed out" }
        if result.hitFileCap { text += " · file cap" }
        text += " · scanned \(result.scannedFileCount)"
        return text
    }

    @objc private func actionClearDuplicateResults() {
        guard isShowingDuplicateResults else { return }
        isShowingDuplicateResults = false
        duplicateResultsStatus = nil
        tableView.clearDuplicateItemFilter()
        collectionView.setDuplicateItemFilter(nil)
        tableView.setRootItems(rootItems)
        collectionView.items = rootItems
        applyActiveFilterQuery()
    }

    @objc private func actionCopySHA256() {
        let items = selectedItems.isEmpty
            ? [selectedItem, tableView.selectedItem, collectionView.selectedItem].compactMap { $0 }
            : selectedItems
        FileItemActions.copySHA256(for: items)
    }

    @objc private func actionCompressZip() {
        let items = selectedItems.isEmpty
            ? [selectedItem, tableView.selectedItem, collectionView.selectedItem].compactMap { $0 }
            : selectedItems
        FileItemActions.compressToZip(items: items)
    }

    @objc private func actionCopyPath() {
        let items = selectedItems.isEmpty
            ? [selectedItem, tableView.selectedItem, collectionView.selectedItem].compactMap { $0 }
            : selectedItems
        FileItemActions.copyPaths(for: items)
    }

    @objc private func actionReveal() {
        let items = selectedItems.isEmpty
            ? [selectedItem, tableView.selectedItem, collectionView.selectedItem].compactMap { $0 }
            : selectedItems
        _ = FileItemActions.revealOnDisk(items: items)
    }

    @objc private func actionExtract() {
        let items = selectedItems.isEmpty
            ? [selectedItem, tableView.selectedItem, collectionView.selectedItem].compactMap { $0 }
            : selectedItems
        FileItemActions.extractToFolder(items: items)
    }

    @objc private func actionOpen() {
        let items = selectedItems.isEmpty
            ? [selectedItem, tableView.selectedItem, collectionView.selectedItem].compactMap { $0 }
            : selectedItems
        if isArchive, items.count == 1 {
            openSelectedArchiveEntry()
            return
        }
        _ = FileItemActions.open(items: items)
    }

    @objc private func actionOpenWith(_ sender: Any?) {
        if let menuItem = sender as? NSMenuItem,
           let bundleID = menuItem.representedObject as? String,
           let item = selectedItem ?? tableView.selectedItem ?? collectionView.selectedItem {
            FileItemActions.openWith(bundleID: bundleID, item: item)
            return
        }
        guard let item = selectedItem ?? tableView.selectedItem ?? collectionView.selectedItem else { return }
        FileItemActions.openWith(item, from: view)
    }

    @objc private func actionOpenInTerminal() {
        guard let item = selectedItem ?? tableView.selectedItem ?? collectionView.selectedItem else { return }
        FileItemActions.openInTerminal(item)
    }

    @objc private func actionOpenInEditor() {
        guard let item = selectedItem ?? tableView.selectedItem ?? collectionView.selectedItem else { return }
        FileItemActions.openInEditor(item)
    }

    @objc private func actionExportCSV() {
        copyListing(asJSON: false)
    }

    @objc private func actionExportJSON() {
        copyListing(asJSON: true)
    }

    @objc private func actionPrintListing() {
        let items = tableScrollView.isHidden
            ? collectionView.items
            : tableView.visibleItemsForSummary()
        let columns = PreviewSettings.visibleColumnIDs.compactMap(PreviewColumn.init(rawValue:))
        let text = ListingPrintExport.listingPlainText(items: items, columns: columns)
        let title = currentURL?.lastPathComponent ?? "Listing"
        _ = ListingPrintExport.runPrintOperation(text: text, title: title)
    }

    @objc private func actionExportListingPDF() {
        let items = tableScrollView.isHidden
            ? collectionView.items
            : tableView.visibleItemsForSummary()
        let columns = PreviewSettings.visibleColumnIDs.compactMap(PreviewColumn.init(rawValue:))
        let text = ListingPrintExport.listingPlainText(items: items, columns: columns)
        let title = currentURL?.lastPathComponent ?? "Listing"
        _ = ListingPrintExport.exportPDF(text: text, title: title)
    }

    @objc private func actionToggleArchiveBookmark() {
        guard let item = selectedItems.first(where: { $0.isArchiveEntry })
                ?? selectedItem
                ?? tableView.selectedItem
                ?? collectionView.selectedItem,
              item.isArchiveEntry else {
            NSSound.beep()
            return
        }
        if ArchiveBookmarksStore.contains(archivePath: item.url.path, entryPath: item.relativePath) {
            ArchiveBookmarksStore.remove(id: "\(item.url.path)!\(item.relativePath)")
        } else {
            _ = ArchiveBookmarksStore.add(
                archivePath: item.url.path,
                entryPath: item.relativePath,
                label: item.name
            )
        }
    }

    @objc private func actionAlwaysOpenWith(_ sender: Any?) {
        guard let menuItem = sender as? NSMenuItem,
              let info = menuItem.representedObject as? NSDictionary,
              let bundleID = info["bundleID"] as? String,
              let ext = info["extension"] as? String else { return }
        PreviewSettings.setAlwaysOpenWith(bundleID: bundleID, forExtension: ext)
        PreviewSettings.recordOpenWithRecent(bundleID: bundleID)
    }

    @objc private func actionClearAlwaysOpenWith(_ sender: Any?) {
        guard let menuItem = sender as? NSMenuItem,
              let ext = menuItem.representedObject as? String else { return }
        PreviewSettings.setAlwaysOpenWith(bundleID: nil, forExtension: ext)
    }

    private func copyListing(asJSON: Bool) {
        let items = tableScrollView.isHidden
            ? collectionView.items
            : tableView.visibleItemsForSummary()
        let columns = PreviewSettings.visibleColumnIDs.compactMap(PreviewColumn.init(rawValue:))
        if asJSON {
            let rows: [[String: String]] = items.map { item in
                var dict: [String: String] = [:]
                for column in columns {
                    dict[column.title] = item.value(for: column)
                }
                return dict
            }
            if let data = try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]),
               let text = String(data: data, encoding: .utf8) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        } else {
            var lines: [String] = [columns.map(\.title).joined(separator: ",")]
            for item in items {
                let values = columns.map { column -> String in
                    let raw = item.value(for: column).replacingOccurrences(of: "\"", with: "\"\"")
                    return "\"\(raw)\""
                }
                lines.append(values.joined(separator: ","))
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        }
    }

    private func switchViewMode(_ mode: PreviewViewMode) {
        let isList = mode == .list
        tableScrollView.isHidden = !isList
        columnHeader.isHidden = !isList
        collectionView.isHidden = isList
        refreshFooter()
        focusFileList()
    }

    private func updateVisibleContent(itemsEmpty: Bool) {
        let showContent = !itemsEmpty
        let isList = PreviewSettings.viewMode == .list
        tableScrollView.isHidden = !showContent || !isList
        columnHeader.isHidden = !showContent || !isList
        collectionView.isHidden = !showContent || isList
        paneSeparator.isHidden = !showContent
        previewPane.isHidden = !showContent
        footerView.isHidden = !showContent
        emptyStateView.isHidden = showContent
    }

    private func handleSort(_ column: PreviewColumn) {
        if PreviewSettings.sortColumnID == column.rawValue {
            PreviewSettings.sortAscending.toggle()
        } else {
            PreviewSettings.sortColumnID = column.rawValue
            PreviewSettings.sortAscending = [.size, .dateModified, .dateCreated, .dateLastOpened, .dateAdded].contains(column)
                ? false
                : true
        }

        tableView.applySort()
        collectionView.items = FolderContentLoader.sorted(rootItems)
        tableView.updateSortIndicators()
        refreshFooter()
    }

    private func updateArchivePanelControl() {
        guard view.window != nil else { return }
        QLPreviewPanel.shared()?.updateController()
    }

    private func updateArchiveDoubleClickGuard() {
        removeArchiveDoubleClickGuard()
        guard isArchive else { return }

        archiveDoubleClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self, self.isArchive, event.clickCount >= 2 else { return event }

            let pointInView = self.view.convert(event.locationInWindow, from: nil)
            guard self.view.bounds.contains(pointInView) else { return event }

            self.handleArchiveDoubleClick(at: event.locationInWindow)
            return nil
        }
    }

    private func removeArchiveDoubleClickGuard() {
        if let archiveDoubleClickMonitor {
            NSEvent.removeMonitor(archiveDoubleClickMonitor)
            self.archiveDoubleClickMonitor = nil
        }
    }

    private func handleArchiveDoubleClick(at windowPoint: NSPoint) {
        if !tableScrollView.isHidden {
            let pointInScroll = tableScrollView.convert(windowPoint, from: nil)
            if tableScrollView.bounds.contains(pointInScroll) {
                let pointInTable = tableView.convert(windowPoint, from: nil)
                let row = tableView.row(at: pointInTable)
                if row >= 0 {
                    tableView.openItem(atRow: row)
                    return
                }
            }
        }

        if !collectionView.isHidden {
            let pointInCollection = collectionView.convert(windowPoint, from: nil)
            if collectionView.bounds.contains(pointInCollection) {
                collectionView.openItem(at: windowPoint)
                return
            }
        }

        openSelectedArchiveEntry()
    }

    private func openSelectedArchiveEntry() {
        if !tableScrollView.isHidden {
            let row = tableView.selectedRow
            guard row >= 0 else { return }
            tableView.openItem(atRow: row)
            return
        }

        if !collectionView.isHidden {
            collectionView.openSelectedItem()
        }
    }

    private func presentUnsupportedDMGState(for url: URL) {
        pendingDMGMountURL = url
        rootItems = []
        clearNameFilter()
        tableView.setRootItems([])
        collectionView.items = []
        showPreview(nil)
        emptyStateView.configure(
            title: "Disk image",
            message: "This .dmg can't be listed directly. Mount it with Dirscope to browse its contents.",
            actionTitle: "Mount with Dirscope…"
        ) { [weak self] in
            self?.beginDMGMount(for: url)
        }
        updateVisibleContent(itemsEmpty: true)
        refreshFooter()
    }

    private func beginDMGMount(for url: URL) {
        pendingDMGMountURL = url
        emptyStateView.configure(
            title: "Mounting disk image",
            message: "Waiting for the background helper to attach this .dmg…"
        )
        ArchiveDMGMountBridge.requestMount(dmgURL: url)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.handleDMGMountResult()
        }
    }

    private func handleDMGMountResult() {
        guard let dmgURL = pendingDMGMountURL ?? currentURL else { return }
        guard ArchiveContentLoader.listingIsUnsupportedDMG(for: dmgURL) || dmgSourceURL != nil else { return }

        if let mountPath = ArchiveDMGMountBridge.mountPath(for: dmgURL) {
            applyMountedDMGContents(dmgURL: dmgURL, mountPath: mountPath)
            return
        }

        if let result = ArchiveDMGMountBridge.mountResult(for: dmgURL), result.status == "failed" {
            emptyStateView.configure(
                title: "Mount failed",
                message: result.error ?? "Could not mount this disk image.",
                actionTitle: "Try again"
            ) { [weak self] in
                self?.beginDMGMount(for: dmgURL)
            }
            updateVisibleContent(itemsEmpty: true)
        }
    }

    private func applyMountedDMGContents(dmgURL: URL, mountPath: String) {
        let mountURL = URL(fileURLWithPath: mountPath, isDirectory: true)
        dmgSourceURL = dmgURL
        dmgMountPath = mountPath
        pendingDMGMountURL = nil

        let items = FolderContentLoader.loadContents(of: mountURL)
        currentURL = mountURL
        isArchive = false
        rootItems = items
        clearNameFilter()
        applySettings(reloadColumns: false)
        tableView.setRootItems(items)
        collectionView.items = items
        selectedItems = []
        showPreview(nil)
        refreshFooter()
        emptyStateView.configure(title: "No items here", message: nil)
        updateVisibleContent(itemsEmpty: items.isEmpty)
        applyPreferredPanelSize()
        syncTableScrollerInsets()
        syncTableDocumentFrame()
        focusFileList()
        refreshGitStatus(for: mountURL)
    }

    deinit {
        endSearchKeyForwarding()
        if let searchKeyObserver {
            PreviewSearchKeyBridge.removeObserver(searchKeyObserver)
        }
        removeKeyMonitor()
        removeArchiveDoubleClickGuard()
        contentSearchRunner.cancel()
        duplicateFinder.cancel()
        FolderSizeRollup.shared.cancelAll()
        folderWatcher?.stop()
        folderWatcher = nil
        if let settingsDarwinObserver {
            SharedPreferencesStore.removeDarwinObserver(settingsDarwinObserver)
        }
        if let smartViewsDarwinObserver {
            SmartViewsStore.removeDarwinObserver(smartViewsDarwinObserver)
        }
        if let dmgMountObserver {
            ArchiveDMGMountBridge.removeResultObserver(dmgMountObserver)
        }
        if let mountPath = dmgMountPath {
            ArchiveDMGMountBridge.requestDetach(mountPath: mountPath)
        }
        NotificationCenter.default.removeObserver(self)
        securityScopedURL?.stopAccessingSecurityScopedResource()
    }
}

private final class PaneDividerView: NSView {
    var onDragBegan: ((CGFloat) -> Void)?
    var onDragMoved: ((CGFloat) -> Void)?
    var onDragEnded: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("Resize preview")
        setAccessibilityHelp("Drag to make the preview wider or narrower")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func draw(_ dirtyRect: NSRect) {
        PreviewTheme.listBackground.setFill()
        bounds.fill()
        PreviewTheme.hairlineColor.setFill()
        let x = bounds.midX - 0.5
        NSRect(x: x, y: bounds.minY, width: 1, height: bounds.height).fill()
    }

    override func mouseDown(with event: NSEvent) {
        onDragBegan?(event.locationInWindow.x)
    }

    override func mouseDragged(with event: NSEvent) {
        onDragMoved?(event.locationInWindow.x)
    }

    override func mouseUp(with event: NSEvent) {
        onDragEnded?()
    }
}

private final class PreviewFilterBarView: NSView {}

/// Quick Look often fails to composite NSSearchField's live field editor.
/// Typed text is rasterized into an image so the query stays visible.
private final class PreviewSearchField: NSSearchField {
    private let queryCanvas = ClickThroughImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureCanvas()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureCanvas()
    }

    var displayedQuery: String {
        if let editor = currentEditor() {
            return editor.string
        }
        return super.stringValue
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        queryCanvas.removeFromSuperview()
        if let superview {
            superview.addSubview(queryCanvas, positioned: .above, relativeTo: self)
        }
        refreshQueryDisplay()
    }

    override func removeFromSuperview() {
        queryCanvas.removeFromSuperview()
        super.removeFromSuperview()
    }

    override func layout() {
        super.layout()
        refreshQueryDisplay()
    }

    override func mouseDown(with event: NSEvent) {
        PreviewSearchKeyBridge.requestSearchFocus()
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
        refreshQueryDisplay()
    }

    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        refreshQueryDisplay()
    }

    override var stringValue: String {
        get { super.stringValue }
        set {
            super.stringValue = newValue
            refreshQueryDisplay()
        }
    }

    func refreshQueryDisplay() {
        let query = displayedQuery
        if query.isEmpty {
            if textColor != .labelColor { textColor = .labelColor }
            queryCanvas.image = nil
            queryCanvas.isHidden = true
            return
        }

        if textColor != .clear { textColor = .clear }

        let textRect = (cell as? NSSearchFieldCell)?.searchTextRect(forBounds: bounds)
            ?? bounds.insetBy(dx: 28, dy: 3)
        let localRect = NSRect(
            x: textRect.minX,
            y: textRect.minY,
            width: max(textRect.width, 8),
            height: max(textRect.height, 8)
        )
        let canvasFrame = superview?.convert(localRect, from: self) ?? localRect
        queryCanvas.frame = canvasFrame
        queryCanvas.image = Self.rasterizedQuery(query, size: localRect.size, appearance: effectiveAppearance)
        queryCanvas.isHidden = false
        queryCanvas.needsDisplay = true
    }

    private func configureCanvas() {
        queryCanvas.imageScaling = .scaleNone
        queryCanvas.imageAlignment = .alignLeft
        queryCanvas.imageFrameStyle = .none
        queryCanvas.isHidden = true
    }

    private static func rasterizedQuery(_ text: String, size: NSSize, appearance: NSAppearance) -> NSImage {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let pixelsWide = max(Int((size.width * scale).rounded(.up)), 1)
        let pixelsHigh = max(Int((size.height * scale).rounded(.up)), 1)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsWide,
            pixelsHigh: pixelsHigh,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return NSImage(size: size)
        }
        rep.size = size

        var textColor = NSColor.labelColor
        appearance.performAsCurrentDrawingAppearance {
            textColor = NSColor.labelColor
        }

        NSGraphicsContext.saveGraphicsState()
        if let context = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            NSColor.clear.setFill()
            NSRect(origin: .zero, size: size).fill()

            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: textColor
            ]
            let drawn = NSAttributedString(string: text, attributes: attributes)
            let textSize = drawn.size()
            let y = max((size.height - textSize.height) / 2, 0)
            drawn.draw(at: NSPoint(x: 0, y: y))
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }
}

private final class ClickThroughImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class PreviewRootView: NSView {
    var onEffectiveAppearanceChanged: (() -> Void)?
    var onKeyDown: ((NSEvent) -> Bool)?
    var onMoveToWindow: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onMoveToWindow?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onEffectiveAppearanceChanged?()
    }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKeyDown?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

private final class EmptyStateView: NSView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "No items here")
    private let messageLabel = NSTextField(labelWithString: "")
    private let actionButton = NSButton(title: "", target: nil, action: nil)
    private var messageBottomWithoutButton: NSLayoutConstraint?
    private var messageBottomWithButton: NSLayoutConstraint?
    private var actionHandler: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        iconView.contentTintColor = PreviewTheme.brandAccent

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .center

        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.font = .systemFont(ofSize: 12)
        messageLabel.textColor = .tertiaryLabelColor
        messageLabel.alignment = .center
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.maximumNumberOfLines = 0

        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.bezelStyle = .rounded
        actionButton.isHidden = true
        actionButton.target = self
        actionButton.action = #selector(handleAction)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(messageLabel)
        addSubview(actionButton)

        messageBottomWithoutButton = messageLabel.bottomAnchor.constraint(equalTo: bottomAnchor)
        messageBottomWithButton = actionButton.bottomAnchor.constraint(equalTo: bottomAnchor)

        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: topAnchor),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 44),
            iconView.heightAnchor.constraint(equalToConstant: 44),
            titleLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 12),
            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            messageLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            messageLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            messageLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            actionButton.topAnchor.constraint(equalTo: messageLabel.bottomAnchor, constant: 10),
            actionButton.centerXAnchor.constraint(equalTo: centerXAnchor)
        ])
        messageBottomWithoutButton?.isActive = true
    }

    func configure(
        title: String,
        message: String?,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        titleLabel.stringValue = title
        if let message, !message.isEmpty {
            messageLabel.stringValue = message
            messageLabel.isHidden = false
        } else {
            messageLabel.stringValue = ""
            messageLabel.isHidden = true
        }

        actionHandler = onAction
        if let actionTitle, onAction != nil {
            actionButton.title = actionTitle
            actionButton.isHidden = false
            messageBottomWithoutButton?.isActive = false
            messageBottomWithButton?.isActive = true
        } else {
            actionButton.isHidden = true
            messageBottomWithButton?.isActive = false
            messageBottomWithoutButton?.isActive = true
        }
    }

    @objc private func handleAction() {
        actionHandler?()
    }

    required init?(coder: NSCoder) { fatalError() }
}
