import AppKit
import UniformTypeIdentifiers

/// Owns the calendar's menu bar: EventKit, Google Tasks, consent gates and feature presence.
@MainActor
@Observable
final class CalendarCoordinator {
    private let store: CalendarStore
    private let googleTasks: GoogleTasksStore
    private let clock: MeetingClock
    private let settings: AppSettings
    /// The consent dialog, so it stays owned by `AppCore`.
    private unowned let core: AppCore

    /// Written only on a flip: the menu-bar scene reads it and must not re-run on every tick.
    private(set) var hasMenuBarContent = false
    /// Dismissed from the menu bar this launch: a reaction to what is on screen, not a preference.
    private var dismissedFromMenuBar: Set<MeetingEvent.ID> = []

    init(
        store: CalendarStore,
        googleTasks: GoogleTasksStore,
        clock: MeetingClock,
        settings: AppSettings,
        core: AppCore
    ) {
        self.store = store
        self.googleTasks = googleTasks
        self.clock = clock
        self.settings = settings
        self.core = core
    }

    var hasAnyCalendarSource: Bool { settings.calendarEnabled || googleTasks.isConnected }
    var googleTasksConnected: Bool { googleTasks.isConnected }
    var googleTasksNeedsReauth: Bool { googleTasks.needsReauth }
    var isRefreshingGoogleTasks: Bool { googleTasks.isRefreshing }

    /// The calendar label keeps its plain icon until today's events are exhausted.
    var hasUpcomingMenuBarEvent: Bool {
        guard settings.calendarEnabled else { return false }
        return MenuBarSummary.hasUpcomingEvent(from: store.events, now: clock.now)
    }

    /// The event the menu bar carries, or nil for task fallback or the plain icon.
    var menuBarEvent: MeetingEvent? {
        guard settings.calendarEnabled, settings.calendarMenuBarDisplay != .disabled else {
            return nil
        }
        let summary = MenuBarSummary(
            leadMinutes: settings.menuBarEvents == .today ? nil : settings.menuBarEvents.rawValue,
            hideAfterMinutes: settings.hideCurrentEvent.minutes,
            linkedOnly: settings.menuBarLinkedEventsOnly,
            hideCurrentAtStart: settings.hideCurrentEvent.hidesAtStart)
        return summary.event(
            from: store.events, now: clock.now, dismissed: dismissedFromMenuBar)
    }

    /// Shown in the menu bar when no meeting is displayed and task counts are enabled.
    var menuBarTaskSummary: TaskMenuBarSummary? {
        guard googleTasks.isConnected, settings.calendarMenuBarDisplay != .disabled,
            settings.calendarShowTaskCountInMenuBar
        else { return nil }
        let summary = TaskAgenda.menuBarSummary(
            from: googleTasks.tasks, now: clock.now, calendar: .current)
        return summary.isEmpty ? nil : summary
    }

    /// Combined day-by-day meetings and Google Tasks; clock-driven so ended meetings drop on time.
    var menuBarAgenda: CalendarAgenda {
        TaskAgenda.combined(
            meetings: settings.calendarEnabled ? store.events : [],
            tasks: googleTasks.isConnected ? googleTasks.tasks : [],
            span: settings.calendarSpan, now: clock.now, calendar: .current)
    }

    /// Dismisses what the menu drew: a handover mid-click must not eat the arriving event.
    func dismissMenuBarEvent(_ meeting: MeetingEvent) {
        dismissedFromMenuBar.insert(meeting.id)
        refreshMenuBarContent()
    }

    // MARK: - Feature switch

    /// The switch funnels here so enabling, which is also consent, confirms first.
    func setCalendarEnabled(_ enabled: Bool) {
        if !enabled {
            guard settings.calendarEnabled else { return }
            settings.calendarEnabled = false
            return
        }

        // Asking again is the only way back: Settings cannot add an app TCC has no record of.
        store.refreshAccess()
        guard !settings.calendarEnabled || store.access != .granted else { return }
        NSApp.activate(ignoringOtherApps: true)
        Task {
            guard
                await core.confirm(
                    title: "Enable calendar?",
                    message:
                        "Tinycast reads \(settings.calendarSpan.possessivePhrase) events from "
                        + "macOS Calendar for the menu bar. Nothing leaves this Mac.",
                    symbol: "calendar", confirmTitle: "Continue", tone: .neutral,
                    confirmRole: .standard)
            else { return }

            guard await store.requestAccess() else { return }
            // The flag is consent, so it is written only once macOS has actually granted access.
            settings.calendarEnabled = true
            applyEnabled()
        }
    }

    /// Starts or stops everything the feature runs, as the sources and menu-bar picker say.
    func applyEnabled() {
        store.onChange = { [weak self] in
            self?.refreshMenuBarContent()
        }
        googleTasks.onChange = { [weak self] in
            self?.refreshMenuBarContent()
        }
        clock.onTick = { [weak self] in self?.minuteDidPass() }
        if settings.calendarEnabled {
            applySpan()
            store.start()
        } else {
            store.stop()
        }
        applyClock()
        refreshMenuBarContent()
    }

    /// Changing which days are read re-queries EventKit, so it goes through the store.
    func applySpan() {
        store.span = settings.calendarSpan
    }

