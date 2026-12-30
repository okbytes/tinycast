// Contract tests for settings.json: its layout, its values, its text, and the repository behind it.

import Foundation
import Observation

@main
@MainActor
struct SettingsFileTest {
    static var failures = 0

    static func main() async throws {
        testLayout()
        testValues()
        testFormat()
        testParseIssues()
        try await testRepository()
        try testCommit()
        try testReplace()
        try await testUnreadable()
        try await testConcurrentEdits()
        try await testSymlink()
        testPaths()

        print(failures == 0 ? "\nALL PASSED" : "\n\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: - Layout

    private static func testLayout() {
        let malformed = SettingsFileKey.allCases.filter { key in
            key.rawValue.split(separator: ".", omittingEmptySubsequences: false).count != 2
                || key.section.isEmpty || key.name.isEmpty
        }
        check("every key is one section and one name", malformed.isEmpty)

        var closed: Set<String> = []
        var current: String?
        var reopened: [String] = []
        for key in SettingsFileKey.allCases where key.section != current {
            if let current { closed.insert(current) }
            if closed.contains(key.section) { reopened.append(key.section) }
            current = key.section
        }
        check("each section's keys are declared together", reopened.isEmpty)
        check(
            "Key Overrides leads, so a hyper chord below it reads; the rest follow the sidebar",
            SettingsFileKey.sections == [
                "keyOverrides", "general", "search", "applications", "systemActions", "commands",
                "windowManagement", "clipboard", "emoji"
            ])

        testCoverage()
    }

    private static func testCoverage() {
        let mirrored = SettingsFileCoverage.mirrored
        let excluded = SettingsFileCoverage.deliberatelyExcluded
        let external = SettingsFileCoverage.externallySourced

        let uncovered = AppSettingsKey.allCases.filter { mirrored[$0] == nil && excluded[$0] == nil }
        check("every AppSettingsKey is mirrored in settings.json or excluded", uncovered.isEmpty)

        let bothWays = AppSettingsKey.allCases.filter { mirrored[$0] != nil && excluded[$0] != nil }
        check("no AppSettingsKey is both mirrored and excluded", bothWays.isEmpty)

        let mirroredFileKeys = Array(mirrored.values)
        let uniqueFileKeys = Set(mirroredFileKeys)
        check("no two AppSettingsKeys claim the same SettingsFileKey", mirroredFileKeys.count == uniqueFileKeys.count)

        let uncoveredFileKeys = SettingsFileKey.allCases.filter {
            !uniqueFileKeys.contains($0) && external[$0] == nil
        }
        check("every SettingsFileKey is backed by AppSettings or externally sourced", uncoveredFileKeys.isEmpty)

        let overlappingExternal = external.keys.filter { uniqueFileKeys.contains($0) }
        check("no SettingsFileKey is both mirrored and externally sourced", overlappingExternal.isEmpty)

        let emptyReasons = excluded.filter { _, reason in
            let trimmed = reason.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty
        }
        check("every settings.json exclusion carries a real reason", emptyReasons.isEmpty)
    }

    // MARK: - Values

    private enum Flavor: String, CaseIterable, SettingsFileRawValue {
        case vanilla, mint
    }

    private enum Keep: Int, CaseIterable, SettingsFileToken {
        case week = 7
        case forever = -1

        var settingsToken: SettingsFileJSON {
            switch self {
            case .week: 7
            case .forever: "forever"
            }
        }
    }

    private static func testValues() {
        check("a bool reads", Bool(settingsJSON: .bool(false)) == false)
        check("a number is not a bool", Bool(settingsJSON: 1) == nil)
        check("a quoted bool is not a bool", Bool(settingsJSON: "true") == nil)
        check("a whole number reads as an Int", Int(settingsJSON: 30) == 30)
        check("a fraction is not an Int", Int(settingsJSON: .number(1.5)) == nil)
        check("a quoted number is not an Int", Int(settingsJSON: "30") == nil)
        check("a string reads", String(settingsJSON: "é/x") == "é/x")
        check(
            "a list reads whole",
            [String](settingsJSON: .array(["a", "b"])) == ["a", "b"])
        check(
            "one bad element rejects the list rather than shortening it",
            [String](settingsJSON: .array(["a", 1])) == nil)
        check("null reads as an absent optional", String?(settingsJSON: .null) == .some(nil))
        check("a value reads as a present optional", String?(settingsJSON: "x") == .some("x"))
        check("a wrong type is not an optional", String?(settingsJSON: 1) == nil)
        check("an optional writes null", (nil as String?).settingsJSON == .null)
        check("a raw enum reads its raw value", Flavor(settingsJSON: "mint") == .mint)
        check("a raw enum rejects an unknown one", Flavor(settingsJSON: "chocolate") == nil)
        check("a raw enum writes its raw value", Flavor.vanilla.settingsJSON == "vanilla")
        check("a token enum reads a number", Keep(settingsJSON: 7) == .week)
        check("a token enum reads its word", Keep(settingsJSON: "forever") == .forever)
        check("a sentinel's raw number is not its spelling", Keep(settingsJSON: -1) == nil)
        check("a token enum writes its word", Keep.forever.settingsJSON == "forever")
    }

    // MARK: - Text

    private static func testFormat() {
        let values: [SettingsFileKey: SettingsFileJSON] = [
            .windowCommands: .object([]),
            .launcherShortcut: .null,
            .searchScopes: .array(["/Applications", "~/Applications"]),
            .showInMenuBar: true,
            .launcherShowsSuggestions: "say \"hi\"\\ / é\n\t\u{01}",
            .clipboardDisabledApps: .array([]),
            .clipboardRetention: 5,
            .windowCenterWidth: .number(-1.5)
        ]
        let golden = """
            {
              "general": {
                "launcherShortcut": null,
                "showInMenuBar": true
              },
              "search": {
                "showsSuggestions": "say \\"hi\\"\\\\ / é\\n\\t\\u0001"
              },
              "applications": {
                "searchScopes": [
                  "/Applications",
                  "~/Applications"
                ]
              },
              "windowManagement": {
                "centerWidthPercent": -1.5,
                "commands": {}
              },
              "clipboard": {
                "retentionDays": 5,
                "disabledApps": []
              }
            }

            """
        let rendered = String(bytes: SettingsFileFormat.render(values), encoding: .utf8) ?? ""
        check("the file prints in key order with two-space indents", rendered == golden)
        if rendered != golden { print(rendered) }

        let parsed = try? SettingsFileFormat.parse(SettingsFileFormat.render(values))
        check("a printed file reads back to the same values", parsed?.values == values)
        check("a printed file reads back with no issues", parsed?.issues == [])
    }

    private static func testParseIssues() {
        do {
            _ = try SettingsFileFormat.parse(Data("{\n  \"general\": x\n}".utf8))
            check("invalid JSON throws", false)
        } catch {
            guard case .invalidJSON(let detail) = error else {
                return check("invalid JSON throws", false)
            }
            check("invalid JSON names the line", detail.contains("line 2"))
        }
        do {
            _ = try SettingsFileFormat.parse(Data("[1]".utf8))
            check("a file that is not an object throws", false)
        } catch {
            check("a file that is not an object throws", error == .notAnObject(nil))
        }

        let text = #"{"bogus": {}, "general": {"nope": 1, "showInMenuBar": false}, "search": 3}"#
        let parsed = try? SettingsFileFormat.parse(Data(text.utf8))
        check("a known key reads", parsed?.values[.showInMenuBar] == false)
        check(
            "unknown sections and keys, and a section that is no object, are each reported",
            parsed?.issues == [
                .unknownSetting("bogus"), .unknownSetting("general.nope"), .notAnObject("search")
            ])
        check(
            "the HUD line names the first issue and counts the rest",
            SettingsFileIssue.summary([.unknownSetting("a.b"), .unwritable])
                == "settings.json: unknown setting “a.b” (+1 more)")
        check("no issues, no HUD", SettingsFileIssue.summary([]) == nil)
    }

    // MARK: - Repository

    @Observable
    final class Fixture {
        var shows = true
        var width = 0
        var name: String?
        var scopes = ["/Applications"]
    }

    private static func bindings(_ fixture: Fixture) -> [SettingsFileBinding] {
        [
            SettingsFileBinding(.showInMenuBar, fixture, \.shows),
            SettingsFileBinding(.windowCenterWidth, fixture, \.width) {
                (0...90).contains($0) ? $0 : nil
            },
            SettingsFileBinding(.launcherShortcut, fixture, \.name),
            SettingsFileBinding(.searchScopes, fixture, \.scopes)
        ]
    }

    private static func testRepository() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "tinycast/settings.json")

        let first = Fixture()
        first.width = 15
        SettingsFileRepository(fileURL: url, bindings: bindings(first)).start()
        check(
            "a missing file is written from the current settings, folder and all",
            contents(of: url).contains(#""centerWidthPercent": 15"#))

        let edited = #"{"general": {"showInMenuBar": false}, "windowManagement": {"centerWidthPercent": 30}}"#
        try write(edited, to: url)
        let fixture = Fixture()
        fixture.scopes = ["/Custom"]
        let synced = SettingsFileRepository(fileURL: url, bindings: bindings(fixture))
        var reported: [[SettingsFileIssue]] = []
        synced.onIssues = { reported.append($0) }
        synced.start()
        check("an import sets what the file names", !fixture.shows && fixture.width == 30)
        check("a key the file leaves out keeps its value", fixture.scopes == ["/Custom"])
        check("an import leaves the file as it was written", contents(of: url) == edited)
        check("a clean read reports no issues", reported == [[]])

        try write(#"{"general": {"showInMenuBar": false}, "windowManagement": {"centerWidthPercent": 999}}"#, to: url)
        await settle { reported.last?.isEmpty == false }
        check("a rejected value keeps the current one", fixture.width == 30)
        check("a rejected value is reported", reported.last == [.invalidValue(.windowCenterWidth)])

        try write(#"{"general": {"showInMenuBar": true}, "windowManagement": {"centerWidthPercent": "45"}}"#, to: url)
        await settle { fixture.shows }
        check("a wrong-type value leaves a valid sibling applicable", fixture.shows && fixture.width == 30)

        try write(#"{"windowManagement": {"centerWidthPercent": 45}}"#, to: url)
        await settle { fixture.width == 45 }
        check("an edit made elsewhere applies", fixture.width == 45)
        check("a key removed from the file keeps its value", fixture.shows)

        fixture.width = 60
        await settle(within: .seconds(2)) { contents(of: url).contains(#""centerWidthPercent": 60"#) }
        check("a change is saved", contents(of: url).contains(#""centerWidthPercent": 60"#))
        check("with every other key written back", contents(of: url).contains(#""searchScopes""#))
        let issuesBeforeEcho = reported.count
        try await Task.sleep(for: .milliseconds(400))
        check(
            "the monitor's echo of a save is not taken for an edit",
            reported.count == issuesBeforeEcho)
        check("and changes nothing", fixture.width == 60 && fixture.shows)

        fixture.name = "ABC"
        // Long enough for the change to schedule its save, well short of the save's own delay.
        try await Task.sleep(for: .milliseconds(50))
        synced.flush()
        check("flush writes a pending change at once", contents(of: url).contains(#""ABC""#))

        fixture.name = "Immediate"
        synced.flush()
        check("a same-turn quit also flushes", contents(of: url).contains(#""Immediate""#))
    }

    private static func testCommit() throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "settings.json")
        try write(#"{"general": {"showInMenuBar": false}}"#, to: url)

        let fixture = Fixture()
        var shownAtCommit: Bool?
        let moved = SettingsFileIssue.invalidEntry(.showInMenuBar, "moved")
        let repository = SettingsFileRepository(fileURL: url, bindings: bindings(fixture)) {
            shownAtCommit = fixture.shows
            return [moved]
        }
        var reported: [[SettingsFileIssue]] = []
        repository.onIssues = { reported.append($0) }
        repository.start()
        check("commit runs once every key has applied", shownAtCommit == false)
        check("and what it reports joins the file's issues", reported == [[moved]])
    }

    private static func testReplace() throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "settings.json")
        try write(#"{"windowManagement": {"centerWidthPercent": 30}}"#, to: url)
        let fixture = Fixture()
        let repository = SettingsFileRepository(fileURL: url, bindings: bindings(fixture))
        var reported: [[SettingsFileIssue]] = []
        repository.onIssues = { reported.append($0) }
        repository.start()
        fixture.scopes = ["/Mine"]
        // Not yet saved, and named by the import, which has to win.
        fixture.width = 40
        let imported = #"{"windowManagement": {"centerWidthPercent": 60}, "general": {"gone": 1}}"#
        try repository.replace(with: Data(imported.utf8))
        check("an import outranks a change still waiting to be saved", fixture.width == 60)
        check("what it leaves out stays", fixture.scopes == ["/Mine"])
        check("what it can't use is reported", reported.contains([.unknownSetting("general.gone")]))
        let saved = try SettingsFileFormat.parse(Data(contentsOf: url))
        check(
            "the file ends up whole, without the stray key",
            saved.issues.isEmpty && saved.values[.windowCenterWidth] == 60
                && saved.values[.searchScopes] == .array(["/Mine"]))
        let previous = try SettingsFileFormat.parse(Data(contentsOf: repository.previousURL))
        check(
            "the settings it replaced are kept beside it, the unsaved change included",
            previous.values[.windowCenterWidth] == 40 && previous.values[.searchScopes] == .array(["/Mine"]))

        for (text, issue) in [
            ("{", nil), ("[]", .notAnObject(nil)), ("{}", .noSettings),
            (#"{"name": "package", "general": {"x": 1}}"#, .noSettings)
        ] as [(String, SettingsFileIssue?)] {
            do throws(SettingsFileIssue) {
                try repository.replace(with: Data(text.utf8))
                check("\(text) is refused", false)
            } catch {
                check("\(text) is refused", issue == nil || error == issue)
            }
        }
        check("and a refused file changes nothing", fixture.width == 60)
        let kept = try SettingsFileFormat.parse(Data(contentsOf: repository.previousURL))
        check("not even the copy kept", kept == previous)
    }

    private static func testUnreadable() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "settings.json")
        try write("{}", to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        let fixture = Fixture()
        let repository = SettingsFileRepository(fileURL: url, bindings: bindings(fixture))
        var reported: [[SettingsFileIssue]] = []
        repository.onIssues = { reported.append($0) }
        repository.start()
        check("a file that can't be read is reported", reported == [[.unreadable]])
        fixture.width = 30
        try await Task.sleep(for: .milliseconds(50))
        repository.flush()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        check("a local edit after a failed import leaves the file intact", contents(of: url) == "{}")

        let target = folder.appending(path: "dotfiles.json")
        let link = folder.appending(path: "link.json")
        try write("{}", to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let second = Fixture()
        let synced = SettingsFileRepository(fileURL: link, bindings: bindings(second))
        var issues: [SettingsFileIssue] = []
        synced.onIssues = { issues += $0 }
        synced.start()
        second.width = 15
        try await Task.sleep(for: .milliseconds(50))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: target.path)
        synced.flush()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        check("a save-time read failure is reported", issues.contains(.unreadable))
        check("a save-time read failure protects the dotfile", contents(of: target) == "{}")

        try FileManager.default.removeItem(at: target)
        let third = Fixture()
        let dangling = SettingsFileRepository(fileURL: link, bindings: bindings(third))
        var broken: [SettingsFileIssue] = []
        dangling.onIssues = { broken += $0 }
        dangling.start()
        third.width = 60
        try await Task.sleep(for: .milliseconds(50))
        dangling.flush()
        check("a dangling link is reported", broken.contains(.unreadable))
        check("a dangling link survives", (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
        check("its absent target stays absent", !FileManager.default.fileExists(atPath: target.path))
    }

    private static func testConcurrentEdits() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "settings.json")
        let fixture = Fixture()
        let repository = SettingsFileRepository(fileURL: url, bindings: bindings(fixture))
        repository.start()
        fixture.shows = false
        try await Task.sleep(for: .milliseconds(50))
        try write(#"{"general":{"showInMenuBar":true},"windowManagement":{"centerWidthPercent":30}}"#, to: url)
        repository.flush()
        check("flush keeps the edited toggle and imports a sibling", !fixture.shows && fixture.width == 30)
        let saved = try SettingsFileFormat.parse(Data(contentsOf: url))
        check("flush saves both edits", saved.values[.showInMenuBar] == false && saved.values[.windowCenterWidth] == 30)

        fixture.width = 45
        try write(#"{"general":{"showInMenuBar":true},"windowManagement":{"centerWidthPercent":30}}"#, to: url)
        await settle { contents(of: url).contains(#""centerWidthPercent": 45"#) }
        check("a monitor reload preserves a pending edit", fixture.shows && fixture.width == 45)
        let monitored = try SettingsFileFormat.parse(Data(contentsOf: url))
        check("the merged result reaches disk", monitored.values[.windowCenterWidth] == 45)

        try write("{", to: url)
        fixture.width = 60
        repository.flush()
        check("an invalid external edit remains intact", contents(of: url) == "{")
        try write(#"{"general":{"showInMenuBar":false},"windowManagement":{"centerWidthPercent":45}}"#, to: url)
        await settle(within: .seconds(2)) { contents(of: url).contains(#""centerWidthPercent": 60"#) }
        check("a readable file resumes sync with the pending edit", !fixture.shows && fixture.width == 60)
        check("the recovered file receives the pending edit", contents(of: url).contains(#""centerWidthPercent": 60"#))
        withExtendedLifetime(repository) {}
    }

    private static func testSymlink() async throws {
        let folder = scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appending(path: "dotfiles/settings.json")
        let link = folder.appending(path: "config/settings.json")
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write("{}", to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let fixture = Fixture()
        let repository = SettingsFileRepository(fileURL: link, bindings: bindings(fixture))
        repository.start()
        fixture.width = 15
        repository.flush()
        let attributes = try FileManager.default.attributesOfItem(atPath: link.path)
        check(
            "a symlinked file stays a symlink",
            attributes[.type] as? FileAttributeType == .typeSymbolicLink)
        check(
            "and the write lands in its target",
            contents(of: target).contains(#""centerWidthPercent": 15"#))

        try FileManager.default.removeItem(at: target)
        let monitor = SettingsFileMonitor(fileURL: link)
        var seen = ""
        monitor.onChange = { seen = contents(of: link) }
        monitor.start()
        try write("restored", to: target)
        await settle(within: .seconds(4)) { seen == "restored" }
        check("the monitor finds a broken link’s returning target", seen == "restored")
        try write("changed", to: target)
        await settle(within: .seconds(3)) { seen == "changed" }
        check("the restored target stays under observation", seen == "changed")
        withExtendedLifetime(monitor) {}
    }

    // MARK: - Paths

    private static func testPaths() {
        let expected = [
            ("com.tinycast.app", "tinycast"), ("com.tinycast.app.dev", "tinycast-dev"),
            ("com.tinycast.app.beta", "tinycast-beta"), ("org.example.cast", "org.example.cast")
        ]
        for (bundleID, folder) in expected {
            check(
                "\(bundleID) keeps its settings in ~/.config/\(folder)",
                AppPaths.settingsFile(bundleID: bundleID).path.hasSuffix(
                    "/.config/\(folder)/settings.json"))
        }
    }

    // MARK: - Helpers

    private static func scratchFolder() -> URL {
        FileManager.default.temporaryDirectory.appending(
            path: "tinycast-settings-file-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private static func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    private static func contents(of url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    private static func settle(
        within timeout: Duration = .seconds(1), until condition: () -> Bool
    ) async {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline, !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func check(_ description: String, _ condition: @autoclosure () -> Bool) {
        if condition() {
            print("PASS  \(description)")
        } else {
            print("FAIL  \(description)")
            failures += 1
        }
    }
}
