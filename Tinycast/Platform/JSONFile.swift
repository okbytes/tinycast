import Darwin
import Foundation

/// Atomic `0600` JSON persistence that quarantines damaged files and never overwrites unreadable ones.
struct JSONFile<Value: Codable & Sendable>: Sendable {
    enum LoadResult: Sendable {
        case loaded(Value)
        case missing
        case damaged
        case unreadable
    }

    let url: URL

    func load() -> LoadResult {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as NSError where Self.isMissing(error) {
            return .missing
        } catch {
            return .unreadable
        }
        do {
            return .loaded(try JSONDecoder().decode(Value.self, from: data))
        } catch {
            quarantineDamagedFile()
            return .damaged
        }
    }

    func save(_ value: Value) throws {
        let directory = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
        let data = try JSONEncoder().encode(value)
        try data.write(to: url, options: .atomic)
        _ = chmod(url.path, 0o600)
    }

    /// Moves unreadable JSON aside so a bad write never loses the previous bytes on disk.
    private func quarantineDamagedFile() {
        let damaged = URL(fileURLWithPath: url.path + ".damaged")
        try? FileManager.default.removeItem(at: damaged)
        try? FileManager.default.moveItem(at: url, to: damaged)
        _ = chmod(damaged.path, 0o600)
    }

    private static func isMissing(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return true
        }
        return error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)
    }
}
