# Hotkeys (in-house, zero dependencies)

`Features/HotKeys/` holds:

- `KeyShortcut` — Sendable model, Carbon keycode + modifiers, layout-aware glyphs via `UCKeyTranslate`.
- `HotKeyBinding` — what an action is bound to: `.combo(KeyShortcut)`, `.systemOverride(KeyShortcut)`,
  `.doubleTap(DoubleTapModifier)`, sided `.modifier` / `.doubleModifier`, `.globe`, or `.doubleGlobe`.
- `HotKeyCenter` — the Carbon `RegisterEventHotKey` layer, pausable.
- `SystemShortcutTap` — captures confirmed overrides before application menu handling.
- `DoubleTapModifier` / `DoubleTapDetector` — the double-tap recognizer.
- `ModifierKey` / `ModifierKeyDetector` — reported sides, lone presses, taps and holds.
- `ModifierTapMonitor` — the shared modifier-only tap.

`HotKeyManager` owns them all: persistence, conflict lookup, and dispatch. Every action reads and
writes one `HotKeyBinding`, so all cases share persistence, conflict detection, the recorder and
the keycap rendering — only the _engine_ differs.

Carbon's dispatcher enters through an explicit `@MainActor` callback. The press handler returns
`OSStatus` synchronously, preserving event order.

## Invariants

- **Hotkeys persist as JSON strings under `hotkey.<action>` UserDefaults keys**, and
  `HotKeyAction.defaultsKey` is the one place that computes a key — it is also the `HotKeyCenter`
  registration id, so the two cannot drift.
- **A command's shortcut and its launcher row run the same funnel.** `HotKeyAction.command(CommandID)`
  is parameterised over the whole catalog and dispatches through `LauncherCoordinator.runCommand`, so a
  new built-in command arrives bindable with no hotkey plumbing of its own, and there is one behaviour
  per command rather than one per invocation route.
- **A command that opens a palette mode toggles it.** Every one of them enters through
  `PaletteCoordinator.togglePalette(mode:)`, so a second press closes what the first opened. From a
  launcher row the palette is in `.launcher`, so the row always re-points instead.
- **A per-app shortcut only ever brings its app forward.** `AppLauncher.focus(bundleID:)` launches or
  focuses and never hides, so a press aimed at the wrong app costs nothing.
- **Each action has one `HotKeyBinding`.** Carbon registers ordinary combos. A confirmed
  system override uses an active event tap. `ModifierTapMonitor` recognizes modifier-only bindings.
- `KeyShortcut`'s hand-written `init(from:)` is a correctness seam, not a format one: it routes every
  decode through the initializer that masks device modifier bits off.
- **The modifier-only detectors stay Foundation-only and pure** for `hotkey-test`, with the clock
  injected as a parameter. `Service/ModifierTapMonitor.swift` is listen-only, installs *only* while a modifier-only
  shortcut is bound, and never prompts for Accessibility.
- **`KeyShortcut.hyperChord(includesShift:)` is the only spelling of the Hyper chord**, read by both the
  ✦ collapse and the re-point below. `KeyRemapConfiguration` states the same chord as HID modifier
  bits for the keyboard helper, which no display path wants.

## Persistence

Bindings persist as JSON strings under `hotkey.<action>` UserDefaults keys, computed in one place —
`HotKeyAction.defaultsKey`, which doubles as the `HotKeyCenter` registration id. The set of bound
bundle IDs lives in `boundAppBundleIDs` and is re-registered on launch. After every `AppIndex` scan,
Tinycast removes aliases and shortcuts for missing apps. It checks both the index and LaunchServices
for a copy that exists outside the Trash, so removing a search scope alone keeps the shortcut. If a
shortcut fires before the next scan, the same check clears it and its alias instead of opening the app.

Shortcuts are also spelled as typeable chords (`ctrl+option+left`) in the opt-in
[settings file](settings-file.md) — all but those of folder commands.
`HotKeySpelling` is that grammar; `HotKeySettingsFile` applies through `setBinding`, so `UserDefaults`
stays the one store either way.

Folder commands use their file names in `boundFolderCommandIDs`. That is the per-item case —
unlike a fixed catalog, there is no `allCases` to walk — so it needs an index for `start()` to
re-register from. It is pruned not at launch but after each successful folder read, since an
unreadable folder looks exactly like deletion ([command-folder.md](command-folder.md)).

`HotKeyBinding` takes the synthesised `Codable`, so a `.combo` writes
`{"combo":{"_0":{"carbonKeyCode":N,"carbonModifiers":N}}}` and a `.doubleTap` writes
`{"doubleTap":{"_0":"command"}}`. `KeyShortcut` keeps a hand-written `init(from:)` — not a format seam,
but the guarantee that every decode runs through the initializer that masks device modifier bits off.
`SettingsBackup.HotkeyBackup` stores the same values, so the backup file carries this shape too; only
export → import within one build is guaranteed to round-trip.

