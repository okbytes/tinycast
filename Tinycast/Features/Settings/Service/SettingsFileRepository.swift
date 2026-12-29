import Darwin
import Foundation
import Observation

/// Mirrors the stores bound to it into settings.json, and applies the file's edits back to them.
@MainActor
final class SettingsFileRepository {
    var onIssues: (([SettingsFileIssue]) -> Void)?

    private typealias Values = [SettingsFileKey: SettingsFileJSON]
    private enum Operation { case start, replace, reload, save }

    private let fileURL: URL
    private let bindings: [SettingsFileBinding]
    /// Runs once every binding has written, for a change that spans keys.
    private let commit: () -> [SettingsFileIssue]
    private let monitor: SettingsFileMonitor
    /// The bytes last read or written, so the monitor's echo of a save is not taken for an edit.
    private var lastSeen: Data?
    /// The last agreed values let an in-app edit survive a concurrent file edit to another key.
    private var baseline: Values = [:]
    private var writeProtected = false
    private var saveTask: Task<Void, Never>?

    private static let saveDelay = Duration.milliseconds(300)

    init(
        fileURL: URL, bindings: [SettingsFileBinding],
        commit: @escaping () -> [SettingsFileIssue] = { [] }
    ) {
        self.fileURL = fileURL
        self.bindings = bindings
        self.commit = commit
        monitor = SettingsFileMonitor(fileURL: fileURL)
    }

    isolated deinit {
        saveTask?.cancel()
    }

    /// Follows both sides from here on. Only an explicit replacement may skip reading the file.
    func start(importing: Bool) {
        baseline = observedValues()
        synchronize(importing ? .start : .replace, values: baseline)
        monitor.onChange = { [weak self] in
            guard let self else { return }
            synchronize(.reload, values: currentValues())
        }
        monitor.start()
    }

    /// Writes a pending save now, for a quit or a stop that cannot wait out the delay.
    func flush() {
        // A same-turn quit can precede the observation callback's hop to the main actor.
        guard saveTask != nil || currentValues() != baseline else { return }
        saveTask?.cancel()
        save()
    }

    private func synchronize(_ operation: Operation, values: Values) {
        do {
            let target = try resolvedTarget()
            var merged = values
            if let target, operation != .replace {
                guard let data = try? Data(contentsOf: target) else { throw SettingsFileIssue.unreadable }
                if data != lastSeen {
                    merged = try apply(data, keepingChangesIn: values)
                }
                guard operation == .save else { return }
            }
            // An editor's rename can briefly leave the path empty.
            guard operation != .reload else { return }
            guard !writeProtected || operation == .replace else {
                report([.unwritable])
                return
            }
            try write(merged, to: target ?? fileURL)
        } catch let issue as SettingsFileIssue {
            writeProtected = true
            if issue == .unreadable { lastSeen = nil }
            report([issue])
        } catch {
            report([.unwritable])
        }
    }

    /// Resolving a dangling link can yield the link itself, which an atomic write would replace.
    private func resolvedTarget() throws(SettingsFileIssue) -> URL? {
        var info = stat()
        guard lstat(fileURL.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw .unreadable
        }
        let target = fileURL.resolvingSymlinksInPath()
        guard lstat(target.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw .unreadable
        }
        return target
    }

    /// Both monitor and save can see an external edit first. Apply only keys still at baseline.
    private func apply(_ data: Data, keepingChangesIn values: Values) throws(SettingsFileIssue) -> Values {
        lastSeen = data
        let parsed = try SettingsFileFormat.parse(data)
        writeProtected = false
        let pending = baseline.filter { values[$0.key] != $0.value }
        let issues = bindings.flatMap { binding -> [SettingsFileIssue] in
            guard pending[binding.key] == nil else { return [] }
            return parsed.values[binding.key].map(binding.write) ?? []
        } + commit()
        let merged = currentValues()
        baseline = merged.merging(pending) { _, previous in previous }
        if !pending.isEmpty { scheduleSave() }
        report(parsed.issues + issues)
        return merged
    }

    private func currentValues() -> Values {
        Dictionary(uniqueKeysWithValues: bindings.map { ($0.key, $0.read()) })
    }

    private func observedValues() -> Values {
        withObservationTracking {
            currentValues()
        } onChange: { [weak self] in
            Task { @MainActor in self?.scheduleSave() }
        }
    }

    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.saveDelay)
            } catch {
                return
            }
            self?.save()
        }
    }

    private func save() {
        saveTask = nil
        let values = observedValues()
        guard values != baseline else { return }
        synchronize(.save, values: values)
    }

    private func write(_ values: Values, to target: URL) throws {
        let data = SettingsFileFormat.render(values)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target, options: .atomic)
        lastSeen = data
        baseline = values
        writeProtected = false
    }

    private func report(_ issues: [SettingsFileIssue]) {
        guard !issues.isEmpty else { return }
        onIssues?(issues)
    }
}
