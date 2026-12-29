# TODO

What this project is for, and what comes next. Ordered by payoff over effort. Items move to a
feature doc once they ship; nothing here is a promise about order.

## Where things stand

A personal launcher that began as a fork of abue-ammar/tinycast and now stands alone, stripped to
the features its owner uses: a Raycast replacement without AI, monetisation or Raycast
compatibility. `main` moves one commit per checkpoint. Every checkpoint passed the full definition of done in
[docs/testing.md](docs/testing.md): harnesses, warning-free Debug build, lint, purity grep, docs.

Known flakes under parallel load: `clipboard-text-test` (timing-based scheduler) and
`icon-cache-test` (icon rendering). Both pass in isolation.

Findings from the initial survey that still shape the plan:

- `AppCore` is ~400 lines (398) and `RootPaletteView` ~1,040 lines (1,041); both are where new
  wiring lands, so touch them surgically.
- Done: silent `try?` JSON persistence has been replaced by atomic `0600` `JSONFile` across
  `LauncherRankingStore`, `CalculatorHistoryStore`, `FrequentEmojiStore` and `PinnedEmojiStore`
  (quarantining damaged JSON, refusing to overwrite unreadable files and reporting write failures
  through HUDs), alongside SQLite damage quarantine for `ClipboardStore`. Settings remain in
  `UserDefaults` / `settings.json`.

## Done

- Removed AI, MCP, Quick Actions, the Support window and reminder, the in-app updater, the website.
- Removed File Search, Raycast extensions and Menu Search.
- Removed the Raycast import (`.rayconfig` and script folders); `.tinycast` backups are the one import.
- Removed About: its Settings pane, the About command and both menu items.
- Removed Navigation, the window switcher.
- Removed Notes.
- Removed window Layouts, Rooms and Custom Sizes.
- Trimmed window commands to Half, Quarter, Maximize, Center and the four moves. Half and Quarter
  cycle on their own; the cycling setting, gaps, shortcut presets, the three fourths, Top/Bottom Half,
  thirds, the other sizing commands, Restore, display moves, Toggle Fullscreen and Space switching
  are gone.
- Removed Calendar; it now lives in its own app.
- Removed launcher Fallbacks.
- Removed System Settings panes from the launcher; the System Settings app itself is still listed.
- Removed Quicklinks; bookmarks live in the command folder as link files.
- Removed Custom Commands; scripts live in the command folder.
- Removed Apple Shortcuts; scripts in the command folder cover what they did.
- Removed Snippets, with the text injection and template engine Quicklinks also used.
- Merged upstream through #1410 (`71279c8`), leaving out Dictation and the update-check toggle.
- Cherry-picked upstream through #1481 (`da2c4e4`): 14 of 24 taken; the rest were for removed
  features, plus #1451, whose posture rewrite would loosen latest-only.

