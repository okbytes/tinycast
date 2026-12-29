import AppKit
import Darwin
import QuickLookThumbnailing

/// Content thumbnails for any file type — a poster frame, a PDF's page, else the type's icon.
enum FilePreviewThumbnail {
    private static let cache = ThumbnailCache(
        rowBytes: 8 * 1024 * 1024, previewBytes: 32 * 1024 * 1024)
    private static let scale: CGFloat = 2

    /// Checks a lightweight `stat` stamp so a file replaced at the same path misses the cache.
    static func cached(_ url: URL, maxPixel: CGFloat) -> NSImage? {
        guard let stamp = fileStamp(for: url) else { return nil }
        return cache.cached(url, maxPixel: maxPixel, stamp: stamp)
    }

    static func purgePreviews() {
        cache.purgePreviews()
    }

    /// Returns the render directly, so an eviction mid-flight can't strand a placeholder.
    static func loadAsync(_ url: URL, maxPixel: CGFloat) async -> NSImage? {
        guard let stamp = fileStamp(for: url) else { return nil }
        if let cached = cache.cached(url, maxPixel: maxPixel, stamp: stamp) { return cached }
        let generation = cache.generation(for: maxPixel)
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

    private static func fileStamp(for url: URL) -> String? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        return "\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec):\(info.st_size):\(info.st_ino)"
    }
}
