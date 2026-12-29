import AppKit
import Darwin

@main
struct ImageThumbnailTests {
    static func main() async throws {
        if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "thumbnail" {
            if URL(fileURLWithPath: CommandLine.arguments[2]).lastPathComponent == "hang.png" {
                signal(SIGTERM, SIG_IGN)
                try? await Task.sleep(for: .seconds(30))
                exit(0)
            }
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
        let png = bitmap.representation(using: .png, properties: [:])!
        try png.write(to: url)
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

        // A purge invalidates in-flight stores for that tier without disturbing warm rows.
        let cache = ThumbnailCache(rowBytes: 1024 * 1024, previewBytes: 1024 * 1024)
        let previewGen = cache.generation(for: 900)
        let rowGen = cache.generation(for: 64)
        cache.purgePreviews()
        let sample = NSImage(size: NSSize(width: 10, height: 10))
        cache.store(sample, for: url, maxPixel: 900, cost: 400, ifGeneration: previewGen)
        precondition(cache.cached(url, maxPixel: 900) == nil, "stale preview must not refill cache")
        cache.store(sample, for: url, maxPixel: 64, cost: 400, ifGeneration: rowGen)
        precondition(cache.cached(url, maxPixel: 64) != nil, "row tier survives preview purge")
        cache.clearAll()
        cache.store(sample, for: url, maxPixel: 64, cost: 400, ifGeneration: rowGen)
        precondition(cache.cached(url, maxPixel: 64) == nil, "clearAll blocks stale row refills")
        cache.store(sample, for: url, maxPixel: 900, cost: 400, stamp: "v1")
        precondition(cache.cached(url, maxPixel: 900, stamp: "v1") != nil)
        precondition(cache.cached(url, maxPixel: 900, stamp: "v2") == nil)

        // A helper trapping SIGTERM is escalated to SIGKILL so the serial queue stays unwedged.
        let hangURL = dir.appending(path: "hang.png")
        try png.write(to: hangURL)
        let hangCopy = ImageDerivative.covering(hangURL, maxPixel: 64)!
        let clock = ContinuousClock()
        let start = clock.now
        let hung = await ImageThumbnail.makeCopy(
            hangCopy, of: hangURL, helper: helper, timeout: .milliseconds(150))
        let elapsed = clock.now - start
        precondition(!hung, "hung helper must fail")
        precondition(elapsed < .seconds(5), "SIGKILL escalation must finish promptly")
        let healthyURL = dir.appending(path: "healthy.png")
        try png.write(to: healthyURL)
        let healthyCopy = ImageDerivative.covering(healthyURL, maxPixel: 64)!
        let recovered = await ImageThumbnail.makeCopy(healthyCopy, of: healthyURL, helper: helper)
        precondition(recovered, "queue must remain healthy after SIGKILL escalation")
    }
}
