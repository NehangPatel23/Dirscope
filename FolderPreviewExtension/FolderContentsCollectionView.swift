import AppKit

final class FolderContentsCollectionView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate, NSMenuDelegate {
    struct DrillLevel {
        let title: String
        let items: [FileItem]
        let container: FileItem?
    }

    private var rootListing: [FileItem] = []
    private var drillStack: [DrillLevel] = []
    private var nameFilter: String = ""
    private var smartFilter: PreviewSmartFilter = .all
    private var tagFilter: String = ""
    private var duplicateItemIDs: Set<String>?
    private let folderMatches = FolderMatchIndex()
    /// Set when folders were left unscanned because the grid was hidden.
    private var hasUnscannedFolders = false
    private var contextItem: FileItem?
    var contextCopySHA256Action: Selector?
    var contextCompressZipAction: Selector?

    var items: [FileItem] {
        get { displayedItems }
        set {
            rootListing = newValue
            drillStack = []
            folderMatches.reset()
            reloadDisplayed()
        }
    }

    func replaceRootListing(_ items: [FileItem]) {
        rootListing = items
        if drillStack.isEmpty {
            reloadDisplayed()
        }
    }

    private var displayedItems: [FileItem] = []

    var onItemSelected: ((FileItem?) -> Void)?
    var onItemsSelected: (([FileItem]) -> Void)?
    var onDrillStackChanged: (() -> Void)?
    var gitStatusProvider: ((FileItem) -> GitEntryStatus?)?
    weak var contextMenuTarget: AnyObject?
    var contextExtractAction: Selector?

    var textSize: PreviewTextSize = .small {
        didSet { updateLayout() }
    }

    private var zoomFactor: Double = 1.0

    private let scrollView = NSScrollView()
    private let collectionView = KeyboardCollectionView()
    var onSearchTyping: ((NSEvent) -> Bool)? {
        didSet { collectionView.onKeyDown = onSearchTyping }
    }
    private var gridLayout = NSCollectionViewGridLayout()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        clipsToBounds = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        PreviewTheme.applyRoundedScrollStyle(scrollView)
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay

        collectionView.collectionViewLayout = gridLayout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.backgroundColors = [.clear]
        collectionView.register(FolderIconItem.self, forItemWithIdentifier: FolderIconItem.identifier)
        collectionView.menu = NSMenu()
        collectionView.menu?.delegate = self
        collectionView.setDraggingSourceOperationMask(.copy, forLocal: false)
        collectionView.registerForDraggedTypes(FileItemDragSupport.draggedTypes)

