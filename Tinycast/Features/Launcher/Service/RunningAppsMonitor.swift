import AppKit

/// Tracks running apps for the launcher's indicator, live from NSWorkspace.
@MainActor
@Observable
final class RunningAppsMonitor {
    private(set) var runningPaths: Set<String> = []
    @ObservationIgnored private var resolved: [URL: String] = [:]
    @ObservationIgnored private var observers: [NotificationToken] = []

    init() {
        refresh()
        let center = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification
        ] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            observers.append(NotificationToken(token, center: center))
        }
    }

    func isRunning(_ app: AppEntry) -> Bool {
        guard app.kind == .application else { return false }
        return runningPaths.contains(app.installationPath ?? app.url.path)
    }

    private func refresh() {
        var current: [URL: String] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            guard let url = app.bundleURL, current[url] == nil else { continue }
            current[url] = resolved[url] ?? AppLauncher.installationPath(url)
        }
        resolved = current
        let next = Set(current.values)
        guard next != runningPaths else { return }
        runningPaths = next
    }
}
