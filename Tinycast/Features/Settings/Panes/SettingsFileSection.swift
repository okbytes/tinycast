import SwiftUI
import UniformTypeIdentifiers

/// settings.json: where it is, what is wrong with it, and taking another in its place.
struct SettingsFileSection: View {
    @Environment(AppCore.self) private var core
    @State private var choosingFile = false
    /// The file picked, held while the dialog asks.
    @State private var candidate: URL?
    @State private var failure: String?

    private var path: String {
        (AppPaths.settingsFile().path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
    }

    var body: some View {
        Section {
            LabeledContent {
                Button("Import…") { choosingFile = true }
                Button("Show in Finder") { AppLauncher.showInFinder(AppPaths.settingsFile()) }
            } label: {
                SettingsRowTitle(.generalSettingsFile, "Settings file")
                Text(path).textSelection(.enabled)
            }
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.json]) { result in
                candidate = try? result.get()
            }
            .confirmationDialog(
                "Replace your settings with this file?", isPresented: isPresented($candidate),
                titleVisibility: .visible, presenting: candidate
            ) { url in
                Button("Replace Settings", role: .destructive) { replace(with: url) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text(
                    "What it leaves out stays as it is. Your current settings are kept as settings.previous.json."
                )
            }
            .alert(
                "Couldn’t Import Settings", isPresented: isPresented($failure), presenting: failure
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: {
                Text($0)
            }
            if let problem = SettingsFileIssue.summary(core.settingsFileIssues) {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        } header: {
            SettingsSectionHeader(.generalSettingsFile)
        }
    }

    private func replace(with url: URL) {
        do throws(SettingsFileIssue) {
            try core.importSettings(from: url)
            core.showMessage("Settings imported")
        } catch {
            failure = "The file \(error.message). Your settings weren’t changed."
        }
    }

    private func isPresented<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}
