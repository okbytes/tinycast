import AppKit
import Synchronization

/// Unchecked: `NSCache` is thread-safe and generation checks synchronize through `Mutex`.
final class ThumbnailCache: @unchecked Sendable {
    private final class Cache: NSCache<NSString, NSImage> {}

    private struct Generations {
        var rows: UInt64 = 0
        var previews: UInt64 = 0
    }

    /// Longest-edge size at or below which a bitmap is a row tile; larger is a preview.
    private static let rowThreshold: CGFloat = 128

    private let rows = Cache()
    private let previews = Cache()
    private let generations = Mutex(Generations())

    init(rowBytes: Int, previewBytes: Int) {
        rows.totalCostLimit = rowBytes
        previews.totalCostLimit = previewBytes
    }

    private func isRow(_ maxPixel: CGFloat) -> Bool {
        maxPixel <= Self.rowThreshold
    }

    private func tier(_ maxPixel: CGFloat) -> Cache {
        isRow(maxPixel) ? rows : previews
    }

    private func key(_ url: URL, _ maxPixel: CGFloat, stamp: String?) -> NSString {
        if let stamp { return "\(url.path)#\(Int(maxPixel))#\(stamp)" as NSString }
        return "\(url.path)#\(Int(maxPixel))" as NSString
    }

    func generation(for maxPixel: CGFloat) -> UInt64 {
        generations.withLock { isRow(maxPixel) ? $0.rows : $0.previews }
    }

    func cached(_ url: URL, maxPixel: CGFloat, stamp: String? = nil) -> NSImage? {
        tier(maxPixel).object(forKey: key(url, maxPixel, stamp: stamp))
    }

    /// Cost is the decoded bitmap's real footprint, so a limit bounds actual RAM.
    func store(
        _ image: NSImage, for url: URL, maxPixel: CGFloat, cost: Int, stamp: String? = nil,
        ifGeneration expected: UInt64? = nil
    ) {
        let cacheKey = key(url, maxPixel, stamp: stamp)
        let target = tier(maxPixel)
        generations.withLock { current in
            if let expected {
                let active = isRow(maxPixel) ? current.rows : current.previews
                guard active == expected else { return }
            }
            target.setObject(image, forKey: cacheKey, cost: cost)
        }
    }

    /// Frees the large bitmaps on dismiss; row tiles stay warm for a re-open.
    func purgePreviews() {
        generations.withLock { current in
            current.previews &+= 1
            previews.removeAllObjects()
        }
    }

    /// Drops both tiers and bumps their generations so late workers cannot refill them.
    func clearAll() {
        generations.withLock { current in
            current.rows &+= 1
            current.previews &+= 1
            rows.removeAllObjects()
            previews.removeAllObjects()
        }
    }
}