        scrollView.documentView = collectionView
        addSubview(scrollView)
        folderMatches.onFoldersRuledOut = { [weak self] in
            self?.reloadKeepingSelection()
        }

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        updateLayout()
    }

    func applyZoom(_ zoom: Double) {
        zoomFactor = zoom
        updateLayout()
    }

    func setNameFilter(_ query: String) {
        nameFilter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        reloadDisplayed()
    }

    func setSmartFilter(_ filter: PreviewSmartFilter) {
        smartFilter = filter
        folderMatches.setFilters(smartFilter: smartFilter, tagFilter: tagFilter)
        reloadDisplayed()
    }

    func setTagFilter(_ filter: String) {
        tagFilter = filter
        folderMatches.setFilters(smartFilter: smartFilter, tagFilter: tagFilter)
        reloadDisplayed()
    }

    func setDuplicateItemFilter(_ ids: Set<String>?) {
        duplicateItemIDs = ids
        if ids != nil { drillStack = [] }
        reloadDisplayed()
    }

    func updateItemSize(id: String, size: Int64) {
        func map(_ items: [FileItem]) -> [FileItem] {
            items.map { $0.id == id ? $0.withUpdatedSize(size, pending: false) : $0 }
        }
        rootListing = map(rootListing)
        drillStack = drillStack.map { level in
            DrillLevel(title: level.title, items: map(level.items), container: level.container)
        }
        reloadDisplayed()
    }

    func clearSelection() {
        collectionView.deselectAll(nil)
        onItemSelected?(nil)
        onItemsSelected?([])
    }

    var drillTitles: [String] {
        drillStack.map(\.title)
    }

    var canPopDrill: Bool { !drillStack.isEmpty }

    @discardableResult
    func popDrill() -> Bool {
        guard !drillStack.isEmpty else { return false }
        drillStack.removeLast()
        reloadDisplayed()
        onDrillStackChanged?()
        onItemSelected?(nil)
        return true
    }

    func popDrill(toDepth: Int) {
        let clamped = max(0, toDepth)
        guard drillStack.count > clamped else { return }
        drillStack.removeLast(drillStack.count - clamped)
        reloadDisplayed()
        onDrillStackChanged?()
        onItemSelected?(nil)
    }

    func popToRoot() {
        guard !drillStack.isEmpty else { return }
        drillStack.removeAll()
        reloadDisplayed()
        onDrillStackChanged?()
        onItemSelected?(nil)
    }

    private func currentListing() -> [FileItem] {
        drillStack.last?.items ?? rootListing
    }

    private func reloadDisplayed() {
        let source = currentListing()
        // Scans wait until the grid is on screen; the list runs its own while the grid is hidden.
        let canScan = !isHiddenOrHasHiddenAncestor
        hasUnscannedFolders = false
        displayedItems = source.filter { item in
            if let duplicateItemIDs {
                return duplicateItemIDs.contains(item.id)
            }
            if !(smartFilter.matches(item) && TagFilter.matches(item, filter: tagFilter)) {
                // A folder stays while it holds a match, and until its scan says it does not.
                guard item.isDirectory else { return false }
                let holdsMatch = folderMatches.holdsMatch(item, queueScan: canScan)
                if holdsMatch == nil, !canScan { hasUnscannedFolders = true }
                guard holdsMatch ?? true else { return false }
            }
            guard !nameFilter.isEmpty else { return true }
            return item.name.range(of: nameFilter, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        collectionView.reloadData()
        folderMatches.scanPending()
    }

    /// Reloads outside a user action, keeping the same items selected.
    private func reloadKeepingSelection() {
        let selectedIDs = Set(selectedItems.map(\.id))
        reloadDisplayed()
        guard !selectedIDs.isEmpty else { return }
        let kept = displayedItems.indices.filter { selectedIDs.contains(displayedItems[$0].id) }
        collectionView.selectionIndexPaths = Set(kept.map { IndexPath(item: $0, section: 0) })
        if kept.count != selectedIDs.count { notifySelectionChanged() }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        if hasUnscannedFolders { reloadKeepingSelection() }
    }

    private func updateLayout() {
        let size = textSize.iconGridSize * zoomFactor
        gridLayout = NSCollectionViewGridLayout()
        gridLayout.maximumNumberOfColumns = 0
        gridLayout.minimumItemSize = NSSize(width: size, height: size + 36)
        gridLayout.maximumItemSize = NSSize(width: size + 16, height: size + 44)
        gridLayout.margins = NSEdgeInsets(
            top: 12,
            left: PreviewTheme.contentInset,
            bottom: 12,
            right: PreviewTheme.contentInset
        )
        collectionView.collectionViewLayout = gridLayout
        collectionView.reloadData()
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        displayedItems.count
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
        let item = collectionView.makeItem(
            withIdentifier: FolderIconItem.identifier,
            for: indexPath
        ) as! FolderIconItem

        if displayedItems.indices.contains(indexPath.item) {
            let fileItem = displayedItems[indexPath.item]
            item.configure(
                with: fileItem,
                textSize: textSize,
                iconSize: textSize.iconGridSize * 0.55 * zoomFactor,
                gitStatus: gitStatusProvider?(fileItem)
            )
        }

        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        notifySelectionChanged()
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

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        // Keep preview visible until another item is selected.
    }

    func openItem(at windowPoint: NSPoint) {
        let point = convert(windowPoint, from: nil)
        guard bounds.contains(point) else { return }

        let pointInCollection = collectionView.convert(windowPoint, from: nil)
        guard let indexPath = collectionView.indexPathForItem(at: pointInCollection),
              displayedItems.indices.contains(indexPath.item) else { return }

        openItem(at: indexPath)
    }

    var keyboardView: NSView { collectionView }

    var selectedItem: FileItem? {
        selectedItems.last
    }

    var selectedItems: [FileItem] {
        collectionView.selectionIndexPaths
            .compactMap(\.item)
            .filter { displayedItems.indices.contains($0) }
            .sorted()
            .map { displayedItems[$0] }
    }

    func moveSelection(vertically delta: Int) {
        moveSelection(by: delta * columnCount())
    }

    func moveSelection(horizontally delta: Int) {
        moveSelection(by: delta)
    }

    private func moveSelection(by step: Int) {
        guard !displayedItems.isEmpty, step != 0 else { return }
        let current = collectionView.selectionIndexPaths.first?.item ?? -1
        let next: Int
        if current < 0 {
            next = step > 0 ? 0 : displayedItems.count - 1
        } else {
            next = min(max(current + step, 0), displayedItems.count - 1)
        }
        guard next != current else { return }
        let indexPath = IndexPath(item: next, section: 0)
        collectionView.selectItems(at: [indexPath], scrollPosition: [.centeredVertically, .nearestHorizontalEdge])
        notifySelectionChanged()
    }

    private func columnCount() -> Int {
        let itemWidth = max(gridLayout.minimumItemSize.width, 1)
        let spacing = gridLayout.minimumInteritemSpacing
        let available = max(1, collectionView.bounds.width - gridLayout.margins.left - gridLayout.margins.right)
        return max(1, Int((available + spacing) / (itemWidth + spacing)))
    }

    func openSelectedItem() {
        guard let indexPath = collectionView.selectionIndexPaths.first else { return }
        openItem(at: indexPath)
    }

    private func openItem(at indexPath: IndexPath) {
        guard displayedItems.indices.contains(indexPath.item) else { return }
        let item = displayedItems[indexPath.item]
        if item.isContainer {
            drillInto(item)
            return
        }
        FileItemLauncher.open(item)
    }

    private func drillInto(_ item: FileItem) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let children = FolderTreeModel.children(of: item)
            DispatchQueue.main.async {
                guard let self else { return }
                self.drillStack.append(DrillLevel(title: item.name, items: children, container: item))
                self.reloadDisplayed()
                self.onDrillStackChanged?()
                self.onItemSelected?(nil)
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let item = selectedItem ?? contextItem else { return }
        let selection = selectedItems.isEmpty ? [item] : selectedItems
        let built = FileItemActions.makeContextMenu(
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
            for item in built.items where item.title == "Extract…" {
                item.target = target
                item.action = extractAction
            }
        }
        for entry in built.items {
            built.removeItem(entry)
            menu.addItem(entry)
        }
        augmentUtilityMenu(menu)
    }

    private func augmentUtilityMenu(_ menu: NSMenu) {
        let selection = selectedItems.isEmpty ? (contextItem.map { [$0] } ?? []) : selectedItems
        if let action = contextCopySHA256Action, let host = contextMenuTarget {
            let canHash = selection.contains { !$0.isDirectory && !$0.isLoadMoreRow }
            if canHash {
                menu.addItem(.separator())
                let item = NSMenuItem(title: "Copy SHA-256", action: action, keyEquivalent: "")
                item.target = host
                menu.addItem(item)
            }
        }
        if let action = contextCompressZipAction, let host = contextMenuTarget {
            let compressible = selection.filter { !$0.isLoadMoreRow }
            if !compressible.isEmpty {
                menu.addItem(.separator())
                let item = NSMenuItem(title: "Compress to Zip…", action: action, keyEquivalent: "")
                item.target = host
                menu.addItem(item)
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let pointInCollection = collectionView.convert(event.locationInWindow, from: nil)
        if let indexPath = collectionView.indexPathForItem(at: pointInCollection),
           displayedItems.indices.contains(indexPath.item) {
            collectionView.selectItems(at: [indexPath], scrollPosition: [])
            contextItem = displayedItems[indexPath.item]
            onItemSelected?(contextItem)
        }
        return collectionView.menu
    }

    @objc private func contextCopyPath() {
        let items = selectedItems.isEmpty ? (contextItem.map { [$0] } ?? []) : selectedItems
        FileItemActions.copyPaths(for: items)
    }

    @objc private func contextReveal() {
        let items = selectedItems.isEmpty ? (contextItem.map { [$0] } ?? []) : selectedItems
        _ = FileItemActions.revealOnDisk(items: items)
    }

    @objc private func contextOpen() {
        openSelectedItem()
    }

    @objc private func contextOpenWith(_ sender: Any?) {
        if let menuItem = sender as? NSMenuItem,
           let bundleID = menuItem.representedObject as? String,
           let item = selectedItem ?? contextItem {
            FileItemActions.openWith(bundleID: bundleID, item: item)
            return
        }
        guard let item = selectedItem ?? contextItem else { return }
        FileItemActions.openWith(item, from: self)
    }

    @objc private func contextOpenInTerminal() {
        guard let item = selectedItem ?? contextItem else { return }
        FileItemActions.openInTerminal(item)
    }

    @objc private func contextOpenInEditor() {
        guard let item = selectedItem ?? contextItem else { return }
        FileItemActions.openInEditor(item)
    }

    func reloadGitBadges() {
        collectionView.reloadData()
    }

    var displayedItemNames: [String] {
        displayedItems.map(\.name)
    }

    var typeAheadSelectedIndex: Int? {
        collectionView.selectionIndexPaths.sorted(by: { $0.item < $1.item }).last?.item
    }

    func selectItem(at index: Int) {
        guard displayedItems.indices.contains(index) else { return }
        let indexPath = IndexPath(item: index, section: 0)
        collectionView.selectItems(at: [indexPath], scrollPosition: .centeredVertically)
        notifySelectionChanged()
    }

    func selectFileItem(_ item: FileItem) {
        guard let index = displayedItems.firstIndex(where: { $0.id == item.id }) else { return }
        selectItem(at: index)
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        pasteboardWriterForItemAt indexPath: IndexPath
    ) -> NSPasteboardWriting? {
        guard displayedItems.indices.contains(indexPath.item) else { return nil }
        let item = displayedItems[indexPath.item]
        guard collectionView.selectionIndexPaths.contains(indexPath) else { return nil }
        return FileItemDragSupport.pasteboardWriter(for: item)
    }
}

final class FolderIconItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FolderIconItem")

    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let gitBadge = NSTextField(labelWithString: "")
    private var iconWidthConstraint: NSLayoutConstraint?
    private var iconHeightConstraint: NSLayoutConstraint?

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = PreviewTheme.cornerRadius

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.maximumNumberOfLines = 2

        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.alignment = .center
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.maximumNumberOfLines = 1

        gitBadge.translatesAutoresizingMaskIntoConstraints = false
        gitBadge.font = .systemFont(ofSize: 8, weight: .bold)
        gitBadge.alignment = .center
        gitBadge.wantsLayer = true
        gitBadge.layer?.cornerRadius = 3
        gitBadge.layer?.masksToBounds = true
        gitBadge.isHidden = true

        view.addSubview(iconView)
        view.addSubview(nameLabel)
        view.addSubview(detailLabel)
        view.addSubview(gitBadge)

        iconWidthConstraint = iconView.widthAnchor.constraint(equalToConstant: 48)
        iconHeightConstraint = iconView.heightAnchor.constraint(equalToConstant: 48)

        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            iconView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            iconWidthConstraint!,
            iconHeightConstraint!,

            nameLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 6),
            nameLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            nameLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),

            detailLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            detailLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            detailLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            detailLabel.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -4),

            gitBadge.topAnchor.constraint(equalTo: iconView.topAnchor, constant: -2),
            gitBadge.trailingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            gitBadge.widthAnchor.constraint(equalToConstant: 14),
            gitBadge.heightAnchor.constraint(equalToConstant: 14)
        ])
    }

    func configure(with item: FileItem, textSize: PreviewTextSize, iconSize: CGFloat, gitStatus: GitEntryStatus? = nil) {
        nameLabel.font = PreviewTheme.captionFont(size: textSize)
        nameLabel.stringValue = item.name

        let dimensions = item.formattedDimensions
        if dimensions != "--" {
            detailLabel.font = .systemFont(ofSize: textSize.pointSize - 2)
            detailLabel.textColor = .secondaryLabelColor
            detailLabel.stringValue = dimensions
            detailLabel.isHidden = false
        } else {
            detailLabel.isHidden = true
        }

        iconWidthConstraint?.constant = iconSize
        iconHeightConstraint?.constant = iconSize
        iconView.image = FileIconCache.shared.icon(for: item)

        if let gitStatus {
            gitBadge.isHidden = false
            gitBadge.stringValue = gitStatus.badgeLetter
            gitBadge.textColor = GitStatusBadgeColors.foreground(for: gitStatus)
            gitBadge.backgroundColor = GitStatusBadgeColors.background(for: gitStatus)
        } else {
            gitBadge.isHidden = true
        }

        var label = item.name
        if dimensions != "--" {
            label += ", \(dimensions)"
        }
        if let gitStatus {
            label += ", git status \(gitStatus.badgeLetter)"
        }
        view.setAccessibilityElement(true)
        view.setAccessibilityLabel(label)
        view.setAccessibilityRole(.button)
        view.setAccessibilityHelp(item.isContainer ? "Double-click to open folder" : "Click to preview")
        gitBadge.setAccessibilityHidden(gitStatus == nil)
        if let gitStatus {
            gitBadge.setAccessibilityLabel("Git status \(gitStatus.badgeLetter)")
        }
    }

    override var isSelected: Bool {
        didSet {
            view.layer?.backgroundColor = isSelected
                ? PreviewTheme.rowSelectionFill.cgColor
                : NSColor.clear.cgColor
            view.layer?.cornerRadius = PreviewTheme.cornerRadius
        }
    }
}

private final class KeyboardCollectionView: NSCollectionView {
    var onKeyDown: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true { return }
        super.keyDown(with: event)
    }
}
