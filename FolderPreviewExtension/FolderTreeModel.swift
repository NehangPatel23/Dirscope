import Foundation

struct DisplayRow: Identifiable {
    let item: FileItem
    let depth: Int
    let isExpanded: Bool

    var id: String { item.id }
}

final class FolderTreeModel {
    private(set) var rootItems: [FileItem] = []
    private(set) var displayRows: [DisplayRow] = []

    private var expandedIDs: Set<String> = []
    private var childrenByID: [String: [FileItem]] = [:]
    private var nameFilter: String = ""
    private var smartFilter: PreviewSmartFilter = .all
    private var tagFilter: String = ""
    private var duplicateItemIDs: Set<String>?
    private let folderMatches = FolderMatchIndex()

    /// Called on the main thread when a background scan finds folders with nothing the kind or
    /// tag filter shows. `displayRows` still lists them until `dropRuledOutFolders()` is called.
    var onFoldersRuledOut: (() -> Void)? {
        get { folderMatches.onFoldersRuledOut }
        set { folderMatches.onFoldersRuledOut = newValue }
    }

    private let maxExpandDepth = 7

    func dropRuledOutFolders() {
        rebuildDisplayRows()
    }

    func setRootItems(_ items: [FileItem]) {
        rootItems = items
        expandedIDs.removeAll()
        childrenByID.removeAll()
        folderMatches.reset()
        rebuildDisplayRows()
    }

    /// Updates root listing while preserving expansion and loaded children (e.g. dimension backfill).
    func replaceRootItems(_ items: [FileItem]) {
        rootItems = items
        rebuildDisplayRows()
    }

    /// Case-insensitive name substring filter. Empty string shows the full tree.
    func setNameFilter(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != nameFilter else { return }
        nameFilter = trimmed
        rebuildDisplayRows()
    }

    func setSmartFilter(_ filter: PreviewSmartFilter) {
        guard filter != smartFilter else { return }
        smartFilter = filter
        folderMatches.setFilters(smartFilter: smartFilter, tagFilter: tagFilter)
        rebuildDisplayRows()
    }

    func setTagFilter(_ filter: String) {
        guard filter != tagFilter else { return }
        tagFilter = filter
        folderMatches.setFilters(smartFilter: smartFilter, tagFilter: tagFilter)
        rebuildDisplayRows()
    }

    func setDuplicateItemFilter(_ ids: Set<String>?) {
        duplicateItemIDs = ids
        if ids != nil {
            expandedIDs.removeAll()
            childrenByID.removeAll()
        }
        rebuildDisplayRows()
    }

    func updateItem(id: String, transform: (FileItem) -> FileItem) -> Bool {
        var changed = false

        func mapItems(_ items: [FileItem]) -> [FileItem] {
            items.map { item in
                if item.id == id {
                    changed = true
                    return transform(item)
                }
                return item
            }
        }

        rootItems = mapItems(rootItems)
        for key in Array(childrenByID.keys) {
            childrenByID[key] = mapItems(childrenByID[key] ?? [])
        }
        if changed { rebuildDisplayRows() }
        return changed
    }

    func collapseAll() {
        expandedIDs.removeAll()
        rebuildDisplayRows()
    }

    func children(for itemID: String) -> [FileItem]? {
        childrenByID[itemID]
    }

    /// Expands containers that were loaded off the main thread.
    func installPreloadedChildren(_ children: [String: [FileItem]]) {
        guard !children.isEmpty else { return }
        for (id, kids) in children {
            childrenByID[id] = kids
            expandedIDs.insert(id)
        }
        rebuildDisplayRows()
    }

    func isExpanded(_ itemID: String) -> Bool {
        expandedIDs.contains(itemID)
    }

    enum Toggle {
        case updated
        case needsChildren(FileItem)
    }

    /// Collapses immediately. Expanding a folder whose children are not loaded yet
    /// returns `.needsChildren` so the caller can read the disk off the main thread.
    func toggleFolder(itemID: String) -> Toggle? {
        guard let parentRow = displayRows.firstIndex(where: { $0.item.id == itemID }) else { return nil }

        let row = displayRows[parentRow]
        guard row.item.isContainer, !row.item.isLoadMoreRow else { return nil }

        if expandedIDs.contains(itemID) {
            collapse(itemID: itemID)
            rebuildDisplayRows()
            return .updated
        }

        guard row.depth < maxExpandDepth else { return nil }

        if childrenByID[itemID] == nil {
            return .needsChildren(row.item)
        }

        expandedIDs.insert(itemID)
        rebuildDisplayRows()
        return .updated
    }

    func completeExpansion(of itemID: String, children: [FileItem]) {
        childrenByID[itemID] = children
        expandedIDs.insert(itemID)
        rebuildDisplayRows()
    }

    /// Reads descendant listings without touching model state. Safe to call off the main thread.
    static func preloadedChildren(of items: [FileItem], depth: Int = 0) -> [String: [FileItem]] {
        guard PreviewSettings.expandChildFolders, depth < PreviewSettings.folderDepth else { return [:] }
        var result: [String: [FileItem]] = [:]
        for item in items where item.isContainer {
            let loaded = children(of: item)
            let count = loaded.filter { !$0.isLoadMoreRow }.count
            guard PartialListingStore.shouldPreloadExpansion(itemCount: count) else { continue }
            result[item.id] = loaded
            let nested = preloadedChildren(of: loaded, depth: depth + 1)
            for (id, value) in nested {
                result[id] = value
            }
        }
        return result
    }

