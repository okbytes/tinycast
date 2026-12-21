import SwiftUI

struct CalendarSettingsView: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @Environment(CalendarStore.self) private var store
    @Environment(GoogleTasksStore.self) private var googleTasks

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Toggle(isOn: enabledBinding) {
                    SettingsFeatureToggleLabel(
                        anchor: .calendarCalendar, title: "Enable calendar",
                        subtitle:
                            "Reads \(settings.calendarSpan.possessivePhrase) events from macOS "
                            + "Calendar for the menu bar. Nothing leaves this Mac.")
                }
            }
            .settingsAnchor(.calendarCalendar)

            if settings.calendarEnabled, store.access == .notDetermined {
                Section {
                    SettingsRow(
                        title: "Calendar access is needed",
                        subtitle: "Needed to read events for the menu bar."
                    ) {
                        Button("Allow Calendar Access…") {
                            core.calendarCoordinator.setCalendarEnabled(true)
                        }
                    }
                }
            } else if store.access == .denied {
                Section {
                    SettingsRow(
                        title: "Calendar access is off",
                        subtitle: "Allow it in Privacy & Security ▸ Calendars."
                    ) {
                        Button("Open System Settings…") { Permissions.openCalendarSettings() }
                    }
                }
            }

            GoogleTasksSettingsSection()

            Section {
                Picker(selection: $settings.calendarMenuBarDisplay) {
                    ForEach(CalendarMenuBarDisplay.allCases) { display in
                        Text(display.title).tag(display)
                    }
                } label: {
                    SettingsRowTitle(.calendarMenuBar, "Calendar in Menu Bar")
                    Text("Separate from the Tinycast icon.")
                }
                Picker(selection: $settings.calendarSpan) {
                    ForEach(MeetingSpan.allCases) { span in
                        Text(span.title).tag(span)
                    }
                } label: {
                    SettingsRowTitle(.calendarMenuBar, "Days to Show")
                    Text("Listed in the menu.")
                }
                Picker(selection: $settings.menuBarEvents) {
                    ForEach(MenuBarEvents.allCases) { lead in
                        Text(lead.title).tag(lead)
                    }
                } label: {
                    SettingsRowTitle(.calendarMenuBar, "Show Upcoming Events")
                    Text("When the next event appears.")
                }
                .settingsEnabled(settings.calendarMenuBarDisplay != .disabled)
                Toggle(isOn: $settings.menuBarLinkedEventsOnly) {
                    SettingsRowTitle(.calendarMenuBar, "Only show events with meetings")
                }
                .toggleStyle(.checkbox)
                .settingsEnabled(settings.calendarMenuBarDisplay != .disabled)
                Toggle(isOn: $settings.calendarMenuBarHidesWhenEmpty) {
                    SettingsRowTitle(.calendarMenuBar, "Hide when there are no upcoming events")
                }
                .toggleStyle(.checkbox)
                .settingsEnabled(settings.calendarMenuBarDisplay != .disabled)
                Toggle(isOn: $settings.calendarShowTaskCountInMenuBar) {
                    SettingsRowTitle(.calendarMenuBar, "Show task count in menu bar")
                }
                .toggleStyle(.checkbox)
                .settingsEnabled(
                    settings.calendarMenuBarDisplay != .disabled && googleTasks.isConnected)
                Picker(selection: $settings.hideCurrentEvent) {
                    ForEach(HideCurrentEvent.allCases) { hide in
                        Text(hide.title).tag(hide)
                    }
                } label: {
                    SettingsRowTitle(.calendarMenuBar, "Hide Current Event")
                    Text("Once it has started.")
                }
                .settingsEnabled(settings.calendarMenuBarDisplay != .disabled)
            } header: {
                SettingsSectionHeader(.calendarMenuBar)
            }
            .settingsEnabled(settings.calendarEnabled || googleTasks.isConnected)

            CalendarPickerSection()
                .settingsEnabled(settings.calendarEnabled)
        }
        .formStyle(.grouped)
        .settingsScrollTarget(.calendar)
        .releasesFocusOnOutsideClick()
        // Snapshots reload only while running, so a grant made in Settings lands on appear.
        .onAppear { store.refreshAccess() }
    }

    /// Routed through the coordinator so enabling, which is also consent, confirms first.
    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { settings.calendarEnabled },
            set: { core.calendarCoordinator.setCalendarEnabled($0) }
        )
    }
}

/// Optional per-Mac Google Tasks connection and task-list picker; never synced or backed up.
private struct GoogleTasksSettingsSection: View {
    @Environment(AppCore.self) private var core
    @Environment(GoogleTasksStore.self) private var googleTasks

