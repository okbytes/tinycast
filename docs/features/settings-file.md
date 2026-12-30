# Settings file

Tinycast's preferences and every shortcut, alias and hidden item live in
`~/.config/tinycast/settings.json`, always. `UserDefaults` stays the store; the file follows it, and an
edit made to the file applies at once. Replacing the file, or **Settings → General → Settings File →
Import…**, is how settings move between Macs. The machinery lives in `Features/Settings/` (`Model/`,
`Service/`, `SettingsFileSchema.swift`), and the launcher's part in `Features/Launcher/`.

## Invariants

- **`UserDefaults` is the store; the file is a mirror.** Every value keeps its `AppSettingsKey` and its
  `didSet`, and the file reads and writes through the same properties. Deleting the file never loses a
  setting. Updating the app can: a key a release renames or moves to another section is reported as
  unknown in an older file, and a launcher record that moved panes is reset from the section it no
  longer sits in. Nothing migrates the file; edit it by hand.
- **`SettingsFileSchema`'s switch is exhaustive.** A new `SettingsFileKey` case fails to build until it
  is bound to a property. `SettingsFileCoverage` is the other half: every `AppSettingsKey` is either
  mirrored or excluded with a reason, and `settings-file-test` checks nothing is left over.
- **A bad edit never costs a setting.** A key the file leaves out keeps its value; a value Tinycast
  can't use keeps the current one and is reported; an unknown key is reported and ignored; invalid JSON
  applies nothing. A record's field left out or of the wrong type keeps its value, and `null` clears
  it.
- **Applying an edited file never writes it.** Only a change made in the app, or an import, rewrites
  the file, so hand formatting stays until then.
- **An import is never one-way.** The settings it replaces are written beside the file as
  `settings.previous.json` first, and an import that can't write that copy changes nothing.
- **Content and machine state never enter it** — clipboard and calculator history, learned ranking,
  the palette's position, launch at login. Pinned emoji do: they are chosen, not gathered.

## Layout

| File | Role |
| --- | --- |
| `Settings/Model/SettingsFileKey.swift` | Every key, in file order; the raw value is its `section.name` path |
| `Settings/Model/SettingsFileJSON.swift` | An ordered JSON tree, so records print in a readable key order |
| `Settings/Model/SettingsFileValue.swift` | Value conversions; `SettingsFileRawValue` and `SettingsFileToken` for enums |
| `Settings/Model/SettingsFileBinding.swift` | One key bound to wherever its value lives |
| `Settings/Model/SettingsFileFormat.swift` | The printer and the parser |
| `Settings/Model/SettingsFileIssue.swift` | Every problem the file can have, and the HUD's line for them |
| `Settings/Model/SettingsFileCoverage.swift` | Which stored keys the file mirrors, and why the rest stay out |
| `Settings/Service/SettingsFileRepository.swift` | The sync: apply, save, reload, import |
| `Settings/Service/SettingsFileMonitor.swift` | Watches the folder and the file, a save-by-rename included |
| `Settings/SettingsFileSchema.swift` | Each key's binding, and the enum conformances |
| `HotKeys/Model/HotKeySpelling.swift` | A binding as typed text |
| `HotKeys/Service/HotKeySettingsFile.swift` | Applies chords through `HotKeyManager`, conflicts reported |
| `Launcher/Model/LauncherFileFormat.swift` | A launcher item's shortcut, alias and visibility as JSON |
| `Launcher/Service/LauncherSettingsFile.swift` | Apps, system actions, window commands, built-in and folder commands |

## Location

`~/.config/tinycast/settings.json` on stable; another channel suffixes the folder, so Dev uses
`tinycast-dev` and a fork its bundle ID. `$XDG_CONFIG_HOME` is not read, because an app opened from
Finder never sees the shell's environment. A symlink is followed and kept: the write lands in its
target, so a file linked from a dotfiles repository stays linked. If a link’s target disappears
during a save, the monitor retries once per second until it can watch the restored file.

## Sync

`AppCore` owns the repository for the life of the app.

- **At launch** the file is applied once `AppIndex`'s first scan and the command folder's first read
  are both in: every sink is wired by then, and the file's records have entries to match. A missing
  file is written; an unreadable one is reported and left alone.
- **App → file.** Every bound value is read inside `withObservationTracking`; a change saves 300 ms
  later, and the save writes only when the whole render differs from the one the two sides last agreed
  on. Writes are atomic. Quitting flushes a pending save.
- **File → app.** Two watchers, on the folder and the file, reload 150 ms after the last event. A
  reload skips its own write by comparing bytes. Problems go to a HUD, first one and a count:
  `settings.json: unknown setting “clipboard.enabeld” (+1 more)`. The same line stays under Settings
  File until a read goes cleanly.
