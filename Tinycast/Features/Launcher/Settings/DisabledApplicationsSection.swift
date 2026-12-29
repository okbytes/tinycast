import AppKit
import SwiftUI

/// The excluded-apps control: one row per exclusion, then the picker that adds another. The caller
/// owns the label above it, so a pane can seat the list beside the command the exclusions belong to.
struct DisabledApplicationsList: View {
    @Binding var bundleIDs: [String]

    @State private var picking = false

    var body: some View {
        let apps = bundleIDs.map {
            Exclusion(id: $0, url: NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0))
        }
        let groups = Dictionary(grouping: apps) { $0.url != nil }
        rows(groups[true] ?? [])
        if let missing = groups[false] {
            DisclosureGroup("Not Installed (\(missing.count))") {
                rows(missing)
            }
        }

        Button("Add Application…") { picking = true }
            .popover(isPresented: $picking, arrowEdge: .bottom) {
                AppPickerPopover(excluded: Set(bundleIDs)) { bundleID in
                    bundleIDs.append(bundleID)
                    picking = false
                }
            }
    }

    private func rows(_ apps: [Exclusion]) -> some View {
        ForEach(apps) { app in
            DisabledAppRow(app: app) {
                bundleIDs.removeAll { $0 == app.id }
            }
        }
    }
}

/// A whole section of them, for a pane whose exclusions are a subject of their own.
struct DisabledApplicationsSection: View {
    @Binding var bundleIDs: [String]
    let anchor: SettingsAnchor
    let footer: String

    var body: some View {
        Section {
            DisabledApplicationsList(bundleIDs: $bundleIDs)
        } header: {
            SettingsSectionHeader(anchor)
        } footer: {
            Text(footer)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct Exclusion: Identifiable {
    let id: String
    let url: URL?
}

private struct DisabledAppRow: View {
    let app: Exclusion
    let onRemove: () -> Void

    @Environment(AppIndex.self) private var appIndex

    private var presentation: (name: String, icon: NSImage)? {
        guard let url = app.url else { return nil }
        IconCache.observeStyle()
        if let entry = appIndex.apps.first(where: { $0.bundleID == app.id }) {
            return (entry.name, entry.icon)
        }
        return (url.deletingPathExtension().lastPathComponent, IconCache.icon(forFile: url.path))
    }

    var body: some View {
        let presentation = presentation
        LabeledContent {
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop excluding \(presentation?.name ?? app.id)")
        } label: {
            if let presentation {
                Label {
                    Text(presentation.name).lineLimit(1)
                } icon: {
                    Image(nsImage: presentation.icon)
                        .resizable()
                        .frame(width: SettingsListMetrics.iconSize, height: SettingsListMetrics.iconSize)
                }
            } else {
                Text(app.id)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
