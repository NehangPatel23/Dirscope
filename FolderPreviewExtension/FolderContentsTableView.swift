import AppKit

private final class NestedTableRowView: NSTableRowView {
    var isHovered = false {
        didSet { needsDisplay = true }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard !isSelected, isHovered else { return }
        fillRoundedRow(PreviewTheme.rowHoverFill)
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else { return }
        fillRoundedRow(isEmphasized ? PreviewTheme.rowSelectionFill : PreviewTheme.brandAccent.withAlphaComponent(0.14))
    }

    private func fillRoundedRow(_ color: NSColor) {
        let rect = bounds.insetBy(dx: 8, dy: 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        color.setFill()
        path.fill()
    }
}

final class FolderContentsTableView: NSTableView {
    private let treeModel = FolderTreeModel()

    var textSize: PreviewTextSize = .small {
        didSet { applyStyle() }
    }

    var showThumbnails: Bool = true {
        didSet { reloadColumnLayout() }
    }

    var zoom: Double = 1 {
        didSet { applyStyle() }
    }

    var onSearchTyping: ((NSEvent) -> Bool)?
    var onSortColumn: ((PreviewColumn) -> Void)?
    var onColumnLayoutChanged: (() -> Void)?
    var onRowCountChanged: ((Int) -> Void)?
    var onItemSelected: ((FileItem?) -> Void)?
    var onItemsSelected: (([FileItem]) -> Void)?
    var gitStatusProvider: ((FileItem) -> GitEntryStatus?)?
    var onRootItemsUpdated: (([FileItem]) -> Void)?
    var onArchivePasswordNeeded: ((URL) -> Void)?
    var onFolderExpanded: ((FileItem) -> Void)?
    weak var contextMenuTarget: AnyObject?
    var contextExtractAction: Selector?
    var contextCopySHA256Action: Selector?
    var contextCompressZipAction: Selector?
    var contextFindDuplicatesAction: Selector?
    private var listingGenerationProvider: (() -> Int)?

    private var expansionToken = UUID()
    private var pendingExpansions: [String: UUID] = [:]
    private var hoveredRow = -1
    private var hoverTrackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    func setRootItems(_ items: [FileItem]) {
        expansionToken = UUID()
        pendingExpansions.removeAll()
        treeModel.setRootItems(items)
        reloadData()
        onRowCountChanged?(treeModel.displayRows.count)
        preloadExpansionIfNeeded(token: expansionToken)
    }

    func replaceRootItems(_ items: [FileItem]) {
        treeModel.replaceRootItems(items)
        reloadData()
        onRowCountChanged?(treeModel.displayRows.count)
    }

    func setNameFilter(_ query: String) {
        treeModel.setNameFilter(query)
        reloadData()
        onRowCountChanged?(treeModel.displayRows.count)
        if let scrollView = enclosingScrollView {
            NotificationCenter.default.post(name: NSView.frameDidChangeNotification, object: scrollView.contentView)
        }
    }

    func setSmartFilter(_ filter: PreviewSmartFilter) {
        treeModel.setSmartFilter(filter)
        reloadData()
        onRowCountChanged?(treeModel.displayRows.count)
        if let scrollView = enclosingScrollView {
            NotificationCenter.default.post(name: NSView.frameDidChangeNotification, object: scrollView.contentView)
        }
    }

    func setTagFilter(_ filter: String) {
        treeModel.setTagFilter(filter)
        reloadData()
        onRowCountChanged?(treeModel.displayRows.count)
        if let scrollView = enclosingScrollView {
            NotificationCenter.default.post(name: NSView.frameDidChangeNotification, object: scrollView.contentView)
        }
    }

    func setDuplicateItemFilter(_ ids: Set<String>?) {
        treeModel.setDuplicateItemFilter(ids)
        reloadData()
        onRowCountChanged?(treeModel.displayRows.count)
    }

    func clearDuplicateItemFilter() {
        setDuplicateItemFilter(nil)
    }

