import Darwin
import Foundation

/// Atomic `0600` JSON persistence that quarantines damaged files and protects unreadable ones.
struct JSONFile<Value: Codable & Sendable>: Sendable {
    let url: URL
    /// Something here could not be read or set aside, so no save may land on top of it.
    let isProtected: Bool

    /// Reads once and settles whether this file may be written; `value` is nil without a usable one.
    static func open(_ url: URL) -> (file: Self, value: Value?) {
        let (value, isSafe) = read(url)
        return (Self(url: url, isProtected: !isSafe), value)
    }

    private static func read(_ url: URL) -> (value: Value?, isSafe: Bool) {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return (nil, errno == ENOENT) }
        defer { _ = close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
            let data = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() ?? Data()
        else { return (nil, false) }
        guard let value = try? JSONDecoder().decode(Value.self, from: data) else {
            return (nil, quarantine(url, fd, original: info))
        }
        return (value, true)
    }

    func save(_ value: Value) throws {
        guard !isProtected else { throw CocoaError(.fileWriteNoPermission) }
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(value)
        let tempPath = directory.appending(path: ".\(UUID().uuidString).tmp").path
        let fd = Darwin.open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw Self.lastPOSIXError() }
        var closed = false
        var renamed = false
        defer {
            if !closed { _ = close(fd) }
            if !renamed { _ = unlink(tempPath) }
        }
        guard fchmod(fd, 0o600) == 0 else { throw Self.lastPOSIXError() }
        try Self.writeAll(data, to: fd)
        let closeResult = close(fd)
        closed = true
        guard closeResult == 0 else { throw Self.lastPOSIXError() }
        guard rename(tempPath, url.path) == 0 else { throw Self.lastPOSIXError() }
        renamed = true
    }

    /// RENAME_EXCL protects older recoveries even if another writer claims the name first.
    private static func quarantine(_ url: URL, _ fd: Int32, original: stat) -> Bool {
        let base = url.path + ".damaged"
        var index = 0
        while true {
            let destination = index == 0 ? base : "\(base)-\(index)"
            var current = stat()
            guard lstat(url.path, &current) == 0, current.st_dev == original.st_dev,
                current.st_ino == original.st_ino, current.st_nlink == 1
            else { return false }
            if renamex_np(url.path, destination, UInt32(RENAME_EXCL)) == 0 {
                return fchmod(fd, 0o600) == 0
            }
            guard errno == EEXIST else { return false }
            index += 1
        }
    }

    private static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0, errno == EINTR {
                    continue
                } else if written == 0 {
                    throw POSIXError(.EIO)
                } else {
                    throw lastPOSIXError()
                }
            }
        }
    }

    private static func lastPOSIXError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