    var body: some View {
        Section {
            connectionRow

            if let error = googleTasks.lastError, !googleTasks.needsReauth {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if googleTasks.isConnected {
                if googleTasks.taskLists.isEmpty {
                    Text(googleTasks.isRefreshing ? "Loading task lists…" : "No task lists found.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                } else {
                    ForEach(googleTasks.taskLists) { list in
                        GoogleTaskListRow(list: list)
                    }
                }
            }
        } header: {
            SettingsSectionHeader(.calendarGoogleTasks)
        }
    }

    @ViewBuilder
    private var connectionRow: some View {
        if !googleTasks.hasCredentials {
            SettingsRow(
                title: "Connect with Google Cloud Personal mode",
                subtitle:
                    "Import a Desktop OAuth client JSON to show and complete Google Tasks in the "
                    + "menu bar. macOS Calendar events never leave this Mac.",
                subtitleLineLimit: 3
            ) {
                Button("Import OAuth JSON…") {
                    core.calendarCoordinator.importGoogleCredentials()
                }
            }
        } else if googleTasks.isConnecting {
            SettingsRow(
                title: "Waiting for Google sign-in…",
                subtitle: googleTasks.clientIDPreview
            ) {
                HStack(spacing: Theme.Spacing.sm) {
                    ProgressView().controlSize(.small)
                    Button("Cancel") {
                        core.calendarCoordinator.cancelGoogleTasksConnect()
                    }
                }
            }
        } else if googleTasks.isConnected {
            SettingsRow(
                title: googleTasks.needsReauth ? "Sign-in expired" : "Connected",
                subtitle: connectedSubtitle,
                subtitleLineLimit: 2
            ) {
                HStack(spacing: Theme.Spacing.sm) {
                    if googleTasks.needsReauth {
                        Button("Reconnect…") {
                            core.calendarCoordinator.connectGoogleTasks()
                        }
                    } else {
                        Button("Refresh") {
                            core.calendarCoordinator.refreshGoogleTasks()
                        }
                        .disabled(googleTasks.isRefreshing)
                    }
                    Button("Disconnect") {
                        core.calendarCoordinator.disconnectGoogleTasks()
                    }
                }
            }
        } else {
            SettingsRow(
                title: "OAuth credentials ready",
                subtitle: googleTasks.clientIDPreview.map { "Client: \($0)" }
                    ?? "Desktop OAuth JSON stored in Keychain.",
                subtitleLineLimit: 2
            ) {
                HStack(spacing: Theme.Spacing.sm) {
                    Button("Connect…") {
                        core.calendarCoordinator.connectGoogleTasks()
                    }
                    Button("Replace JSON…") {
                        core.calendarCoordinator.importGoogleCredentials()
                    }
                    Button("Remove") {
                        core.calendarCoordinator.removeGoogleCredentials()
                    }
                }
            }
        }
    }

    private var connectedSubtitle: String {
        if googleTasks.needsReauth {
            return "Google sign-in expired. Reconnect to resume syncing tasks."
        }
        let count = googleTasks.tasks.count
        let tasksText = count == 1 ? "1 active task" : "\(count) active tasks"
        if let preview = googleTasks.clientIDPreview {
            return "\(tasksText) · \(preview)"
        }
        return tasksText
    }
}

private struct GoogleTaskListRow: View {
    let list: GoogleTaskList
    @Environment(GoogleTasksStore.self) private var googleTasks

    var body: some View {
        SettingsRow(title: list.title) {
            Toggle("", isOn: binding)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .accessibilityLabel("Include \(list.title) in tasks")
        }
    }

    private var binding: Binding<Bool> {
        Binding(
            get: { googleTasks.isEnabled(list) },
            set: { googleTasks.setEnabled($0, for: list) }
        )
    }
}

/// Machine-local by nature, so these live on the store and never travel in a backup.
private struct CalendarPickerSection: View {
    @Environment(CalendarStore.self) private var store
    @State private var query = ""

    private var calendars: [MeetingCalendar] {
        guard !query.isEmpty else { return store.calendars }
        return store.calendars.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.accountName.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        Section {
            SettingsFilterField(prompt: "Search calendars…", query: $query)

            if calendars.isEmpty {
                Text(emptyMessage)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                ForEach(calendars) { calendar in
                    CalendarRow(calendar: calendar)
                }
            }
        } header: {
            SettingsSectionHeader(.calendarCalendars)
        }
    }

    private var emptyMessage: String {
        if !query.isEmpty { return "No matches for “\(query)”." }
        return store.access == .granted ? "No calendars on this Mac." : "Nothing to show yet."
    }
}

private struct CalendarRow: View {
    let calendar: MeetingCalendar
    @Environment(CalendarStore.self) private var store

    var body: some View {
        SettingsRow(title: calendar.title, subtitle: calendar.accountName) {
            Toggle("", isOn: binding)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .accessibilityLabel("Include \(calendar.title) in meetings")
        }
    }

    private var binding: Binding<Bool> {
        Binding(
            get: { store.isEnabled(calendar) },
            set: { store.setEnabled($0, for: calendar) }
        )
    }
}
