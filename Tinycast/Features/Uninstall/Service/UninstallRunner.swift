import Darwin
import Foundation

struct UninstallFailedItem: Hashable, Sendable {
    let name: String
    let reason: String
}

struct UninstallReport: Sendable {
    let trashed: [UninstallCandidate]
    let failed: [UninstallFailedItem]

    var trashedCount: Int { trashed.count }
    var freedBytes: Int64 { trashed.reduce(0) { $0 + ($1.size?.bytes ?? 0) } }
    var hasFailures: Bool { !failed.isEmpty }
    /// Gates the reference cleanup: a leftovers-only run leaves the app installed.
    var removedBundle: Bool { trashed.contains { $0.evidence == .bundle } }
}

/// `trashItem` is the only removal call here, so an uninstall stays undoable.
struct UninstallRunner: Sendable {
    private let target: UninstallTarget
    private let candidates: [UninstallCandidate]
    private let regularFiles: Set<String>

    /// Only a file that still matched the scan immediately before quit may change inode.
    @concurrent
    static func prepare(target: UninstallTarget, candidates: [UninstallCandidate]) async -> Self? {
        let removable = candidates.filter { !$0.isLocked }
        var regularFiles = Set<String>()
        for item in removable where !item.isDirectory && item.evidence != .binSymlink {
            var info = stat()
            if lstat(item.path, &info) == 0, isUserFile(info), identity(info) == item.fileIdentity {
                regularFiles.insert(item.path)
            }
        }
        guard matches(target) else { return nil }
        return Self(target: target, candidates: removable, regularFiles: regularFiles)
    }

    @concurrent
    func moveToTrash(
        afterQuit: Bool,
        trash: @escaping @Sendable (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        }
    ) async -> UninstallReport {
        let bundles = candidates.filter { $0.evidence == .bundle }
        var prerequisites: [UninstallCandidate] = []
        var failed: [UninstallFailedItem] = []

        for item in candidates where item.evidence != .bundle {
            let rewritten = afterQuit && regularFiles.contains(item.path)
            switch Self.verify(item, allowRewrite: rewritten) {
            case .matched(let current):
                prerequisites.append(current)
            case .missing:
                continue
            case .changed:
                failed.append(Self.changedFailure(for: item.name))
            }
        }
        guard failed.isEmpty else {
            return UninstallReport(trashed: [], failed: failed + bundles.map(Self.keptBundleFailure))
        }
        // The bundle anchors the entire plan even when only leftovers are checked.
        guard bundles.allSatisfy({ $0.path == target.bundleURL.path && $0.fileIdentity == target.fileIdentity }),
            Self.matches(target)
        else {
            return UninstallReport(trashed: [], failed: [Self.changedFailure(for: target.displayName)])
        }

        var trashed: [UninstallCandidate] = []
        for item in prerequisites + bundles {
            if item.evidence == .bundle, !failed.isEmpty {
                failed.append(Self.keptBundleFailure(for: item))
                continue
            }
            switch Self.verify(item) {
            case .missing where item.evidence != .bundle:
                continue
            case .missing, .changed:
                failed.append(Self.changedFailure(for: item.name))
                continue
            case .matched:
                break
            }
            do {
                try trash(item.url)
                trashed.append(item)
            } catch let error as NSError where item.evidence != .bundle && Self.isMissingError(error) {
                continue
            } catch {
                failed.append(UninstallFailedItem(name: item.name, reason: error.localizedDescription))
            }
        }
        return UninstallReport(trashed: trashed, failed: failed)
    }

    private static func matches(_ target: UninstallTarget) -> Bool {
        var info = stat()
        return lstat(target.bundleURL.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
            && identity(info) == target.fileIdentity
    }

    private static func identity(_ info: stat) -> FileIdentity {
        FileIdentity(device: UInt64(bitPattern: Int64(info.st_dev)), inode: UInt64(info.st_ino))
    }

    private static func isUserFile(_ info: stat) -> Bool {
        (info.st_mode & S_IFMT) == S_IFREG && info.st_uid == geteuid() && info.st_nlink == 1
    }

    private enum IdentityCheck {
        case matched(UninstallCandidate)
        case missing
        case changed
    }

    private static func verify(_ item: UninstallCandidate, allowRewrite: Bool = false) -> IdentityCheck {
        var info = stat()
        guard lstat(item.path, &info) == 0 else { return errno == ENOENT ? .missing : .changed }
        let actual = identity(info)
        if actual == item.fileIdentity { return .matched(item) }
        guard allowRewrite, isUserFile(info), actual.device == item.fileIdentity?.device else {
            return .changed
        }
        let refreshed = UninstallCandidate(
            path: item.path, name: item.name, locationLabel: item.locationLabel,
            evidence: item.evidence, isDirectory: false, size: MeasuredSize(bytes: info.st_size),
            protection: item.protection, fileIdentity: actual)
        return .matched(refreshed)
    }

    private static func isMissingError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain {
            return error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError
        }
        return error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)
    }

    private static func changedFailure(for name: String) -> UninstallFailedItem {
        UninstallFailedItem(
            name: name,
            reason: "The item changed after scanning. Reopen Uninstall to rescan.")
    }

    private static func keptBundleFailure(for bundle: UninstallCandidate) -> UninstallFailedItem {
        UninstallFailedItem(
            name: bundle.name,
            reason: "Kept in place so you can retry after resolving earlier failures.")
    }
}