- **Import** goes through `SettingsFileRepository.replace(with:)`. It outranks an edit still waiting to
  be saved, keeps what the file leaves out, and refuses a file that holds no Tinycast setting at all,
  so picking some other JSON is harmless.

A side effect of a setting runs from an `AppCore` `track` sink, never from a pane's `.onChange`: the file
can change a setting while no pane is open.

## The format

`keyOverrides` comes first, so a `hyper+…` chord further down reads against the Hyper key the same file
sets. The other sections follow the Settings sidebar and keys the rows of each pane. The app writes strict JSON with two
spaces of indent, every list item on its own line and a trailing newline; comments are not allowed,
because the app rewrites the file.

```json
{
  "keyOverrides": {
    "capsLock": "control",
    "rightCommand": "hyperWithShift",
    "rightOption": "meh"
  },
  "general": {
    "launcherShortcut": "cmd+space",
    "showInMenuBar": true
  },
  "clipboard": {
    "enabled": true,
    "retentionDays": 90,
    "defaultAction": "paste",
    "disabledApps": [
      "com.apple.keychainaccess",
      "com.apple.Passwords"
    ]
  }
}
```

An enum is its raw value, an unset optional is `null`, and a number with a unit names it in the key.
Where a number has a special case, the case is a word:

| Key | Values |
| --- | --- |
| `clipboard.retentionDays` | 1, 7, 30, 90, 180, 365, `"forever"` |
| `keyOverrides.capsLock` | `"off"`, `"control"`, `"option"`, `"command"` |
| `keyOverrides.rightCommand`, `rightOption` | `"off"`, `"hyperWithShift"`, `"hyper"`, `"meh"` |
| `windowManagement.centerWidthPercent` | 20 to 100 |

## Shortcut chords

`[fn+][ctrl+][option+][shift+][cmd+]key`, written in that order and read in any; `control`, `opt`,
`alt` and `command` also read. While a key holds Hyper, its chord is written `hyper+key`, as the app
shows ✦. The key is the lowercase character this Mac's keyboard types, or a name: `space`, `return`,
`enter`, `tab`, `delete`, `forward-delete`, `escape`, `left`, `right`, `up`, `down`, `home`, `end`,
`page-up`, `page-down`, `help`, `f1`–`f20`, `keypad-0`…; any other key is `key-<code>`. `cmd++` is the
plus key. Keyless bindings are `left|right ctrl|option|shift|cmd`, their `double-tap` forms,
`double-tap ctrl|option|shift|cmd`, `globe` and `double-tap globe`. The
recorder's rule holds: a chord needs ⌘, ⌥, ⌃ or fn unless its key is an F-key.

Confirmed [system shortcut overrides](hotkeys.md#overriding-a-macos-shortcut) have an explicit
`override ` prefix, as in `"override ctrl+cmd+space"`. An ordinary chord keeps using Carbon.

Every key clears the bindings it changes before any is set, and `HotKeySettingsFile.commit` sets them
once all keys have applied, so a chord the file moves — even between sections — never collides with
where it was. A chord another action still holds is reported, and the old binding stays.

## Launcher items

Each pane that lists items writes the ones with something set, as records keyed by ID:
`applications.apps` by bundle ID, `systemActions.actions` by action ID, `windowManagement.commands` by
command ID, `commands.folderCommands` by file name, and built-in commands under the pane that lists
them — `clipboard.commands`, and the rest in `commands.builtIn` — by their ID after `command:`. App
Launcher is `general.launcherShortcut`.

```json
"clipboard-history": { "shortcut": "cmd+shift+v", "alias": "ch", "showInLauncher": true }
```

- **A record left out has no shortcut, no alias, and is shown.**
- **An invalid launcher record keeps its current values** and is reported; it is never a deletion.
- **An app or folder command Settings doesn't list waits** — not installed here, outside the search
  scopes, or not in the folder. Its record is not applied, is written back as read so a dotfile shared
  between Macs keeps it, and applies after the scan or folder read that finds it.
- Partial edits to a waiting record keep its other fields. An applied record stays in the mirror
  after its last shortcut is cleared, even outside the search scopes.
- `applications.enabled`, `systemActions.enabled` and `commands.builtInEnabled` are each pane's
  category switch.

## Adding a setting

1. Add the property to its store as usual, with its `AppSettingsKey` and its `SettingsFileCoverage`
   entry.
2. Add a `SettingsFileKey` case in pane order, its raw value the `section.name` path.
3. Bind it in `SettingsFileSchema`; an enum conforms to `SettingsFileRawValue`, or to
   `SettingsFileToken` when its file spelling differs from its raw value.
4. Run its side effect from a `track` sink in `AppCore`.

Content and machine state get no key.
