import AppKit

@main
struct ImageThumbnailTests {
    static func main() async throws {
        if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "thumbnail" {
            exit(ImageThumbnailWriter.run(CommandLine.arguments) ? 0 : 1)
        }
        let helper = URL(fileURLWithPath: CommandLine.arguments[0])
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "screenshot.png")
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2048, pixelsHigh: 1024,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        try bitmap.representation(using: .png, properties: [:])!.write(to: url)
        precondition(ImageDerivative.covering(url, maxPixel: 1081) == nil)
        for maxPixel in [64, 900] {
            let size = CGFloat(maxPixel)
            let copy = ImageDerivative.covering(url, maxPixel: maxPixel)!
            let loaded = await ImageThumbnail.loadAsync(url, maxPixel: size, copyingWith: helper)
            precondition(loaded?.size == NSSize(width: size, height: size / 2))
            precondition(ImageThumbnail.pixelSize(of: copy.url)?.width == (maxPixel == 64 ? 256 : 1080))
            let reused = await ImageThumbnail.makeCopy(copy, of: url, helper: dir)
            precondition(reused, "a disk hit needs no executable")
        }
        ImageThumbnail.purgePreviews()
        precondition(ImageThumbnail.cached(url, maxPixel: 900) == nil)
        precondition(ImageThumbnail.cached(url, maxPixel: 64) != nil)
        let copy = ImageDerivative.covering(url, maxPixel: 900)!
        try Data("bad".utf8).write(to: copy.url)
        let fallback = await ImageThumbnail.loadAsync(url, maxPixel: 900, copyingWith: helper)
        precondition(fallback?.size.width == 900)
        ImageDerivative.queue.sync {}
        precondition(!FileManager.default.fileExists(atPath: copy.url.path))
        let missing = await ImageThumbnail.loadAsync(url, maxPixel: 600, copyingWith: dir)
        precondition(missing?.size.width == 600, "missing helper uses the original")
        let cancelled = Task { await ImageThumbnail.loadAsync(url, maxPixel: 700, copyingWith: helper) }
        cancelled.cancel()
        let result = await cancelled.value
        precondition(result == nil)
        precondition(!FileManager.default.fileExists(atPath: copy.url.path))
    }
}
