import Foundation

enum PartialListingContext: Hashable {
    case rootFolder(URL)
    case nestedFolder(URL)
    case archiveRoot(URL)
    case archiveFolder(archive: URL, relativePath: String)

    var cacheKey: String {
        switch self {
        case .rootFolder(let url):
            return "root|\(url.standardizedFileURL.path)"
        case .nestedFolder(let url):
            return "nested|\(url.standardizedFileURL.path)"
        case .archiveRoot(let url):
            return "archive-root|\(url.standardizedFileURL.path)"
        case .archiveFolder(let archive, let relativePath):
            return "archive|\(archive.standardizedFileURL.path)|\(relativePath)"
        }
    }
}

enum PartialListingStore {
    static let pageSize = 2_000
    static let preloadThreshold = 2_000

    private static var fullListings: [String: [FileItem]] = [:]
    private static let lock = NSLock()

    static func makePage(fullListing: [FileItem], context: PartialListingContext) -> [FileItem] {
        let sorted = FolderContentLoader.sorted(fullListing.filter { !$0.isLoadMoreRow })
        lock.lock()
        fullListings[context.cacheKey] = sorted
        lock.unlock()
        return pageSlice(from: sorted, context: context, offset: 0)
    }

    static func nextPage(context: PartialListingContext, current: [FileItem]) -> [FileItem] {
        lock.lock()
        let sorted = fullListings[context.cacheKey] ?? []
        lock.unlock()
        let offset = current.filter { !$0.isLoadMoreRow }.count
        return pageSlice(from: sorted, context: context, offset: offset)
    }

    static func shouldPreloadExpansion(itemCount: Int) -> Bool {
        itemCount <= preloadThreshold
    }

    private static func pageSlice(from sorted: [FileItem], context: PartialListingContext, offset: Int) -> [FileItem] {
        guard sorted.count > pageSize else { return sorted }
        let end = min(offset + pageSize, sorted.count)
        guard offset < end else { return sorted }
        var page = Array(sorted[offset..<end])
        if end < sorted.count {
            page.append(FileItem.loadMore(context: context, loadedCount: end, totalCount: sorted.count))
        }
        return page
    }
}