Every built-in command is bindable: `CommandID.hotKeyAction` answers `.command(self)` by default, and
names the two exceptions. Open in Browser is query-driven — its input is the
typed text a chord has none of — and Quit is withheld so no chord can terminate the app outright. The
list is a deny-list rather than an allow-list, so a new command still arrives bindable without an edit
there. A binding therefore persists under `hotkey.<command raw value>`, as in
`hotkey.command:clipboard-history`, which is also what puts a recorder on the command's row and a
keycap on every launcher row. That row is in exactly one pane — Settings ▸ Commands, or the feature's
own pane when `SettingsTab.ownedCommands` names it. `hotkey.togglePalette` is the one fixed action with
no command row. `HotKeyManager` names them all through `CommandID`, so a conflict callout spells an
action exactly as its command row does.

Like a window command, the chord registers regardless of the launcher row. A hidden launcher row does
not disable its shortcut, but disabling the feature does. `SettingsBackup.HotkeyBackup` carries them as one `commands` map keyed by
`CommandID` raw value.

System actions and window commands use `hotkey.systemAction.<raw-id>` and
`hotkey.windowCommand.<raw-id>`. `HotKeyManager` observes category and feature switches and
folder command availability. Disabling an action releases its shortcut
while keeping the stored shortcut. Re-enabling it attempts registration again. Hiding a result
alone preserves its shortcut. Dispatch checks availability again before running a command.

## Overriding a macOS shortcut

In the **Search Emoji** recorder, press ⌃⌘Space. When **Used by macOS** appears, release Space and
press the same shortcut again to confirm. Holding Space cannot confirm it. Escape cancels.
Clear the shortcut to return it to macOS. Tinycast leaves system menu preferences untouched.
Other Tinycast actions and conflicts reported by Carbon still block recording.

Tinycast checks enabled symbolic shortcuts and also recognizes ⌃⌘Space because AppKit can supply
Emoji & Symbols through the Edit menu. With Accessibility access, the recorder can intercept
these chords before macOS handles them. Outside recording only confirmed, enabled overrides are
intercepted. The worker tries a head-insert HID tap, then a session tap. Each press dispatches once.
Repeats and the matching key-up are consumed even when the modifiers lift first.

If the HID tap is unavailable, an active [keyboard helper](key-remap.md) handles ⌃⌘Space on
the built-in keyboard ahead of the session tap. Other overrides and external keyboards require a tap. The warning
icon opens Accessibility settings. An override stays on its exact chord when Include Shift changes.

## Modifier-only shortcuts

Every recorder accepts a single or double press of a lone modifier, including Globe/fn. Command,
Control, Option and Shift remember the Left or Right identity reported by macOS after remapping.
Single bindings display a small L/R inside the recorder's glyph cap; double bindings display only
the two modifier glyphs while retaining their side for matching and conflicts. Ordinary key
combinations remain side-agnostic. `ModifierKeyDetector` uses injected timestamps and device
flags, so holding both sides or unwinding a chord cannot create a new lone press. Holding a modifier
while recording saves its single binding when released. Existing generic double-tap bindings keep
their meaning; conflicts with overlapping sided double taps are refused rather than overwritten.

The recorder waits briefly after the
first release so another press can select the double binding; otherwise it saves the single one.
Globally, a single modifier fires on release when no double-tap action is bound. When both are bound,
the single action waits until the double-tap window expires. Another modifier, key, or mouse click
cancels the gesture, even while a single tap awaits the second. Both the monitor and the recorder
track Globe from the physical `kVK_Function` keycode, not just the fn flag, because F-keys also carry it.
It shares the double-tap's listen-only monitor, permission warning, lifecycle and pause while
recording. macOS may perform its own Globe action too; set “Press fn/Globe key to” to “Do Nothing” in
Keyboard settings if it conflicts. Globe+key chords use Carbon registration, like other combos.

## Double-tap modifiers

Any action can instead be bound to a **double-tapped lone modifier** — ⌃, ⌥, ⇧ or ⌘. Carbon cannot
register a modifier-only shortcut at all, so this is a separate engine that meets the combo path only
at `HotKeyBinding`.

`DoubleTapDetector` is the recognizer: Foundation-only, pure, and clock-injected (`now` is a caller-
supplied monotonic timestamp), so `Tests/hotkey-test.swift` drives it without an event tap. A **tap**
is a press that starts from no modifiers held, keeps exactly one of the four held with no `fn`
alongside, sees no key press or mouse click, and is released within `maxHold` (250 ms — the same
window `KeyRemapEngine` calls a quick press). A **double-tap** is a second tap of the same modifier
starting within `maxGap` (300 ms) of the first one's release.