    func setListingGenerationProvider(_ provider: @escaping () -> Int) {
        listingGenerationProvider = provider
    }

    func updateItemSize(id: String, size: Int64) {
        _ = treeModel.updateItem(id: id) { $0.withUpdatedSize(size, pending: false) }
        reloadData()
    }

    func markFolderSizePending(for items: [FileItem]) {
        var changed = false
        for item in items where item.isDirectory && !item.isArchiveEntry {
            let updated = treeModel.updateItem(id: item.id) {
                $0.withUpdatedSize(nil, pending: true)
            }
            if updated { changed = true }
        }
        if changed { reloadData() }
    }

    func navigateToPreviewRoot() {
        treeModel.collapseAll()
        reloadAfterTreeChange()
    }

    func navigateToFolder(_ url: URL, previewRoot: URL) {
        let target = url.standardizedFileURL
        let root = previewRoot.standardizedFileURL
        if target == root {
            navigateToPreviewRoot()
            return
        }
        guard target.path.hasPrefix(root.path + "/") else { return }

        treeModel.collapseAll()
        let relative = String(target.path.dropFirst(root.path.count + 1))
        let components = relative.split(separator: "/").map(String.init)
        expandPathComponents(components)
        reloadAfterTreeChange()
    }

    private func expandPathComponents(_ components: [String]) {
        guard !components.isEmpty else { return }
        var currentItems = treeModel.rootItems
        var lastItemID: String?
        for name in components {
            guard let item = currentItems.first(where: { $0.name == name && $0.isContainer && !$0.isLoadMoreRow }) else { return }
            if !treeModel.isExpanded(item.id) {
                let children = FolderTreeModel.children(of: item)
                treeModel.completeExpansion(of: item.id, children: children)
            }
            lastItemID = item.id
            currentItems = treeModel.children(for: item.id) ?? []
        }
        if let lastItemID, let row = treeModel.displayRows.firstIndex(where: { $0.item.id == lastItemID }) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            scrollRowToVisible(row)
        }
    }

    func applySort() {
        treeModel.applySort()
        reloadData()
    }

    func visibleItemsForSummary() -> [FileItem] {
        treeModel.allVisibleItems
    }

    var selectedItem: FileItem? {
        selectedItems.last
    }

    var selectedItems: [FileItem] {
        selectedRowIndexes.compactMap { row in
            guard treeModel.displayRows.indices.contains(row) else { return nil }
            return treeModel.displayRows[row].item
        }
    }

    func isExpanded(atRow row: Int) -> Bool {
        guard treeModel.displayRows.indices.contains(row) else { return false }
        return treeModel.displayRows[row].isExpanded
    }

    func toggleExpansion(atRow row: Int) {
        toggleFolder(atRow: row)
    }

    func reloadColumnLayout() {
        tableColumns.forEach { removeTableColumn($0) }

        for columnID in PreviewSettings.visibleColumnIDs {
            guard let column = PreviewColumn(rawValue: columnID) else { continue }
            if column == .preview, !showThumbnails { continue }

            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.title = column.title
            tableColumn.width = column.defaultWidth
            tableColumn.minWidth = column == .preview ? 44 : 56
            if column == .size {
                tableColumn.headerCell.alignment = .right
            }
            addTableColumn(tableColumn)
        }

        updateSortIndicators()
        reloadData()
        onColumnLayoutChanged?()
    }

    func updateSortIndicators() {
        guard let active = PreviewColumn(rawValue: PreviewSettings.sortColumnID) else { return }
        let ascending = PreviewSettings.sortAscending

        for tableColumn in tableColumns {
            guard let column = PreviewColumn(rawValue: tableColumn.identifier.rawValue) else { continue }
                tableColumn.headerCell.title = column.title
            tableColumn.headerCell.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
            if column == active {
                let symbol = ascending ? "chevron.up" : "chevron.down"
                let image = NSImage(systemSymbolName: symbol, accessibilityDescription: ascending ? "Ascending" : "Descending")
                image?.isTemplate = true
                image?.size = NSSize(width: 9, height: 9)
                setIndicatorImage(image, in: tableColumn)
            } else {
                setIndicatorImage(nil, in: tableColumn)
            }
        }
        onColumnLayoutChanged?()
    }

