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
enum UninstallRunner {
    static func moveToTrash(
        _ candidates: [UninstallCandidate],
        trash: @escaping @Sendable (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        }
    ) async -> UninstallReport {
        // A locked candidate should never have been checked; skip rather than attempt.
        let removable = candidates.filter { !$0.isLocked }
        let prerequisites = removable.filter { $0.evidence != .bundle }
        let bundles = removable.filter { $0.evidence == .bundle }

        return await Task.detached(priority: .userInitiated) {
            var trashed: [UninstallCandidate] = []
            var failed: [UninstallFailedItem] = []

            for candidate in prerequisites {
                attemptTrash(candidate, using: trash, trashed: &trashed, failed: &failed)
            }
            // Keep the bundle intact whenever any prerequisite failed so the user can retry.
            guard failed.isEmpty else {
                for bundle in bundles {
                    failed.append(
                        UninstallFailedItem(
                            name: bundle.name,
                            reason: "Kept in place so you can retry after resolving earlier failures."
                        ))
                }
                return UninstallReport(trashed: trashed, failed: failed)
            }
            for bundle in bundles {
                attemptTrash(bundle, using: trash, trashed: &trashed, failed: &failed)
            }
            return UninstallReport(trashed: trashed, failed: failed)
        }.value
    }

    private enum IdentityCheck {
        case matched
        case missing
        case changed
    }

    private static func attemptTrash(
        _ candidate: UninstallCandidate,
        using trash: (URL) throws -> Void,
        trashed: inout [UninstallCandidate],
        failed: inout [UninstallFailedItem]
    ) {
        switch verifyIdentity(of: candidate) {
        case .matched:
            break
        case .missing:
            failed.append(
                UninstallFailedItem(
                    name: candidate.name, reason: "The item is no longer at its scanned path."))
            return
        case .changed:
            failed.append(
                UninstallFailedItem(
                    name: candidate.name,
                    reason: "The item changed after scanning. Reopen Uninstall to rescan."))
            return
        }
        do {
            try trash(candidate.url)
            trashed.append(candidate)
        } catch {
            failed.append(
                UninstallFailedItem(name: candidate.name, reason: error.localizedDescription))
        }
    }

    /// Re-stats via `lstat` right before trashing so a swapped file or link is refused.
    private static func verifyIdentity(of candidate: UninstallCandidate) -> IdentityCheck {
        guard let expected = candidate.fileIdentity else { return .matched }
        var info = stat()
        guard lstat(candidate.path, &info) == 0 else {
            return errno == ENOENT ? .missing : .changed
        }
        let actual = FileIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)), inode: UInt64(info.st_ino))
        return actual == expected ? .matched : .changed
    }
}
