import AppKit
import Darwin
import ImageIO
import Synchronization

enum ImageThumbnail {
    static let helper = Bundle.main.bundleURL.appendingPathComponent(
        "Contents/Helpers/ImageThumbnailHelper")
    private static let cache = ThumbnailCache(
        rowBytes: 8 * 1024 * 1024, previewBytes: 8 * 1024 * 1024)

    /// Frees the preview bitmaps on dismiss; row thumbnails stay warm for a re-open.
    static func purgePreviews() {
        cache.purgePreviews()
    }

    /// Cache-only, never touching disk, so a warm thumbnail renders on the same frame.
    static func cached(_ url: URL, maxPixel: CGFloat) -> NSImage? {
        cache.cached(url, maxPixel: maxPixel)
    }

    /// A freshly-decoded, thereafter-immutable `NSImage` is safe to move across the actor boundary.
    private struct Decoded: @unchecked Sendable { let image: NSImage? }

    /// Returns the decode directly, so an eviction mid-decode can't strand a placeholder.
    static func loadAsync(
        _ url: URL, maxPixel: CGFloat, copyingWith helper: URL? = nil
    ) async -> NSImage? {
        if let cached = cached(url, maxPixel: maxPixel) { return cached }
        let generation = cache.generation(for: maxPixel)
        var decodable = url
        if let helper, let copy = ImageDerivative.covering(url, maxPixel: Int(maxPixel.rounded(.up))),
            await makeCopy(copy, of: url, helper: helper)
        {
            decodable = copy.url
        }
        // A tile scrolled away mid-copy must not fall back to the full-size decode it was avoiding.
        guard !Task.isCancelled else { return nil }
        return await Task.detached(priority: .userInitiated) { [decodable] in
            if let image = decode(
                decodable, cachingAs: url, maxPixel: maxPixel, generation: generation)
            {
                return Decoded(image: image)
            }
            guard decodable != url else { return Decoded(image: nil) }
            // An unreadable copy is dropped so the next draw remakes it; the original shows now.
            ImageDerivative.queue.async { try? FileManager.default.removeItem(at: decodable) }
            return Decoded(
                image: decode(url, cachingAs: url, maxPixel: maxPixel, generation: generation))
        }.value.image
    }

    private static func decode(
        _ file: URL, cachingAs url: URL, maxPixel: CGFloat, generation: UInt64
    ) -> NSImage? {
        guard let cgImage = downsample(file, maxPixel: maxPixel) else { return nil }
        let image = NSImage(
            cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache.store(
            image, for: url, maxPixel: maxPixel, cost: cgImage.bytesPerRow * cgImage.height,
            ifGeneration: generation)
        return image
    }

    private static func downsample(_ url: URL, maxPixel: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // Serialize generation and deletion outside the cooperative pool.
    static func makeCopy(
        _ copy: ImageDerivative, of url: URL, helper: URL,
        timeout: DispatchTimeInterval = .seconds(10)
    ) async -> Bool {
        let process = Process()
        process.executableURL = helper
        process.arguments = [url.path, copy.url.path, String(copy.edge)]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let helperGuard = HelperGuard()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                ImageDerivative.queue.async {
                    let made = run(
                        process, making: copy, of: url, timeout: timeout, helperGuard: helperGuard)
                    continuation.resume(returning: made)
                }
            }
        } onCancel: {
            helperGuard.cancel(process)
        }
    }

    private static func run(
        _ process: Process, making copy: ImageDerivative, of url: URL,
        timeout: DispatchTimeInterval, helperGuard: HelperGuard
    ) -> Bool {
        if exists(copy) { return true }
        guard !helperGuard.isCancelled, let size = pixelSize(of: url),
            Int(max(size.width, size.height)) > copy.edge,
            let exit = try? process.runObservingExit()
        else { return false }
        helperGuard.markLaunched(process)
        let deadline = DispatchWorkItem { helperGuard.terminateAndEscalate(process) }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: deadline)
        exit.wait()
        helperGuard.markExited()
        deadline.cancel()
        return process.terminationStatus == 0 && exists(copy)
    }

    /// Serializes cancellation, timeout, and SIGKILL escalation against helper exit.
    private final class HelperGuard: Sendable {
        private struct State {
            var cancelled = false
            var launched = false
            var exited = false
            var killItem: DispatchWorkItem?
        }

        private static let forceKillGrace: DispatchTimeInterval = .milliseconds(500)
        private let state = Mutex(State())

        var isCancelled: Bool { state.withLock { $0.cancelled } }

        func cancel(_ process: Process) {
            let shouldTerminate = state.withLock { state -> Bool in
                state.cancelled = true
                return state.launched && !state.exited
            }
            if shouldTerminate { terminateAndEscalate(process) }
        }

        /// A cancel between the pre-check and launch found nothing running to terminate.
        func markLaunched(_ process: Process) {
            let shouldTerminate = state.withLock { state -> Bool in
                state.launched = true
                return state.cancelled && !state.exited
            }
            if shouldTerminate { terminateAndEscalate(process) }
        }

        func markExited() {
            let killItem = state.withLock { state -> DispatchWorkItem? in
                state.exited = true
                defer { state.killItem = nil }
                return state.killItem
            }
            killItem?.cancel()
        }

        func terminateAndEscalate(_ process: Process) {
            let killItem = state.withLock { state -> DispatchWorkItem? in
                guard state.launched, !state.exited, process.isRunning else { return nil }
                process.terminate()
                guard state.killItem == nil else { return nil }
                let item = DispatchWorkItem { [weak self] in
                    self?.forceKill(process)
                }
                state.killItem = item
                return item
            }
            if let killItem {
                DispatchQueue.global(qos: .utility).asyncAfter(
                    deadline: .now() + Self.forceKillGrace, execute: killItem)
            }
        }

        private func forceKill(_ process: Process) {
            state.withLock { state in
                guard state.launched, !state.exited, process.isRunning else { return }
                let pid = process.processIdentifier
                guard pid > 0 else { return }
                _ = Darwin.kill(pid, SIGKILL)
            }
        }
    }

    private static func exists(_ copy: ImageDerivative) -> Bool {
        FileManager.default.fileExists(atPath: copy.url.path)
    }

    /// Pixel dimensions read from image metadata — no full decode.
    static func pixelSize(of url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = props[kCGImagePropertyPixelWidth] as? Int,
            let height = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return CGSize(width: width, height: height)
    }
}
