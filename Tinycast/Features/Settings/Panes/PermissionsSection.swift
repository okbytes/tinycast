import Combine
import SwiftUI

/// What macOS lets Tinycast do, each row with the pane that changes it.
struct PermissionsSection: View {
    var body: some View {
        Section {
            AccessibilityRow()
            FullDiskAccessRow()
        } header: {
            SettingsSectionHeader(.generalPermissions)
        }
    }
}

private struct AccessibilityRow: View {
    @State private var access = Permissions.appControlAccess()
    private let refreshTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        LabeledContent {
            PermissionStatus(
                title: access.rawValue,
                symbol: access == .granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                tint: access == .granted ? .green : .orange)
            Button(access == .notGranted ? "Grant Access…" : "Open…") {
                Permissions.openAccessibilitySettings()
            }
            .accessibilityLabel("Open Accessibility settings")
            .help("Opens Privacy & Security › \(Permissions.appControlName).")
        } label: {
            SettingsRowTitle(.generalPermissions, "Accessibility")
            Text("For pasting and window management.")
        }
        .onReceive(refreshTimer) { _ in
            let current = Permissions.appControlAccess()
            if current != access { access = current }
        }
    }
}

private struct FullDiskAccessRow: View {
    @State private var isGranted = Permissions.hasFullDiskAccess()

    var body: some View {
        LabeledContent {
            PermissionStatus(
                title: isGranted ? "Granted" : "Not granted",
                symbol: isGranted ? "checkmark.circle.fill" : "minus.circle",
                tint: isGranted ? .green : .secondary)
            Button("Open…") { Permissions.openFullDiskAccessSettings() }
                .accessibilityLabel("Open Full Disk Access settings")
                .help("Opens Privacy & Security › Full Disk Access.")
        } label: {
            SettingsRowTitle(.generalPermissions, "Full Disk Access")
            Text("Optional. Lets Uninstall find protected app files.")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isGranted = Permissions.hasFullDiskAccess()
        }
    }
}

private struct PermissionStatus: View {
    let title: String
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(title)
        }
        .foregroundStyle(tint)
        .padding(.trailing, Theme.Spacing.sm)
    }
}
