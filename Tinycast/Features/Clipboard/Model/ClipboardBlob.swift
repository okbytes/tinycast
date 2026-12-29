import CryptoKit
import Foundation

/// The image files clips point at. Whoever calls `remove` has already checked the file is ours.
enum ClipboardBlob {
    static func sha256(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func size(atPath path: String) -> Int64 {
        var info = stat()
        return stat(path, &info) == 0 ? info.st_size : 0
    }

    static func remove(atPath path: String) {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.removeItem(at: url)
        ImageDerivative.removeCopies(of: url)
    }
}