    func makeColumnMenu() -> NSMenu {
        let menu = NSMenu(title: "Fields")
        menu.addItem(withTitle: "Choose fields", action: nil, keyEquivalent: "")

        for column in PreviewColumn.toggleable {
            let item = NSMenuItem(
                title: column.title,
                action: #selector(toggleColumn(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = column
            item.state = PreviewSettings.isColumnVisible(column) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let presets = NSMenuItem(title: "Presets", action: nil, keyEquivalent: "")
        let presetsMenu = NSMenu(title: "Presets")
        for preset in ColumnPreset.allCases {
            let item = NSMenuItem(
                title: preset.title,
                action: #selector(applyPreset(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = preset.rawValue
            presetsMenu.addItem(item)
        }
        presets.submenu = presetsMenu
        menu.addItem(presets)

        return menu
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let column = sender.representedObject as? PreviewColumn else { return }
        PreviewSettings.setColumnVisible(column, visible: sender.state != .on)
        reloadColumnLayout()
    }

    @objc private func applyPreset(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let preset = ColumnPreset(rawValue: raw) else { return }
        PreviewSettings.applyColumnPreset(preset)
        reloadColumnLayout()
    }

    func columnMenu() -> NSMenu {
        makeColumnMenu()
    }

    private func configure() {
        // Keep column titles outside the scroll view; see PreviewDetachedColumnHeaderView.
        headerView = nil

        style = .plain
        allowsMultipleSelection = true
        usesAlternatingRowBackgroundColors = false
        gridStyleMask = []
        intercellSpacing = NSSize(width: 10, height: 1)
        backgroundColor = .clear
        columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        allowsColumnReordering = false
        allowsColumnResizing = true
        rowSizeStyle = .custom
        selectionHighlightStyle = .regular
        dataSource = self
        delegate = self
        target = self
        doubleAction = #selector(handleDoubleClick(_:))
        registerForDraggedTypes(FileItemDragSupport.draggedTypes)
        treeModel.onFoldersRuledOut = { [weak self] in
            self?.dropRuledOutFolders()
        }
        reloadColumnLayout()
        applyStyle()
    }

    /// Removes folders a background scan ruled out, keeping the same items selected.
    /// Changing the selected rows reports the new selection through the delegate.
    private func dropRuledOutFolders() {
        let selectedIDs = Set(selectedItems.map(\.id))
        treeModel.dropRuledOutFolders()
        reloadAfterTreeChange()
        guard !selectedIDs.isEmpty else { return }
        let rows = treeModel.displayRows.indices.filter { selectedIDs.contains(treeModel.displayRows[$0].item.id) }
        selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
    }

    @objc private func handleDoubleClick(_ sender: Any?) {
        let row = selectedRow
        guard row >= 0 else { return }
        openItem(atRow: row)
    }

    private func applyStyle() {
        let scaled = textSize.rowHeight * zoom
        let thumbnail = showThumbnails ? textSize.thumbnailSize * zoom + 8 : scaled
        rowHeight = max(scaled, thumbnail, 24)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        updateHoveredRow(row(at: point))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        updateHoveredRow(-1)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
    }

    private func updateHoveredRow(_ row: Int) {
        guard row != hoveredRow else { return }
        if hoveredRow >= 0, let previous = rowView(atRow: hoveredRow, makeIfNecessary: false) as? NestedTableRowView {
            previous.isHovered = false
        }
        hoveredRow = row
        if row >= 0, let current = rowView(atRow: row, makeIfNecessary: false) as? NestedTableRowView {
            current.isHovered = true
        }
    }

    func applyZoom(_ zoom: Double) {
        self.zoom = zoom
        reloadData()
    }

    private func preloadExpansionIfNeeded(token: UUID) {
        guard PreviewSettings.expandChildFolders else { return }
        let roots = treeModel.rootItems
        let rootCount = roots.filter { !$0.isLoadMoreRow }.count
        guard PartialListingStore.shouldPreloadExpansion(itemCount: rootCount) else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let children = FolderTreeModel.preloadedChildren(of: roots)
            DispatchQueue.main.async {
                guard let self, self.expansionToken == token, !children.isEmpty else { return }
                self.treeModel.installPreloadedChildren(children)
                self.reloadData()
                self.onRowCountChanged?(self.treeModel.displayRows.count)
            }
        }
    }

    private func reloadAfterTreeChange() {
        reloadData()
        onRowCountChanged?(treeModel.displayRows.count)
        if let scrollView = enclosingScrollView {
            NotificationCenter.default.post(name: NSView.frameDidChangeNotification, object: scrollView.contentView)
        }
    }

    private func toggleFolder(atRow row: Int) {
        guard treeModel.displayRows.indices.contains(row) else { return }
        let itemID = treeModel.displayRows[row].item.id
        guard let result = treeModel.toggleFolder(itemID: itemID) else { return }

        switch result {
        case .updated:
            pendingExpansions[itemID] = nil
            reloadAfterTreeChange()
        case .needsChildren(let item):
            let token = UUID()
            pendingExpansions[item.id] = token
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let children = FolderTreeModel.children(of: item)
                DispatchQueue.main.async {
                    guard let self, self.pendingExpansions[item.id] == token else { return }
                    self.pendingExpansions[item.id] = nil
                    self.treeModel.completeExpansion(of: item.id, children: children)
                    self.reloadAfterTreeChange()
                    self.onFolderExpanded?(item)
                }
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)

        if row >= 0, treeModel.displayRows.indices.contains(row) {
            let columnIndex = column(at: point)
            if event.clickCount == 1,
               columnIndex >= 0,
               let columnID = PreviewColumn(rawValue: tableColumns[columnIndex].identifier.rawValue),
               columnID == .name,
               treeModel.displayRows[row].item.isContainer,
               let cell = view(atColumn: columnIndex, row: row, makeIfNecessary: false) as? FolderNameCellView,
               cell.containsDisclosure(atWindowPoint: event.locationInWindow) {
                toggleFolder(atRow: row)
                return
            }

            if event.clickCount == 2 {
                openItem(atRow: row)
                return
            }
        }

        super.mouseDown(with: event)
    }

    override func cursorUpdate(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        let columnIndex = column(at: point)

        if row >= 0,
           columnIndex >= 0,
           PreviewColumn(rawValue: tableColumns[columnIndex].identifier.rawValue) == .name,
           let cell = view(atColumn: columnIndex, row: row, makeIfNecessary: false) as? FolderNameCellView,
           cell.containsDisclosure(atWindowPoint: event.locationInWindow) {
            NSCursor.pointingHand.set()
            return
        }

        super.cursorUpdate(with: event)
    }

    func selectFileItem(_ item: FileItem, extending: Bool = false) {
        guard let row = treeModel.displayRows.firstIndex(where: { $0.item.id == item.id }) else { return }
        if extending {
            var rows = selectedRowIndexes
            rows.insert(row)
            selectRowIndexes(rows, byExtendingSelection: false)
        } else {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        scrollRowToVisible(row)
        notifySelectionChanged()
    }

    func moveSelection(vertically delta: Int, extending: Bool = false) {
        let count = numberOfRows
        guard count > 0, delta != 0 else { return }
        let anchor = extending ? selectedRow : (selectedRowIndexes.max() ?? selectedRow)
        let next: Int
        if anchor < 0 {
            next = delta > 0 ? 0 : count - 1
        } else {
            next = min(max(anchor + delta, 0), count - 1)
        }
        if extending {
            var rows = selectedRowIndexes
            rows.insert(next)
            selectRowIndexes(rows, byExtendingSelection: false)
        } else {
            guard next != selectedRow else { return }
            selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        }
        scrollRowToVisible(next)
        notifySelectionChanged()
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let extend = flags.contains(.shift)
        switch event.keyCode {
        case 126:
            moveSelection(vertically: -1, extending: extend)
        case 125:
            moveSelection(vertically: 1, extending: extend)
        default:
            if onSearchTyping?(event) == true { return }
            if let characters = event.charactersIgnoringModifiers, characters.count == 1 {
                return
            }
            super.keyDown(with: event)
        }
    }

    private func notifySelectionChanged() {
        let items = selectedItems
        if items.isEmpty {
            onItemSelected?(nil)
            onItemsSelected?([])
        } else {
            onItemSelected?(items.last)
            onItemsSelected?(items)
        }
    }

    func openItem(atRow row: Int) {
        guard treeModel.displayRows.indices.contains(row) else { return }
        let item = treeModel.displayRows[row].item

        if item.isLoadMoreRow {
            handleLoadMore(item)
            return
        }

        if item.isContainer {
            toggleFolder(atRow: row)
            return
        }

        FileItemLauncher.open(item)
    }

    private func handleLoadMore(_ item: FileItem) {
        guard let result = treeModel.appendNextPage(forLoadMore: item) else { return }
        switch result {
        case .rootUpdated(let roots):
            onRootItemsUpdated?(roots)
        case .childrenUpdated:
            break
        }
        reloadAfterTreeChange()
    }

    private var maxVisibleFileSize: Int64 {
        treeModel.displayRows
            .map(\.item)
            .filter { !$0.isDirectory && !$0.isLoadMoreRow }
            .compactMap(\.size)
            .max() ?? 0
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        guard row >= 0, treeModel.displayRows.indices.contains(row) else { return nil }
        selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        let item = treeModel.displayRows[row].item
        let selection = selectedItems.isEmpty ? [item] : selectedItems
        let menu = FileItemActions.makeContextMenu(
            for: selection,
            target: self,
            copySelector: #selector(contextCopyPath),
            revealSelector: #selector(contextReveal),
            openSelector: #selector(contextOpen),
            openWithSelector: #selector(contextOpenWith),
            extractSelector: contextMenuTarget == nil ? nil : contextExtractAction,
            openInTerminalSelector: #selector(contextOpenInTerminal),
            openInEditorSelector: #selector(contextOpenInEditor)
        )
        if let target = contextMenuTarget, let extractAction = contextExtractAction {
            for item in menu.items where item.title == "Extract…" {
                item.target = target
                item.action = extractAction
            }
        }
        augmentContextMenu(menu, target: contextMenuTarget)
        return menu
    }

    private func augmentContextMenu(_ menu: NSMenu, target: AnyObject?) {
        if let action = contextCopySHA256Action, let host = target ?? contextMenuTarget {
            let canHash = selectedItems.contains { !$0.isDirectory && !$0.isLoadMoreRow }
            if canHash {
                menu.addItem(.separator())
                let item = NSMenuItem(title: "Copy SHA-256", action: action, keyEquivalent: "")
                item.target = host
                menu.addItem(item)
            }
        }
        if let action = contextCompressZipAction, let host = target ?? contextMenuTarget {
            let compressible = selectedItems.filter { !$0.isLoadMoreRow }
            if !compressible.isEmpty {
                menu.addItem(.separator())
                let item = NSMenuItem(title: "Compress to Zip…", action: action, keyEquivalent: "")
                item.target = host
                menu.addItem(item)
            }
        }
    }

    @objc private func contextCopyPath() {
        FileItemActions.copyPaths(for: selectedItems.isEmpty ? [] : selectedItems)
    }

    @objc private func contextReveal() {
        _ = FileItemActions.revealOnDisk(items: selectedItems)
    }

    @objc private func contextOpen() {
        let row = selectedRow
        guard row >= 0 else { return }
        openItem(atRow: row)
    }

    @objc private func contextOpenWith(_ sender: Any?) {
        if let menuItem = sender as? NSMenuItem,
           let bundleID = menuItem.representedObject as? String,
           let item = selectedItem {
            FileItemActions.openWith(bundleID: bundleID, item: item)
            return
        }
        guard let item = selectedItem else { return }
        FileItemActions.openWith(item, from: self)
    }

    @objc private func contextOpenInTerminal() {
        guard let item = selectedItem else { return }
        FileItemActions.openInTerminal(item)
    }

    @objc private func contextOpenInEditor() {
        guard let item = selectedItem else { return }
        FileItemActions.openInEditor(item)
    }

    func reloadGitBadges() {
        reloadData()
    }

    var displayedRowNames: [String] {
        treeModel.displayRows.map { $0.item.name }
    }
}

extension FolderContentsTableView: NSTableViewDataSource {
    func numberOfRows(in tableView: NSTableView) -> Int {
        treeModel.displayRows.count
    }
}

extension FolderContentsTableView: NSTableViewDelegate {
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        return NestedTableRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard treeModel.displayRows.indices.contains(row),
              let identifier = tableColumn?.identifier.rawValue,
              let column = PreviewColumn(rawValue: identifier) else {
            return nil
        }

        let displayRow = treeModel.displayRows[row]

        switch column {
        case .preview:
            return makePreviewCell(for: displayRow, in: tableView)
        case .name:
            return makeNameCell(for: displayRow, in: tableView)
        default:
            return makeTextCell(for: displayRow, column: column, in: tableView)
        }
    }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        guard let column = PreviewColumn(rawValue: tableColumn.identifier.rawValue),
              column != .preview else { return }
        onSortColumn?(column)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        notifySelectionChanged()
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard treeModel.displayRows.indices.contains(row) else { return nil }
        guard selectedRowIndexes.contains(row) else { return nil }
        return FileItemDragSupport.pasteboardWriter(for: treeModel.displayRows[row].item)
    }

    private func makePreviewCell(for displayRow: DisplayRow, in tableView: NSTableView) -> NSView {
        let id = NSUserInterfaceItemIdentifier("PreviewCell")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? IndentedPreviewCell ?? {
            IndentedPreviewCell()
        }()

        cell.identifier = id
        cell.configure(
            item: displayRow.item,
            depth: displayRow.depth,
            textSize: textSize,
            showThumbnails: showThumbnails
        )
        return cell
    }

    private func makeNameCell(for displayRow: DisplayRow, in tableView: NSTableView) -> NSView {
        let id = NSUserInterfaceItemIdentifier("FolderNameCell")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? FolderNameCellView ?? {
            FolderNameCellView()
        }()

        cell.identifier = id
        cell.configure(
            item: displayRow.item,
            depth: displayRow.depth,
            isExpanded: displayRow.isExpanded,
            textSize: textSize,
            gitStatus: gitStatusProvider?(displayRow.item)
        )

        return cell
    }

    private func makeTextCell(for displayRow: DisplayRow, column: PreviewColumn, in tableView: NSTableView) -> NSView {
        let id = NSUserInterfaceItemIdentifier("TextCell-\(column.rawValue)")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? IndentedTextCell ?? {
            IndentedTextCell()
        }()

        cell.identifier = id
        let sizeFraction: CGFloat?
        if column == .size, maxVisibleFileSize > 0, let bytes = displayRow.item.size, !displayRow.item.isDirectory {
            sizeFraction = CGFloat(Double(bytes) / Double(maxVisibleFileSize))
        } else {
            sizeFraction = nil
        }

        cell.configure(
            text: displayRow.item.value(for: column),
            depth: displayRow.depth,
            textSize: textSize,
            zoom: zoom,
            alignment: column == .size ? .right : .left,
            sizeBarFraction: sizeFraction
        )
        return cell
    }
}

// MARK: - Indented cell helpers

private final class IndentedPreviewCell: NSTableCellView {
    private let thumbnailView = NSImageView()
    private var leadingConstraint: NSLayoutConstraint?
    private var widthConstraint: NSLayoutConstraint?
    private var heightConstraint: NSLayoutConstraint?
    private var representedItemID: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(thumbnailView)
        imageView = thumbnailView

