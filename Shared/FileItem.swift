import Foundation
import UniformTypeIdentifiers

struct FileItem: Identifiable, Hashable {
    let url: URL
    let name: String
    let isDirectory: Bool
    let size: Int64?
    let modificationDate: Date?
    let creationDate: Date?
    let contentAccessDate: Date?
    let addedToDirectoryDate: Date?
    let kind: String
    let relativePath: String
    let pixelWidth: Int?
    let pixelHeight: Int?
    let tagNames: [String]?
    let ownerAccountName: String?
    let posixPermissions: Int?
    let isSymbolicLink: Bool
    let symlinkTarget: String?
    let isArchiveEntry: Bool
    let listingContext: PartialListingContext?
    let folderSizePending: Bool

    var id: String {
        if let listingContext, isLoadMoreRow {
            return "load-more|\(listingContext.cacheKey)"
        }
        return isArchiveEntry ? "\(url.path)|\(relativePath)" : url.path
    }

    var isLoadMoreRow: Bool { listingContext != nil }

    init(
        url: URL,
        name: String,
        isDirectory: Bool,
        size: Int64?,
        modificationDate: Date?,
        creationDate: Date?,
        contentAccessDate: Date? = nil,
        addedToDirectoryDate: Date? = nil,
        kind: String,
        relativePath: String = "",
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        tagNames: [String]? = nil,
        ownerAccountName: String? = nil,
        posixPermissions: Int? = nil,
        isSymbolicLink: Bool = false,
        symlinkTarget: String? = nil,
        isArchiveEntry: Bool = false,
        listingContext: PartialListingContext? = nil,
        folderSizePending: Bool = false
    ) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modificationDate = modificationDate
        self.creationDate = creationDate
        self.contentAccessDate = contentAccessDate
        self.addedToDirectoryDate = addedToDirectoryDate
        self.kind = kind
        self.relativePath = relativePath.isEmpty ? name : relativePath
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.tagNames = tagNames
        self.ownerAccountName = ownerAccountName
        self.posixPermissions = posixPermissions
        self.isSymbolicLink = isSymbolicLink
        self.symlinkTarget = symlinkTarget
        self.isArchiveEntry = isArchiveEntry
        self.listingContext = listingContext
        self.folderSizePending = folderSizePending
    }

    func withUpdatedSize(_ size: Int64?, pending: Bool) -> FileItem {
        FileItem(
            url: url,
            name: name,
            isDirectory: isDirectory,
            size: size,
            modificationDate: modificationDate,
            creationDate: creationDate,
            contentAccessDate: contentAccessDate,
            addedToDirectoryDate: addedToDirectoryDate,
            kind: kind,
            relativePath: relativePath,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            tagNames: tagNames,
            ownerAccountName: ownerAccountName,
            posixPermissions: posixPermissions,
            isSymbolicLink: isSymbolicLink,
            symlinkTarget: symlinkTarget,
            isArchiveEntry: isArchiveEntry,
            listingContext: listingContext,
            folderSizePending: pending
        )
    }

    func withPixelDimensions(width: Int?, height: Int?) -> FileItem {
        FileItem(
            url: url,
            name: name,
            isDirectory: isDirectory,
            size: size,
            modificationDate: modificationDate,
            creationDate: creationDate,
            contentAccessDate: contentAccessDate,
            addedToDirectoryDate: addedToDirectoryDate,
            kind: kind,
            relativePath: relativePath,
            pixelWidth: width,
            pixelHeight: height,
            tagNames: tagNames,
            ownerAccountName: ownerAccountName,
            posixPermissions: posixPermissions,
            isSymbolicLink: isSymbolicLink,
            symlinkTarget: symlinkTarget,
            isArchiveEntry: isArchiveEntry,
            listingContext: listingContext,
            folderSizePending: folderSizePending
        )
    }

    static func loadMore(context: PartialListingContext, loadedCount: Int, totalCount: Int) -> FileItem {
        let parentURL: URL
        switch context {
        case .rootFolder(let url), .nestedFolder(let url):
            parentURL = url
        case .archiveRoot(let url):
            parentURL = url
        case .archiveFolder(let archive, _):
            parentURL = archive
        }

        let remaining = max(0, totalCount - loadedCount)
        let name = remaining > 0 ? "Load more… (\(remaining) remaining)" : "Load more…"
        return FileItem(
            url: parentURL,
            name: name,
            isDirectory: false,
            size: nil,
            modificationDate: nil,
            creationDate: nil,
            kind: "More",
            relativePath: "",
            isArchiveEntry: false,
            listingContext: context
        )
    }

    var formattedSize: String {
        if folderSizePending { return "…" }
        guard let size else { return isDirectory && !isArchiveEntry ? "…" : "--" }
        return Self.byteFormatter.string(fromByteCount: size)
    }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    var formattedDateModified: String { formatted(date: modificationDate) }
    var formattedDateCreated: String { formatted(date: creationDate) }
    var formattedDateLastOpened: String { formatted(date: contentAccessDate) }
    var formattedDateAdded: String { formatted(date: addedToDirectoryDate) }

    var formattedDimensions: String {
        guard let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 else { return "--" }
        return "\(pixelWidth) × \(pixelHeight)"
    }

    /// A `.zip` (or other supported archive) sitting inside a normal folder.
    var isBrowsableArchive: Bool {
        guard !isDirectory else { return false }
        return ArchiveContentLoader.isArchive(URL(fileURLWithPath: name))
    }

    /// Folders and archives that can be expanded in the list.
    var isContainer: Bool {
        guard !isLoadMoreRow else { return false }
        return isDirectory || isBrowsableArchive
    }

    private var previewFileExtension: String {
        let ext = URL(fileURLWithPath: name).pathExtension
        if !ext.isEmpty { return ext }
        return url.pathExtension
    }

    var supportsThumbnail: Bool {
        if isDirectory { return true }
        guard let type = UTType(filenameExtension: previewFileExtension) else { return false }
        return type.conforms(to: .image)
            || type.conforms(to: .pdf)
            || type.conforms(to: .movie)
            || type.conforms(to: .audiovisualContent) && type.conforms(to: .mpeg4Movie)
            || type.identifier == "public.svg-image"
            || ["mp4", "mov", "m4v", "avi", "mkv"].contains(previewFileExtension.lowercased())
    }

    func value(for column: PreviewColumn) -> String {
        switch column {
        case .preview: return ""
        case .name: return name
        case .dateModified: return formattedDateModified
        case .dateCreated: return formattedDateCreated
        case .dateLastOpened: return formattedDateLastOpened
        case .dateAdded: return formattedDateAdded
        case .size: return formattedSize
        case .kind: return kind
        case .dimensions: return formattedDimensions
        case .tags: return formattedTags
        case .owner: return formattedOwner
        case .permissions: return formattedPermissions
        case .symlink: return formattedSymlinkTarget
        }
    }

    var formattedTags: String {
        guard !isArchiveEntry else { return "--" }
        guard let tagNames, !tagNames.isEmpty else { return "--" }
        return tagNames.joined(separator: ", ")
    }

    var formattedOwner: String {
        guard !isArchiveEntry else { return "--" }
        guard let ownerAccountName, !ownerAccountName.isEmpty else { return "--" }
        return ownerAccountName
    }

    var formattedPermissions: String {
        guard !isArchiveEntry else { return "--" }
        guard let posixPermissions else { return "--" }
        return Self.formatPOSIXPermissions(posixPermissions)
    }

    var formattedSymlinkTarget: String {
        guard !isArchiveEntry else { return "--" }
        guard isSymbolicLink else { return "--" }
        guard let symlinkTarget, !symlinkTarget.isEmpty else { return "--" }
        return symlinkTarget
    }

    static func formatPOSIXPermissions(_ mode: Int) -> String {
        let permissions = mode & 0o777
        func triplet(_ shift: Int) -> String {
            let value = (permissions >> shift) & 7
            var text = ""
            text += (value & 4) != 0 ? "r" : "-"
            text += (value & 2) != 0 ? "w" : "-"
            text += (value & 1) != 0 ? "x" : "-"
            return text
        }
        return triplet(6) + triplet(3) + triplet(0)
    }

    private func formatted(date: Date?) -> String {
        guard let date else { return "--" }
        return Self.dateFormatter.string(from: date)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    static func from(
        url: URL,
        resourceValues: URLResourceValues,
        relativePath: String = "",
        ownerAccountName: String? = nil,
        posixPermissions: Int? = nil,
        probeImageDimensions: Bool = PreviewSettings.isColumnVisible(.dimensions)
    ) -> FileItem {
        var symlinkTarget: String?
        if resourceValues.isSymbolicLink == true {
            symlinkTarget = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)
        }

        var pixelWidth: Int?
        var pixelHeight: Int?
        if probeImageDimensions, resourceValues.isDirectory != true {
            let dimensions = FolderContentLoader.imagePixelDimensions(for: url)
            pixelWidth = dimensions?.width
            pixelHeight = dimensions?.height
        }

        return FileItem(
            url: url,
            name: url.lastPathComponent,
            isDirectory: resourceValues.isDirectory ?? false,
            size: resourceValues.fileSize.map { Int64($0) },
            modificationDate: resourceValues.contentModificationDate,
            creationDate: resourceValues.creationDate,
            contentAccessDate: resourceValues.contentAccessDate,
            addedToDirectoryDate: resourceValues.addedToDirectoryDate,
            kind: FileKindLabel.label(isDirectory: resourceValues.isDirectory ?? false, fileName: url.lastPathComponent),
            relativePath: relativePath.isEmpty ? url.lastPathComponent : relativePath,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            tagNames: resourceValues.tagNames,
            ownerAccountName: ownerAccountName,
            posixPermissions: posixPermissions,
            isSymbolicLink: resourceValues.isSymbolicLink ?? false,
            symlinkTarget: symlinkTarget
        )
    }
}