    static func children(of item: FileItem) -> [FileItem] {
        let children: [FileItem]
        if item.isBrowsableArchive && item.isArchiveEntry {
            guard let nestedArchive = ArchiveContentLoader.extractEntryToTempFile(
                from: item.url,
                path: item.relativePath,
                filename: item.name
            ) else {
                return []
            }
            children = ArchiveContentLoader.loadContents(of: nestedArchive)
        } else if item.isArchiveEntry {
            children = ArchiveContentLoader.loadChildren(in: item.url, relativePath: item.relativePath)
        } else if item.isBrowsableArchive {
            children = ArchiveContentLoader.loadContents(of: item.url)
        } else {
            children = FolderContentLoader.loadImmediateChildren(of: item.url)
        }
        return FolderContentLoader.sorted(children)
    }

    func applySort() {
        rootItems = FolderContentLoader.sorted(rootItems.filter { !$0.isLoadMoreRow })
        for id in Array(childrenByID.keys) {
            childrenByID[id] = FolderContentLoader.sorted(childrenByID[id]?.filter { !$0.isLoadMoreRow } ?? [])
        }
        rebuildDisplayRows()
    }

    enum LoadMoreResult {
        case childrenUpdated
        case rootUpdated([FileItem])
    }

    func appendNextPage(forLoadMore item: FileItem) -> LoadMoreResult? {
        guard let context = item.listingContext else { return nil }

        switch context {
        case .rootFolder, .archiveRoot:
            rootItems = PartialListingStore.nextPage(context: context, current: rootItems)
            rebuildDisplayRows()
            return .rootUpdated(rootItems)
        case .nestedFolder(let folderURL):
            let key = folderURL.path
            let current = childrenByID[key] ?? []
            childrenByID[key] = PartialListingStore.nextPage(context: context, current: current)
            rebuildDisplayRows()
            return .childrenUpdated
        case .archiveFolder(let archive, let relativePath):
            let key = "\(archive.path)|\(relativePath)"
            let current = childrenByID[key] ?? []
            childrenByID[key] = PartialListingStore.nextPage(context: context, current: current)
            rebuildDisplayRows()
            return .childrenUpdated
        }
    }

    var allVisibleItems: [FileItem] {
        displayRows.map(\.item).filter { !$0.isLoadMoreRow }
    }

    private func collapse(itemID: String) {
        expandedIDs.remove(itemID)

        for id in Array(expandedIDs) where id.hasPrefix(itemID + "/") {
            expandedIDs.remove(id)
            childrenByID.removeValue(forKey: id)
        }
    }

    private func rebuildDisplayRows() {
        var rows: [DisplayRow] = []
        let filter = nameFilter

        if let duplicateItemIDs {
            for item in rootItems where duplicateItemIDs.contains(item.id) {
                rows.append(DisplayRow(item: item, depth: 0, isExpanded: false))
            }
            displayRows = rows
            return
        }

        let kindOrTagFiltering = folderMatches.isFiltering
        var containerAnswers: [String: Bool] = [:]

        func matchesSmartFilter(_ item: FileItem) -> Bool {
            smartFilter.matches(item) && TagFilter.matches(item, filter: tagFilter)
        }

        /// A folder or archive stays under a kind or tag filter only while it can lead to a match.
        /// A folder that has not been scanned yet stays until its scan says otherwise.
        /// Archive files are not scanned, so they count only through contents that are already loaded.
        func containerHoldsMatch(_ item: FileItem) -> Bool {
            if let known = containerAnswers[item.id] { return known }
            let answer: Bool
            if matchesSmartFilter(item) {
                answer = true
            } else if item.isDirectory {
                answer = folderMatches.holdsMatch(item) ?? true
            } else {
                answer = childrenByID[item.id]?.contains { child in
                    guard !child.isLoadMoreRow else { return false }
                    return child.isContainer ? containerHoldsMatch(child) : matchesSmartFilter(child)
                } ?? false
            }
            containerAnswers[item.id] = answer
            return answer
        }

        func matches(_ item: FileItem) -> Bool {
            if !filter.isEmpty,
               item.name.range(of: filter, options: [.caseInsensitive, .diacriticInsensitive]) == nil {
                return false
            }
            if item.isContainer {
                return !kindOrTagFiltering || containerHoldsMatch(item)
            }
            return matchesSmartFilter(item)
        }

        func itemOrDescendantMatches(_ item: FileItem) -> Bool {
            if matches(item) { return true }
            guard !filter.isEmpty, item.isContainer, let children = childrenByID[item.id] else { return false }
            return children.contains { itemOrDescendantMatches($0) }
        }

        func appendItems(_ items: [FileItem], depth: Int) {
            for item in items {
                if item.isLoadMoreRow {
                    rows.append(DisplayRow(item: item, depth: depth, isExpanded: false))
                    continue
                }
                guard itemOrDescendantMatches(item) else { continue }

                let expanded = item.isContainer && expandedIDs.contains(item.id)
                rows.append(DisplayRow(item: item, depth: depth, isExpanded: expanded))

                if expanded, let children = childrenByID[item.id] {
                    appendItems(children, depth: depth + 1)
                }
            }
        }

        appendItems(rootItems, depth: 0)
        displayRows = rows
        folderMatches.scanPending()
    }
}