        leadingConstraint = thumbnailView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8)
        widthConstraint = thumbnailView.widthAnchor.constraint(equalToConstant: 36)
        heightConstraint = thumbnailView.heightAnchor.constraint(equalToConstant: 36)

        NSLayoutConstraint.activate([
            leadingConstraint!,
            thumbnailView.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthConstraint!,
            heightConstraint!
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(item: FileItem, depth: Int, textSize: PreviewTextSize, showThumbnails: Bool) {
        let size = textSize.thumbnailSize
        representedItemID = item.id
        leadingConstraint?.constant = PreviewTheme.treeIndent(for: depth) + 8
        widthConstraint?.constant = size
        heightConstraint?.constant = size

        guard showThumbnails else {
            thumbnailView.image = FileIconCache.shared.icon(for: item)
            return
        }

        guard item.supportsThumbnail else {
            thumbnailView.image = nil
            return
        }

        if item.isBrowsableArchive {
            thumbnailView.image = FileIconCache.shared.icon(for: item)
            return
        }

        if let cached = ThumbnailProvider.shared.cachedThumbnail(for: item, size: size) {
            thumbnailView.image = cached
            return
        }

        thumbnailView.image = nil
        ThumbnailProvider.shared.thumbnail(for: item, size: size) { [weak self] image in
            guard let self,
                  self.representedItemID == item.id,
                  let image,
                  self.thumbnailView.superview != nil else { return }
            self.thumbnailView.image = image
        }
    }
}

private final class IndentedTextCell: NSTableCellView {
    private let barView = NSView()
    private let label = NSTextField(labelWithString: "")
    private var leadingConstraint: NSLayoutConstraint?
    private var barLeadingConstraint: NSLayoutConstraint?
    private var barWidthConstraint: NSLayoutConstraint?
    private var storedBarFraction: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        barView.translatesAutoresizingMaskIntoConstraints = false
        barView.wantsLayer = true
        barView.layer?.cornerRadius = 3
        addSubview(barView)

        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        textField = label

        leadingConstraint = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4)
        barLeadingConstraint = barView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4)
        barWidthConstraint = barView.widthAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            barLeadingConstraint!,
            barView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            barView.centerYAnchor.constraint(equalTo: centerYAnchor),
            barView.heightAnchor.constraint(equalToConstant: 16),
            barWidthConstraint!,
            leadingConstraint!,
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        text: String,
        depth: Int,
        textSize: PreviewTextSize,
        zoom: Double,
        alignment: NSTextAlignment,
        sizeBarFraction: CGFloat? = nil
    ) {
        let indent = PreviewTheme.treeIndent(for: depth) + 4
        leadingConstraint?.constant = indent
        barLeadingConstraint?.constant = indent
        storedBarFraction = sizeBarFraction ?? 0

        let size = max(10, textSize.pointSize * zoom)
        label.font = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.alignment = alignment
        label.stringValue = text
        applySizeBar()
    }

    override func layout() {
        super.layout()
        applySizeBar()
    }

    private func applySizeBar() {
        let indent = leadingConstraint?.constant ?? 4
        if storedBarFraction > 0 {
            let trackWidth = max(24, bounds.width - indent - 8)
            barWidthConstraint?.constant = trackWidth * min(1, storedBarFraction)
            barView.layer?.backgroundColor = PreviewTheme.brandAccent.withAlphaComponent(0.16).cgColor
            barView.isHidden = false
        } else {
            barWidthConstraint?.constant = 0
            barView.isHidden = true
        }
    }
}
