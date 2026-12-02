import AppKit
import AVFoundation
import QuickLookThumbnailing
import UniformTypeIdentifiers

final class ThumbnailProvider {
    static let shared = ThumbnailProvider()

    private var cache = NSCache<NSURL, NSImage>()
    private var archiveCache = NSCache<NSString, NSImage>()
    private var folderCoverCache = NSCache<NSURL, NSImage>()
    private let queue = DispatchQueue(label: "com.folderpreview.thumbnails", qos: .utility, attributes: .concurrent)
    private let slots = DispatchSemaphore(value: 3)
    private let scale: CGFloat

    private init() {
        cache.countLimit = 200
        archiveCache.countLimit = 200
        folderCoverCache.countLimit = 100
        scale = NSScreen.main?.backingScaleFactor ?? 2
    }

    func cachedThumbnail(for item: FileItem, size: CGFloat) -> NSImage? {
        if item.isDirectory {
            return folderCoverCache.object(forKey: item.url as NSURL)
        }
        if item.isArchiveEntry {
            return archiveCache.object(forKey: item.id as NSString)
        }
        return cache.object(forKey: item.url as NSURL)
    }

    func thumbnail(for item: FileItem, size: CGFloat, completion: @escaping (NSImage?) -> Void) {
        guard item.supportsThumbnail else {
            completion(nil)
            return
        }

        if let cached = cachedThumbnail(for: item, size: size) {
            completion(cached)
            return
        }

        if item.isDirectory {
            folderCover(for: item, size: size, completion: completion)
            return
        }

        if item.isArchiveEntry {
            thumbnailForArchiveEntry(item, size: size, completion: completion)
            return
        }

        if isMovie(item) {
            movieThumbnail(at: item.url, size: size, completion: completion)
            return
        }

        thumbnail(for: item.url, size: size, completion: completion)
    }

    private func isMovie(_ item: FileItem) -> Bool {
        let ext = URL(fileURLWithPath: item.name).pathExtension.lowercased()
        if ["mp4", "mov", "m4v", "avi", "mkv"].contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .movie)
    }

    private func folderCover(for item: FileItem, size: CGFloat, completion: @escaping (NSImage?) -> Void) {
        let key = item.url as NSURL
        queue.async {
            self.slots.wait()

            let children = (try? FileManager.default.contentsOfDirectory(
                at: item.url,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            let imageURL = children.first { url in
                guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
                return type.conforms(to: .image)
            }

            guard let imageURL else {
                self.slots.signal()
                DispatchQueue.main.async { completion(nil) }
                return
            }

            self.generateThumbnail(at: imageURL, size: size) { image in
                self.slots.signal()
                DispatchQueue.main.async {
                    if let image {
                        self.folderCoverCache.setObject(image, forKey: key)
                    }
                    completion(image)
                }
            }
        }
    }

    private func movieThumbnail(at url: URL, size: CGFloat, completion: @escaping (NSImage?) -> Void) {
        let key = url as NSURL
        queue.async {
            self.slots.wait()
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: size * self.scale, height: size * self.scale)
            let time = CMTime(seconds: 0.5, preferredTimescale: 600)
            do {
                let cgImage = try generator.copyCGImage(at: time, actualTime: nil)
                let image = NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
                self.slots.signal()
                DispatchQueue.main.async {
                    self.cache.setObject(image, forKey: key)
                    completion(image)
                }
            } catch {
                self.slots.signal()
                self.generateThumbnail(at: url, size: size) { image in
                    DispatchQueue.main.async {
                        if let image {
                            self.cache.setObject(image, forKey: key)
                        }
                        completion(image)
                    }
                }
            }
        }
    }

    func thumbnail(for url: URL, size: CGFloat, completion: @escaping (NSImage?) -> Void) {
        let key = url as NSURL
        if let cached = cache.object(forKey: key) {
            completion(cached)
            return
        }

        queue.async {
            self.slots.wait()
            self.generateThumbnail(at: url, size: size) { image in
                self.slots.signal()
                DispatchQueue.main.async {
                    if let image {
                        self.cache.setObject(image, forKey: key)
                    }
                    completion(image)
                }
            }
        }
    }

    func cancelAll() {
        cache.removeAllObjects()
        archiveCache.removeAllObjects()
    }

    private func thumbnailForArchiveEntry(
        _ item: FileItem,
        size: CGFloat,
        completion: @escaping (NSImage?) -> Void
    ) {
        let key = item.id as NSString

        queue.async {
            self.slots.wait()
            let ext = URL(fileURLWithPath: item.name).pathExtension.lowercased()
            if let type = UTType(filenameExtension: ext), type.conforms(to: .image),
               let data = ArchiveContentLoader.extractEntryData(from: item.url, path: item.relativePath),
               !data.isEmpty,
               let source = NSImage(data: data) {
                let image = self.scaledImage(source, to: size)
                self.slots.signal()
                DispatchQueue.main.async {
                    self.archiveCache.setObject(image, forKey: key)
                    completion(image)
                }
                return
            }

            guard let tempURL = ArchiveContentLoader.extractEntryToTempFile(
                from: item.url,
                path: item.relativePath,
                filename: item.name
            ) else {
                self.slots.signal()
                DispatchQueue.main.async { completion(nil) }
                return
            }

            self.generateThumbnail(at: tempURL, size: size) { image in
                self.slots.signal()
                try? FileManager.default.removeItem(at: tempURL)
                DispatchQueue.main.async {
                    if let image {
                        self.archiveCache.setObject(image, forKey: key)
                    }
                    completion(image)
                }
            }
        }
    }

    private func generateThumbnail(at url: URL, size: CGFloat, completion: @escaping (NSImage?) -> Void) {
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: size, height: size),
            scale: scale,
            representationTypes: .thumbnail
        )

        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            guard let cgImage = representation?.cgImage else {
                completion(nil)
                return
            }
            completion(NSImage(cgImage: cgImage, size: NSSize(width: size, height: size)))
        }
    }

    private func scaledImage(_ image: NSImage, to size: CGFloat) -> NSImage {
        let target = NSSize(width: size, height: size)
        let scaled = NSImage(size: target)
        scaled.lockFocus()
        image.draw(
            in: NSRect(origin: .zero, size: target),
            from: .zero,
            operation: .copy,
            fraction: 1,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high]
        )
        scaled.unlockFocus()
        return scaled
    }
}