enum PreviewSortColumn: String {
    case name, dateModified, dateCreated, dateLastOpened, dateAdded, size, kind, dimensions
    case tags, owner, permissions, symlink

    init?(previewColumn: PreviewColumn) {
        switch previewColumn {
        case .name: self = .name
        case .dateModified: self = .dateModified
        case .dateCreated: self = .dateCreated
        case .dateLastOpened: self = .dateLastOpened
        case .dateAdded: self = .dateAdded
        case .size: self = .size
        case .kind: self = .kind
        case .dimensions: self = .dimensions
        case .tags: self = .tags
        case .owner: self = .owner
        case .permissions: self = .permissions
        case .symlink: self = .symlink
        case .preview: return nil
        }
    }

    func compare(_ lhs: FileItem, _ rhs: FileItem) -> ComparisonResult {
        if PreviewSettings.keepFoldersOnTop, lhs.isContainer != rhs.isContainer {
            return lhs.isContainer ? .orderedAscending : .orderedDescending
        }

        switch self {
        case .name:
            return lhs.name.localizedStandardCompare(rhs.name)
        case .dateModified:
            return (lhs.modificationDate ?? .distantPast).compare(rhs.modificationDate ?? .distantPast)
        case .dateCreated:
            return (lhs.creationDate ?? .distantPast).compare(rhs.creationDate ?? .distantPast)
        case .dateLastOpened:
            return (lhs.contentAccessDate ?? .distantPast).compare(rhs.contentAccessDate ?? .distantPast)
        case .dateAdded:
            return (lhs.addedToDirectoryDate ?? .distantPast).compare(rhs.addedToDirectoryDate ?? .distantPast)
        case .size:
            let left = lhs.size ?? 0
            let right = rhs.size ?? 0
            if left == right { return .orderedSame }
            return left < right ? .orderedAscending : .orderedDescending
        case .kind:
            return lhs.kind.localizedStandardCompare(rhs.kind)
        case .dimensions:
            let left = (lhs.pixelWidth ?? 0) * (lhs.pixelHeight ?? 0)
            let right = (rhs.pixelWidth ?? 0) * (rhs.pixelHeight ?? 0)
            if left == right { return .orderedSame }
            return left < right ? .orderedAscending : .orderedDescending
        case .tags:
            return lhs.formattedTags.localizedStandardCompare(rhs.formattedTags)
        case .owner:
            return lhs.formattedOwner.localizedStandardCompare(rhs.formattedOwner)
        case .permissions:
            return lhs.formattedPermissions.localizedStandardCompare(rhs.formattedPermissions)
        case .symlink:
            return lhs.formattedSymlinkTarget.localizedStandardCompare(rhs.formattedSymlinkTarget)
        }
    }
}

enum FileItemSummary {
    static func totalSize(of items: [FileItem]) -> Int64 {
        items.reduce(0) { partial, item in
            partial + (item.isDirectory ? 0 : (item.size ?? 0))
        }
    }

    static func formattedTotalSize(of items: [FileItem]) -> String {
        FileItem.byteCountString(totalSize(of: items))
    }
}

enum FileKindLabel {
    private static var cache: [String: String] = [:]
    private static let lock = NSLock()

    static func label(isDirectory: Bool, fileName: String) -> String {
        if isDirectory { return "Folder" }
        let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        lock.lock()
        if let cached = cache[ext] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let label: String
        if ext.isEmpty {
            label = "Document"
        } else if let type = UTType(filenameExtension: ext) {
            label = type.localizedDescription ?? ext.uppercased()
        } else {
            label = ext.uppercased()
        }

        lock.lock()
        cache[ext] = label
        lock.unlock()
        return label
    }
}

extension FileItem {
    static func byteCountString(_ size: Int64) -> String {
        byteFormatter.string(fromByteCount: size)
    }
}