- Reviewed [upstream through #2128](https://github.com/abue-ammar/tinycast/tree/a66b9601f5fec87b8f9687b512e150d3de5a639c).
  Adapted clipboard and thumbnail work (#1565, #1602, #1677, #1772, #2116), shortcut and permission
  handling (#1646, #1944, #1996, #2117, #2118), uninstall safeguards (#1617, #1624, #1635),
  spoken arithmetic and rate freshness (#1648, #1771, #1823, #1928), plus small input and lifecycle fixes.
  Both iCloud sync and launcher widgets remain deferred.

## Calculator — fluidity

- Done: `ans` and `_` for the previous accepted result, and unambiguous auto-closing of unmatched
  opening parentheses.
- Simple variables (`rent = 1800`, then `rent * 12`).
- Later: a multi-line scratch mode on the history screen. Numbat and Qalculate are the grammars
  to crib from.

## Emoji — speed

- Done: precomputed folded name and keyword tokens with an ASCII letter-mask prefilter at load
  (plus content-word phrase fallback and leading-`:` shortcodes), `Frequently Used` rows right
  after `Pinned`, UTS #51 ZWJ skin-tone support, and persisted grid zoom
  (`AppSettings.emojiGridColumns`).
- Per-emoji skin-tone picker; cache more than one query only if profiling justifies it beyond the
  prefilter.

## Clipboard

- Done: preserve RTF and HTML formatting alongside plain text on capture and paste, SHA-256 image
  deduplication, and a storage size cap alongside age-based retention (plus large-copy byte
  precheck, non-destructive damaged-DB quarantine, pending-copy drain before writes, layout-aware
  `⌘V`, and precomputed date buckets).
- Optional restore of the previous clipboard after a paste-back (off by default if built, since
  slow targets can read past a short restore window).

## Key remapping

Shipped in 0.12.0: Hyper and Meh through a root helper driving pqrs's virtual keyboard instead of
an event tap ([key-remap.md](docs/features/key-remap.md)). Hyper app-switch shortcuts are in daily use
on two Macs; the old event tap eventually went dead, so long uptime is the test that matters.

- Verified on hardware: Hyper reaching the system as ⌃⌥⇧⌘ (an ✦ binding fired), fn+arrows, the
  Input Monitoring grant picked up in two seconds, updates keeping the grant. Not yet: Meh, the top
  row's actions from the built-in map, a Globe tap, the Caps Lock light while seized, a Caps Lock Quick Press against the delay override, sleep and
  wake, no stuck modifier after `sudo killall TinycastKeyboardHelper` mid-chord, and typing latency
  measured rather than felt.
- Done: binding Caps Lock clears a latched Caps Lock state once on enable.
- Try the helper in `Contents/MacOS` with no embedded Info.plist. The spike, built that way, was
  credited to the app's Accessibility grant and needed no Input Monitoring entry of its own; the
  embedded plist exists only to set the signing identifier, which `--identifier` can do instead.
- The driver protocol is pinned to 7 (driver v8.x); a driver update can break remapping.
- More than Hyper and Meh: per-key chords, tap-versus-hold roles, external keyboards.
- `HyperKeyPhysicalKey` now names the Meh key's choice too; rename it to say so.

## Window management — the hidden Dock

With the Dock auto-hidden, windows in any app (Helium, Chrome, Zed, Claude) sometimes come back with
their bottom edge pulled up by the Dock's height: after un-minimizing from the Dock or a Tinycast app
hotkey, or on clicking back to the app. Seen on both Macs under macOS 27.0.1.

Caught live on 2026-10-19: with auto-hide on and no Dock window on screen, `NSScreen.visibleFrame`
on the 1920×1080 display read `(0, 67, 1920×983)`, and the Claude window ended at y 1013, exactly
1080 − 67. A fresh read about a minute later was back to `(0, 0, 1920×1050)`. So macOS briefly
reserves a hidden Dock's space, and any app that fits itself to the usable area during that time
stays shrunk afterwards.

Again on 2026-10-20 at work, which showed what an episode is like from the inside: Chrome shrank
while frontmost with no command pressed; while it lasted neither dragging the bottom edge nor
Maximize could get past the line, and Helium, activated by hotkey during it, came up short too;
Slack, untouched behind them, kept its height; once it cleared both browsers could be dragged to
full height again. So while the reservation stands AppKit clamps every drag and, presumably, every
AX write to it, and when it lifts nothing puts a window back.

Rectangle users see the same thing: rxhanson/Rectangle#1922 (2026-10-17, macOS 27 stable and 27.2
beta) ties it to the Dock showing momentarily while an app opens. Rectangle's `DockUtil` (#1823)
only corrects the frame it places with, which Tinycast already does by ignoring the Dock; nothing
in Rectangle prevents the re-fit or undoes it, and its maintainer calls it a macOS bug.

- Done: tiles ignore the Dock (`40cad3fd`), and `DockShrinkGuard` puts back a window Tinycast tiled
  if an app later shortens it (`2b1d4c28`, v0.15.0). Windows sized by hand are not covered.
- Ruled out: Tinycast itself (nothing moves windows between commands since v0.12.0); a plain AppKit
  window un-minimized directly or through the reopen route, intact on both Macs; Helium's own
  restore, intact here; third-party window tools, none running at work; revealing the Dock and
  pulling away mid-animation; about 40 Helium ↔ Claude switches. A monitor ran for about 40 minutes
  of normal use without catching another episode. The unified log shows nothing from the Dock
  process across the 2026-10-20 episode.
- Answered by the first exported record (work Mac, 2026-10-20 10:06, v0.17.0):
  `didChangeScreenParameters` fired at both the start and the end, with `visibleFrame` reading
  60 pt reserved in between for 111 s. Every command pressed meanwhile landed 60–61 pt short, so
  AX writes are clamped for the duration. It began 23 ms after OpenCode was activated with the
  Dock's window up and the pointer 21 pt from the bottom, which reads as an app opened from the
  revealed Dock, as rxhanson/Rectangle#1922 describes; 33 other Dock appearances that day, most
  with an app activated under them but the pointer elsewhere, started nothing. It ended the moment
  the pointer touched the bottom edge again, 0.6 s before the Dock re-appeared, so revealing the
  Dock looks like what clears it. Chrome and OpenCode stayed short until re-placed by hand.
- Unknown: whether a reveal always clears it, and whether the trigger needs the click or only the
  pointer in the Dock's zone at activation.
- Recovery records the requested and observed window frames and the Accessibility status on a
  failed read. Check the next live episode for a transient failure, a clamped height, or a first
  snapshot taken after the shrink. A window already short at the first observation still needs
  an earlier tile watch to supply its full height.
- Running: `DockReservationMonitor` records every `didChangeScreenParameters`, `visibleFrame`
  change, Dock reveal, app switch, space change and bottom-edge shrink to the unified log, and
  Settings › Window Management › Dock log › Save… exports the last three days to a file; see
  [window-management.md](docs/features/window-management.md#recording-dock-episodes). Install it on
  both Macs and attach the file after the next episode, with the time it happened.
- Done: the guard is episode-aware and gated on `windowManagementEnabled`. It tracks bottom Dock
  reservations per display with no background timer when none stand, refreshes reservations during
  active polling, preserves pre-episode frames and vertical intent on width-capped Center, matches
  the measured Dock line, tracks single-owner window IDs, separates pinned Dock and backdrops,
  closes the AX timeout hole, adopts Spaceman write ordering, keeps watches across hides, minimizes
  and Space switches, drops watches on any pointer drag on the window while sparing Dock clicks,
  never writes AX frames while a mouse button is held, defers off-Space episode restores passively
  until activation or Space change, and runs a 1.2 s follow-up verification pass after the 500 ms
  settle. File it with Apple too.

## Cross-cutting

- Command folder: no arguments, no clipboard or selection piped in, no output surface. Add any of
  them only once a real script needs it; `pbpaste` and `pbcopy` cover the clipboard today.

- Done: replaced the Raycast currency backend with the open `fawazahmed0/currency-api` mirrors and
  deferred refreshes from cold launch to first currency demand (`CurrencyRateStore.refreshIfNeeded()`).
