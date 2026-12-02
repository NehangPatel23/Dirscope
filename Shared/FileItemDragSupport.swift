import AppKit
import UniformTypeIdentifiers

/// Pasteboard writers for dragging files and archive entries out of the preview.
enum FileItemDragSupport {
    static var draggedTypes: [NSPasteboard.PasteboardType] {
        [.fileURL]
    }

    static func pasteboardWriter(for item: FileItem) -> NSPasteboardWriting? {
        guard !item.isLoadMoreRow, !item.isDirectory else { return nil }

        if item.isArchiveEntry {
            guard let url = ArchiveContentLoader.extractEntryForExternalOpen(
                from: item.url,
                path: item.relativePath,
                filename: item.name
            ) else {
                return nil
            }
            return url as NSURL
        }

        if item.isBrowsableArchive || FileManager.default.isReadableFile(atPath: item.url.path) {
            return item.url as NSURL
        }

        return nil
    }

    static func pasteboardWriters(for items: [FileItem]) -> [NSPasteboardWriting] {
        items.compactMap { pasteboardWriter(for: $0) }
    }
}