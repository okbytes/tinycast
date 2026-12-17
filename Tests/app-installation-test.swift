import Foundation

@MainActor
private final class Instance: RunningInstallation {
    let bundleURL: URL?
    var isTerminated = false
    var accepts = true
    var saving = false
    var attempts = 0

    init(_ url: URL?) { bundleURL = url }

    func terminate() -> Bool {
        attempts += 1
        isTerminated = accepts && !saving
        return accepts
    }
}

@main
@MainActor
struct InstallationTests {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let target = root.appending(path: "My App.app")
        let alias = root.appending(path: "Link.app")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
        let first = Instance(target)
        let second = Instance(alias)
        let other = Instance(root.appending(path: "Other/My App.app"))
        let missing = Instance(nil)
        let quit = await AppLauncher.quitAwaitingExit(at: target) { [first, second, other, missing] }
        precondition(quit && first.attempts == 1 && second.attempts == 1)
        precondition(other.attempts == 0 && missing.attempts == 0)

        let idle = await AppLauncher.quitAwaitingExit(at: target) { [] }
        precondition(idle)
        let refuses = Instance(target)
        refuses.accepts = false
        let refused = await AppLauncher.quitAwaitingExit(at: target) { [refuses] }
        precondition(!refused && refuses.attempts == 1)

        let prompt = Instance(target)
        prompt.saving = true
        let timeout = await AppLauncher.quitAwaitingExit(at: alias, grace: .zero) { [prompt] }
        precondition(!timeout && prompt.attempts == 1)
        let saved = Task {
            while prompt.attempts < 2 { await Task.yield() }
            prompt.isTerminated = true
        }
        let afterSave = await AppLauncher.quitAwaitingExit(at: target, grace: .seconds(1)) { [prompt] }
        await saved.value
        precondition(afterSave)

        let original = Instance(target)
        let replacement = Instance(target)
        let relaunched = await AppLauncher.quitAwaitingExit(at: target) {
            original.isTerminated ? [replacement] : [original]
        }
        precondition(!relaunched && replacement.attempts == 0)
        let cancelled = Task { await AppLauncher.quitAwaitingExit(at: target) { [replacement] } }
        cancelled.cancel()
        let completed = await cancelled.value
        precondition(!completed && replacement.attempts == 0)
    }
}
