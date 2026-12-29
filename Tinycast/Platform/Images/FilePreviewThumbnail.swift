import AppKit
import Darwin
import QuickLookThumbnailing
import Synchronization

/// Content thumbnails for any file type — a poster frame, a PDF's page, else the type's icon.
enum FilePreviewThumbnail {
    private static let cache = ThumbnailCache(
        rowBytes: 8 * 1024 * 1024, previewBytes: 32 * 1024 * 1024)
    private static let scale: CGFloat = 2
    private static let maxStamps = 2048
    /// Latest known file stamp per path, refreshed off-main in `loadAsync`.
    private static let stamps = Mutex<[String: String]>([:])

    /// In-memory lookup only, so a stalled network volume never blocks the main actor.
    static func cached(_ url: URL, maxPixel: CGFloat) -> NSImage? {
        guard let stamp = stamps.withLock({ $0[url.path] }) else { return nil }
        return cache.cached(url, maxPixel: maxPixel, stamp: stamp)
    }

    static func purgePreviews() {
        cache.purgePreviews()
        // Revalidate on the next open while keeping decoded row tiles available for reuse.
        stamps.withLock { $0.removeAll(keepingCapacity: true) }
    }

    /// Returns the render directly, so an eviction mid-flight can't strand a placeholder.
    static func loadAsync(_ url: URL, maxPixel: CGFloat) async -> NSImage? {
        let generation = cache.generation(for: maxPixel)
        guard let stamp = await refreshStamp(for: url), !Task.isCancelled else { return nil }
        if let cached = cache.cached(url, maxPixel: maxPixel, stamp: stamp) { return cached }
        // Quick Look multiplies points by scale, so divide to keep the pixel edge at `maxPixel`.
        let points = maxPixel / scale
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: points, height: points), scale: scale,
            representationTypes: .all)
        let rendered = try? await QLThumbnailGenerator.shared.generateBestRepresentation(
            for: request)
        guard !Task.isCancelled, let cgImage = rendered?.cgImage else { return nil }
        let image = NSImage(
            cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache.store(
            image, for: url, maxPixel: maxPixel, cost: cgImage.bytesPerRow * cgImage.height,
            stamp: stamp, ifGeneration: generation)
        return image
    }

    @concurrent
    private static func refreshStamp(for url: URL) async -> String? {
        let path = url.path
        var info = stat()
        guard stat(path, &info) == 0 else {
            stamps.withLock { _ = $0.removeValue(forKey: path) }
            return nil
        }
        let stamp = "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec):\(info.st_size):\(info.st_ino)"
        guard !Task.isCancelled else { return nil }
        stamps.withLock { map in
            if map.count >= maxStamps, map[path] == nil { map.removeAll(keepingCapacity: true) }
            map[path] = stamp
        }
        return stamp
    }
}
