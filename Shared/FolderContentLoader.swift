import Foundation
import ImageIO
import UniformTypeIdentifiers

enum FolderContentLoader {
    private static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey,
        .fileSizeKey,
        .contentModificationDateKey,
        .creationDateKey,
        .contentAccessDateKey,
        .addedToDirectoryDateKey,
        .isSymbolicLinkKey,
        .tagNamesKey,
        URLResourceKey("NSURLOwnerAccountNameKey")
    ]

    /// Loads only the immediate children of a folder. Used for interactive tree expansion.
    static func loadImmediateChildren(of folderURL: URL) -> [FileItem] {
        let items = sorted(loadSingleDirectory(folderURL, pathPrefix: ""))
        return PartialListingStore.makePage(fullListing: items, context: .nestedFolder(folderURL))
    }

    static func loadContents(of folderURL: URL) -> [FileItem] {
        let items = sorted(loadSingleDirectory(folderURL, pathPrefix: ""))
        return PartialListingStore.makePage(fullListing: items, context: .rootFolder(folderURL))
    }

    static func sorted(_ items: [FileItem]) -> [FileItem] {
        guard let column = PreviewColumn(rawValue: PreviewSettings.sortColumnID),
              let sortColumn = PreviewSortColumn(previewColumn: column) else {
            return defaultSorted(items)
        }

        let ascending = PreviewSettings.sortAscending
        return items.sorted { lhs, rhs in
            let result = sortColumn.compare(lhs, rhs)
            if result == .orderedSame {
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            return ascending ? result == .orderedAscending : result == .orderedDescending
        }
    }

    private static func directoryOptions() -> FileManager.DirectoryEnumerationOptions {
        PreviewSettings.showHiddenFiles ? [] : [.skipsHiddenFiles]
    }

    private static func loadSingleDirectory(_ folderURL: URL, pathPrefix: String) -> [FileItem] {
        let keys = Set(resourceKeys)
        let urls = directoryContents(of: folderURL)
        return urls.compactMap { url -> FileItem? in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            let relative = pathPrefix.isEmpty ? url.lastPathComponent : "\(pathPrefix)/\(url.lastPathComponent)"
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let owner = (values.allValues[URLResourceKey("NSURLOwnerAccountNameKey")] as? String)
                ?? (attrs?[.ownerAccountName] as? String)
            let permissions = attrs?[.posixPermissions] as? Int
            return FileItem.from(
                url: url,
                resourceValues: values,
                relativePath: relative,
                ownerAccountName: owner,
                posixPermissions: permissions
            )
        }
    }

    private static func directoryContents(of folderURL: URL) -> [URL] {
        if let urls = try? FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: resourceKeys,
            options: directoryOptions()
        ) {
            return urls
        }

        var items: [URL] = []
        var coordinatorError: NSError?
        NSFileCoordinator().coordinate(
            readingItemAt: folderURL,
            options: [.withoutChanges],
            error: &coordinatorError
        ) { readURL in
            items = (try? FileManager.default.contentsOfDirectory(
                at: readURL,
                includingPropertiesForKeys: resourceKeys,
                options: directoryOptions()
            )) ?? []
        }
        return items
    }

    private static func defaultSorted(_ items: [FileItem]) -> [FileItem] {
        items.sorted { lhs, rhs in
            if PreviewSettings.keepFoldersOnTop, lhs.isContainer != rhs.isContainer {
                return lhs.isContainer && !rhs.isContainer
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    struct ImagePixelDimensions {
        let width: Int
        let height: Int
    }

    static func itemsWithImageDimensions(_ items: [FileItem]) -> [FileItem] {
        items.map { item in
            guard !item.isDirectory, item.pixelWidth == nil, item.pixelHeight == nil else { return item }
            guard let dimensions = imagePixelDimensions(for: item.url) else { return item }
            return item.withPixelDimensions(width: dimensions.width, height: dimensions.height)
        }
    }

    static func imagePixelDimensions(for url: URL) -> ImagePixelDimensions? {
        let ext = url.pathExtension
        guard let type = UTType(filenameExtension: ext), type.conforms(to: .image) else { return nil }
        guard type.identifier != "public.svg-image" else { return nil }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }

        let width = integerProperty(properties, kCGImagePropertyPixelWidth)
        let height = integerProperty(properties, kCGImagePropertyPixelHeight)
        guard let width, let height, width > 0, height > 0 else { return nil }
        return ImagePixelDimensions(width: width, height: height)
    }

    private static func integerProperty(_ properties: [CFString: Any], _ key: CFString) -> Int? {
        switch properties[key] {
        case let value as Int: return value
        case let value as NSNumber: return value.intValue
        default: return nil
        }
    }
}