Only _momentary_ keys may feed `hasOtherModifiers`. Caps Lock must not: `maskAlphaShift` tracks the
**latch**, not a press, so testing it would disqualify every tap for as long as Caps Lock is on and
silently kill the feature. Caps Lock is still ineligible as a _binding_ — that is what the Hyper Key
is for.

It **fires on the second release, not the second press**. The modifier is then already up when the
action runs, so the palette never opens with a phantom ⌘ held and focus restoration isn't polluted —
and "double-tap and hold" is a deliberate non-event.

`ModifierTapMonitor` is the one platform file. It is a **listen-only** `CGEventTap` and it installs only
while a modifier-only shortcut is bound, so users who never use the feature pay nothing. Two
details are load-bearing:

- The remapper turns its physical key into a chord on the built-in keyboard. Settings warns if
  that key also has a single- or double-tap shortcut, which can still work on an external keyboard.
- The one-second health check tests the listen-only port directly. It recreates an invalid port
  and tries to re-enable a disabled one. A failed listener surfaces an Input Monitoring warning
  in the recorder. It never prompts from the background.

⇧ is bindable this way even though `KeyShortcut` rejects a bare ⇧ combo: a double-_tap_ is unambiguous
where a bare ⇧ combo would shadow typing.

## The Hyper Key

The Hyper key turns one physical key on the built-in keyboard — Caps Lock or either side of a modifier —
into the ⌃⌥(⇧)⌘ chord, and the Meh key into ⌃⌥⇧. Both are done below every event tap by the root
keyboard helper, documented in [key-remap.md](key-remap.md). The chord reaches the system as real
modifier keys, so Carbon matches existing combo hotkeys from Hyper+key with no extra registration, and
the recorder captures it like any other chord.

Which key is chosen persists as a `HyperKeyPhysicalKey` raw value in `AppSettings` — renaming a case is
a migration, and a removed case decodes to `.none`. The Settings pane keeps the two apart — choosing
Meh's key for Hyper clears Meh — and when an import gives both the same key, Hyper wins.

### ✦ is the notation, not a preference

Any combo whose modifiers are a superset of the chord renders with the Hyper set replaced by a single
**✦** keycap — `✦G`, or `✦⇧G` when a modifier survives the subtraction. It is unconditional: there is
no toggle, because collapsing the chord is what the feature *is*. The one condition is a Hyper key
being configured at all — `AppCore` hands `KeyShortcut.displayedHyperChord` a `nil` chord otherwise, and a
literal ⌃⌥⌘G renders as itself. That hook is a **closure rather than a value** so reading it inside a
view body registers the `AppSettings` dependency, and every keycap re-renders the moment a toggle moves.

### Include Shift re-points what is already recorded

A `KeyShortcut` stores absolute Carbon modifiers, captured from the chord as it arrived, so a chord
recorded under one Include Shift setting is stale under the other: it would stop collapsing to ✦ *and*
stop firing, because Carbon is registered for ⌃⌥⌘ while the helper has started sending ⌃⌥⇧⌘. So flipping
the toggle re-points ordinary combos — `HotKeyManager.retargetHyperBindings`, driven by the same
`AppCore.track` observation the feature switches use, swapping the stale chord for the current one
through `setBinding` so persistence and re-registration stay on one path. A re-point that would land on
a chord another action already holds is skipped rather than clobbering it; that row keeps its literal
keycaps. `retargetingHyper` is idempotent, which is what makes a settings import a no-op rather than a
corruption. Nothing is re-pointed while the Hyper key is `.none` — and the Settings row is disabled
there, so the toggle cannot move without a chord to mean.

## Recorder

Both onboarding and Settings check Tinycast’s stored shortcuts, enabled macOS symbolic shortcuts
and external Carbon registrations before accepting a combo. An unavailable chord loaded at
launch or restored from a backup stays visible with a warning in the recorder.

The settings recorder (`Features/HotKeys/UI/ShortcutRecorder.swift`) is deliberately **not** a focusable
control: the active recorder is `HotKeyManager.recordingAction` state, and keys are captured by local
NSEvent monitors and, for reserved shortcuts, the active tap. Global dispatch pauses. It records combos and single or double modifier taps,
including their reported side, by feeding its `.flagsChanged` / `.keyDown` monitors into the same pure detectors
as the global monitor. Local recording works without Accessibility access.

Setting `recordingAction` is what starts and stops the capture, so there is exactly **one**
`ShortcutCaptureSession` (`HotKeys/Service/`) for the app rather than one per row — which is what lets the
callout above the field render the live state from outside the row that opened it. The field itself
only ever shows the binding; the prompt, the live preview and the conflict message all live in the
callout. See [ui.md](../ui.md#the-shortcut-recorder-callout).
