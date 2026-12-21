import SwiftUI

/// Reading the coordinator here scopes Observation to the calendar label rather than either scene.
struct CalendarMenuBarLabel: View {
    let appName: String

    private var display: CalendarMenuBarDisplay { AppCore.shared.settings.calendarMenuBarDisplay }
    private var coordinator: CalendarCoordinator { AppCore.shared.calendarCoordinator }

    var body: some View {
        switch (display, coordinator.menuBarEvent, coordinator.menuBarTaskSummary) {
        case (.disabled, _, _):
            EmptyView()
        case (.meetingIcon, let meeting?, _):
            icon(meeting.link?.provider.sfSymbol ?? "calendar", describing: meeting.title)
        case (.meetingTitle, let meeting?, _):
            HStack(spacing: Theme.Spacing.xs) {
                if let color = meeting.calendarColor {
                    Image(nsImage: color.menuBarDot).accessibilityHidden(true)
                }
                title(summary(for: meeting))
            }
        case (.meetingIcon, nil, let summary?):
            icon(summary.sfSymbol, describing: summary.titleText ?? "Google Tasks")
        case (.meetingTitle, nil, let summary?):
            HStack(spacing: Theme.Spacing.xs) {
                Image(systemName: summary.sfSymbol).accessibilityHidden(true)
                title(summary.titleText ?? "")
            }
        case (.meetingTitle, nil, nil) where !coordinator.hasUpcomingMenuBarEvent:
            title("No upcoming events")
        case (_, nil, nil):
            icon("calendar", describing: "no current meeting")
        }
    }

    private func icon(_ symbol: String, describing description: String) -> some View {
        Image(systemName: symbol).accessibilityLabel("\(appName): \(description)")
    }

    private func title(_ text: String) -> some View {
        Text(text).accessibilityLabel("\(appName): \(text)")
    }

    private func summary(for meeting: MeetingEvent) -> String {
        let countdown = UpcomingWindow.menuBarCountdown(
            for: meeting, now: AppCore.shared.meetingClock.now)
        return "\(MenuBarSummary.title(meeting.title)) • \(countdown)"
    }
}

/// Calendar actions only: the launcher item carries the app's menu, and neither repeats the other.
struct CalendarMenuBarMenu: View {
    var body: some View {
        // A macOS menu drops a label's icon unless the style asks for it.
        Group {
            let coordinator = AppCore.shared.calendarCoordinator
            if let meeting = coordinator.menuBarEvent {
                Section {
                    Button("Open in Calendar", systemImage: "calendar") {
                        coordinator.openInCalendar(meeting)
                    }
                    Button("Dismiss Event", systemImage: "xmark.circle") {
                        coordinator.dismissMenuBarEvent(meeting)
                    }
                }
            }
            if coordinator.googleTasksNeedsReauth {
                Section {
                    Button("Reconnect Google Tasks…", systemImage: "exclamationmark.triangle") {
                        AppCore.shared.settingsCoordinator.showSettings(tab: .calendar)
                    }
                }
            }
            MenuBarAgenda()
            if coordinator.googleTasksConnected {
                Section {
                    Button("Open Google Calendar", systemImage: "safari") {
                        coordinator.openGoogleCalendar()
                    }
                    Button(
                        coordinator.isRefreshingGoogleTasks
                            ? "Refreshing Google Tasks…" : "Refresh Google Tasks",
                        systemImage: "arrow.clockwise"
                    ) {
                        coordinator.refreshGoogleTasks()
                    }
                    .disabled(coordinator.isRefreshingGoogleTasks)
                }
            }
            Section {
                Button("Calendar Settings…", systemImage: "gearshape") {
                    AppCore.shared.settingsCoordinator.showSettings(tab: .calendar)
                }
                .keyboardShortcut(",")
            }
        }
        .labelStyle(.titleAndIcon)
    }
}

/// The span's remaining meetings and Google Tasks by day.
private struct MenuBarAgenda: View {
    var body: some View {
        let now = AppCore.shared.meetingClock.now
        let today = TaskDay.today(now: now, calendar: .current)
        let agenda = AppCore.shared.calendarCoordinator.menuBarAgenda
        if !agenda.overdueTasks.isEmpty {
            Section("Overdue · \(agenda.overdueTasks.count)") {
                ForEach(agenda.overdueTasks) { task in
                    MenuBarTaskRow(
                        task: task,
                        dateLabel: task.overdueDay(relativeTo: today)?.shortLabel(
                            calendar: .current),
                        isOverdue: true)
                }
            }
        }
        ForEach(agenda.days) { group in
            Section(group.day.title(calendar: .current)) {
                ForEach(group.meetings) { meeting in
                    Button {
                        AppCore.shared.calendarCoordinator.openInCalendar(meeting)
                    } label: {
                        Label {
                            Text("\(MeetingTimeFormat.range(of: meeting)) \(meeting.title)")
                        } icon: {
                            CalendarSymbol(
                                name: meeting.isInProgress(now: now) ? "circle.fill" : "circle",
                                color: meeting.calendarColor)
                        }
                    }
                }
                ForEach(group.tasks) { task in
                    MenuBarTaskRow(task: task, dateLabel: nil, isOverdue: false)
                }
            }
        }
    }
}

private struct MenuBarTaskRow: View {
    let task: AgendaTask
    let dateLabel: String?
    let isOverdue: Bool

    private var isCompleting: Bool {
        AppCore.shared.googleTasksStore.completingTaskIDs.contains(task.id)
    }

    private var rowTitle: String {
        guard let dateLabel else { return task.title }
        return "\(task.title) · \(dateLabel)"
    }

    var body: some View {
        Menu {
            Button(
                isCompleting ? "Completing…" : "Mark Complete",
                systemImage: "checkmark.circle"
            ) {
                AppCore.shared.calendarCoordinator.completeTask(task)
            }
            .disabled(isCompleting)
            Button("Open in Google Tasks", systemImage: "arrow.up.right.square") {
                AppCore.shared.calendarCoordinator.openGoogleTask(task)
            }
        } label: {
            Label {
                Text(rowTitle)
            } icon: {
                Image(systemName: isOverdue ? "exclamationmark.square" : "square")
            }
        }
    }
}

/// A symbol in the event's calendar colour, where a menu would otherwise ink it like its text.
private struct CalendarSymbol: View {
    let name: String
    let color: MeetingEvent.CalendarColor?

    var body: some View {
        if let image = color?.menuSymbol(name) {
            Image(nsImage: image)
        } else {
            Image(systemName: name)
        }
    }
}

/// Neither image is a template, so the status bar and its menu keep the colour rather than ink it.
extension MeetingEvent.CalendarColor {
    fileprivate var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }

    fileprivate var menuBarDot: NSImage {
        let size = NSSize(width: Theme.Size.colorDot, height: Theme.Size.colorDot)
        let image = NSImage(size: size, flipped: false) { rect in
            nsColor.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    fileprivate func menuSymbol(_ name: String) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(
            pointSize: NSFont.menuFont(ofSize: 0).pointSize, weight: .regular
        ).applying(NSImage.SymbolConfiguration(paletteColors: [nsColor]))
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        image?.isTemplate = false
        return image
    }
}

@MainActor
private enum MeetingTimeFormat {
    private static let formatter: Date.FormatStyle = .dateTime.hour().minute()

    static func clock(_ date: Date) -> String { date.formatted(formatter) }

    /// Two clocks rather than the interval style, which drops a shared AM/PM and dates midnight.
    static func range(of meeting: MeetingEvent) -> String {
        "\(clock(meeting.start)) – \(clock(meeting.end))"
    }
}