    /// The clock runs only while the menu bar shows the calendar; otherwise no timer exists.
    func applyClock() {
        let watched = settings.calendarMenuBarDisplay != .disabled
        if googleTasks.isConnected, watched {
            googleTasks.start()
        } else {
            googleTasks.stop()
        }
        guard hasAnyCalendarSource, watched else {
            clock.stop()
            refreshMenuBarContent()
            return
        }
        clock.start()
        refreshMenuBarContent()
    }

    /// An event ending changes nothing in EventKit, so the tick is what drops it.
    private func minuteDidPass() {
        if settings.calendarEnabled {
            store.reloadIfStale(now: clock.now)
        }
        if googleTasks.isConnected {
            googleTasks.reloadIfStale(now: clock.now)
        }
        refreshMenuBarContent()
    }

    private func refreshMenuBarContent() {
        forgetStaleDismissals()
        let hasContent = menuBarEvent != nil || menuBarTaskSummary != nil
        guard hasContent != hasMenuBarContent else { return }
        hasMenuBarContent = hasContent
    }

    /// Assigned only on a change: a write every tick would re-run the label for nothing.
    private func forgetStaleDismissals() {
        guard !dismissedFromMenuBar.isEmpty else { return }
        let live = dismissedFromMenuBar.intersection(store.events.map(\.id))
        guard live != dismissedFromMenuBar else { return }
        dismissedFromMenuBar = live
    }

    // MARK: - Google Tasks

    func importGoogleCredentials() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "Select your Google Cloud Desktop OAuth client JSON file."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let data = try Data(contentsOf: url)
                try await googleTasks.importCredentials(from: data)
                applyClock()
                core.showMessage("Imported Google OAuth credentials")
            } catch {
                await core.showNotice(
                    title: "Couldn't import OAuth credentials",
                    message: error.localizedDescription,
                    symbol: "exclamationmark.triangle", tone: .danger)
            }
        }
    }

    func removeGoogleCredentials() {
        Task {
            guard
                await core.confirm(
                    title: "Remove Google OAuth credentials?",
                    message:
                        "Tinycast will disconnect Google Tasks and remove the stored OAuth client "
                        + "from Keychain on this Mac.",
                    symbol: "checklist", confirmTitle: "Remove", tone: .danger,
                    confirmRole: .destructive)
            else { return }
            await googleTasks.removeCredentials()
            applyClock()
            core.showMessage("Removed Google OAuth credentials")
        }
    }

    func connectGoogleTasks() {
        NSApp.activate(ignoringOtherApps: true)
        Task {
            guard
                await core.confirm(
                    title: "Connect Google Tasks?",
                    message:
                        "Tinycast will open Google sign-in in your browser to read and complete "
                        + "your Google Tasks on this Mac. macOS Calendar events never leave this "
                        + "Mac.",
                    symbol: "checklist", confirmTitle: "Continue", tone: .neutral,
                    confirmRole: .standard)
            else { return }
            do {
                try await googleTasks.connect()
                applyClock()
                core.showMessage("Connected Google Tasks")
            } catch is CancellationError {
                return
            } catch GoogleLoopbackServer.ServerError.cancelled {
                return
            } catch {
                await core.showNotice(
                    title: "Couldn't connect Google Tasks",
                    message: error.localizedDescription,
                    symbol: "exclamationmark.triangle", tone: .danger)
            }
        }
    }

    func cancelGoogleTasksConnect() {
        googleTasks.cancelConnect()
    }

    func disconnectGoogleTasks() {
        Task {
            guard
                await core.confirm(
                    title: "Disconnect Google Tasks?",
                    message:
                        "Tinycast will stop syncing Google Tasks and remove the sign-in token "
                        + "from this Mac. Your imported OAuth client JSON stays saved.",
                    symbol: "checklist", confirmTitle: "Disconnect", tone: .danger,
                    confirmRole: .destructive)
            else { return }
            await googleTasks.disconnect(revokeRemote: true)
            applyClock()
            core.showMessage("Disconnected Google Tasks")
        }
    }

    func refreshGoogleTasks() {
        Task {
            let ok = await googleTasks.refresh(force: true)
            if !ok, let message = googleTasks.lastError {
                core.showMessage(message, tone: .danger)
            }
        }
    }

    func completeTask(_ task: AgendaTask) {
        Task {
            let ok = await googleTasks.completeTask(task)
            if ok {
                core.showMessage("Completed “\(task.title)”")
            } else {
                core.showMessage(
                    googleTasks.lastError ?? "Couldn't complete task.", tone: .danger)
            }
        }
    }

    func openGoogleTask(_ task: AgendaTask) {
        guard let url = task.webURL ?? URL(string: "https://tasks.google.com") else { return }
        NSWorkspace.shared.open(url)
    }

    func openGoogleCalendar() {
        guard let url = URL(string: "https://calendar.google.com") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Calendar.app's own handle; a recurring occurrence opens its series.
    func openInCalendar(_ meeting: MeetingEvent) {
        guard
            let url = URL(
                string: "ical://ekevent/\(meeting.calendarItemID)?method=show&options=more")
        else { return }
        NSWorkspace.shared.open(url)
    }
}
