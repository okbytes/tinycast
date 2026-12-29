import AppKit
import SwiftUI

/// Searchable list of installed apps, drawn from the launcher's own index.
struct AppPickerPopover: View {
    /// Bundle IDs to leave out — the ones already chosen.
    var excluded: Set<String> = []
    let onSelect: (String) -> Void

    @Environment(AppIndex.self) private var appIndex
    @State private var query = ""

    private var candidates: [AppEntry] {
        (query.isEmpty ? appIndex.apps : appIndex.matches(query))
            .filter { $0.kind == .application }
            .filter { $0.bundleID.map { !excluded.contains($0) } ?? false }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search apps…", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(Theme.Spacing.md)
            Divider()
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(candidates) { app in
                        row(title: app.name, icon: app.icon) {
                            if let id = app.bundleID { onSelect(id) }
                        }
                    }
                }
                .padding(Theme.Spacing.sm)
            }
        }
        .frame(width: 220, height: 240)
    }

    private func row(title: String, icon: NSImage, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.lg) {
                Image(nsImage: icon).resizable()
                    .frame(width: 20, height: 20)
                Text(title)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.Spacing.md)
            .padding(.vertical, Theme.Spacing.sm)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
