import AppKit

@MainActor
protocol RunningInstallation {
    var bundleURL: URL? { get }
    var isTerminated: Bool { get }
    func terminate() -> Bool
}

extension NSRunningApplication: RunningInstallation {}

enum AppLauncher {

    @MainActor
    static func launch(_ url: URL, exact: Bool = false) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.allowsRunningApplicationSubstitution = !exact
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    /// Hands the URL to whatever the system registers for its scheme — the default browser, for web.
    @MainActor
    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    @MainActor
    static func showInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
        bringFileViewerForwardIfRefused()
    }

    /// While `.regular` and inactive, cooperative activation refuses the viewer's own activation.
    @MainActor
    private static func bringFileViewerForwardIfRefused() {
        guard NSApp.activationPolicy() == .regular, !NSApp.isActive,
            let viewer = NSWorkspace.shared.urlForApplication(
                withBundleIdentifier: fileViewerBundleID)
        else { return }
        NSWorkspace.shared.openApplication(at: viewer, configuration: NSWorkspace.OpenConfiguration())
    }

    /// The global `NSFileViewer` default is how a replacement file viewer takes over reveals.
    private static var fileViewerBundleID: String {
        UserDefaults.standard.string(forKey: "NSFileViewer") ?? "com.apple.finder"
    }

    /// No AppKit route for Get Info, so this drives Finder over Apple events — seconds when cold.
    static func showInfoInFinder(_ url: URL) async -> Bool {
        let escapedPath = escapeAppleScript(url.path)
        let source = """
            tell application "Finder"
                activate
                open information window of (POSIX file "\(escapedPath)" as alias)
            end tell
            """
        return await Task.detached(priority: .userInitiated) {
            guard let script = NSAppleScript(source: source) else { return false }
            var errorInfo: NSDictionary?
            script.executeAndReturnError(&errorInfo)
            return errorInfo == nil
        }.value
    }

    /// Escapes quotes, backslashes, and line breaks for safe AppleScript string interpolation.
    static func escapeAppleScript(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    static func installationPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    @MainActor
    private static func instances(at url: URL) -> [NSRunningApplication] {
        let target = installationPath(url)
        return NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.bundleURL.map(installationPath) == target
        }
    }

    @MainActor
    @discardableResult
    static func quit(at url: URL, force: Bool = false) -> Bool {
        let running = instances(at: url)
        for app in running {
            if force { app.forceTerminate() } else { app.terminate() }
        }
        return !running.isEmpty
    }

    @MainActor
    static func restart(at url: URL) async {
        guard !instances(at: url).isEmpty, await quitAwaitingExit(at: url) else { return }
        launch(url, exact: true)
    }

    @MainActor
    static func quitAwaitingExit(
        at url: URL, grace: Duration = .seconds(5),
        running: () -> [any RunningInstallation] = { NSWorkspace.shared.runningApplications }
    ) async -> Bool {
        let target = installationPath(url)
        func matches(_ app: any RunningInstallation) -> Bool {
            !app.isTerminated && app.bundleURL.map(installationPath) == target
        }
        guard !Task.isCancelled else { return false }
        let apps = running().filter(matches)
        for app in apps where !app.isTerminated {
            guard app.terminate() || app.isTerminated else { return false }
        }
        let deadline = ContinuousClock.now + grace
        while apps.contains(where: { !$0.isTerminated }) {
            guard ContinuousClock.now < deadline else { return false }
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                return false
            }
        }
        // A helper may already have relaunched the app under a new PID.
        return !Task.isCancelled && !running().contains(where: matches)
    }

    /// Finder is never a Quit All target: `terminate()` only makes it relaunch.
    private static let quitAllExclusions: Set<String> = ["com.apple.finder"]

    /// Every app with a Dock presence, bar Finder and us; resolved once, so it can't drift.
    @MainActor
    static func quitAllTargets() -> [NSRunningApplication] {
        // By PID, not policy: Settings flips us to `.regular` temporarily.
        let ownPID = NSRunningApplication.current.processIdentifier
        return NSWorkspace.shared.runningApplications.filter { app in
            app.activationPolicy == .regular
                && app.processIdentifier != ownPID
                && !quitAllExclusions.contains(app.bundleIdentifier ?? "")
        }
    }
}
