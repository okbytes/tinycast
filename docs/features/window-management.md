# Window Management

Rectangle-style window actions — Half, Quarter, Maximize, Center and edge moves — searchable in the
palette and bindable to global shortcuts. 8 commands, no new dependencies and no new permission: they
reuse the Accessibility grant clipboard paste already needs.

Ships **off**. Settings › Window Management is the switch, and while it is off there are no launcher
entries and a still-registered shortcut moves nothing.

## Invariants

- **`WindowPlacementEngine` works exclusively in AX space**, and `AXGeometry` is the only place that
  converts — anchored on the **primary** display, never the window's own screen. See
  [Coordinate space](#coordinate-space); getting this wrong is invisible on one monitor and wrong on
  every mixed-size setup.
- **Nothing in this feature touches `backingScaleFactor`.** All three of `NSScreen.frame`, `visibleFrame`
  and AX coordinates are in points, so mixed-DPI correctness is automatic.
- **`WindowCommand.swift`, `WindowPlacementEngine.swift` and `WindowActionMemory.swift` stay
  Foundation + CoreGraphics and pure**. The caller supplies time for cycle memory and recovery.
  Every `AXUIElement` call and the Cocoa↔AX flip live in `Service/`.
- **`AXWindowAccess` is the one AX layer.** Commands and repairs use the same write plan, readback,
  Dock-line classification and correction.
- **Our own windows are written through AppKit, never AX.** `WindowMover.Surface` is the split:
  an `AXUIElement` write into our own process would stall the main thread that services it.

## Layout

| File                                             | Imports                      | Role                                                                |
| ------------------------------------------------ | ---------------------------- | ------------------------------------------------------------------- |
| `Model/WindowCommand.swift`          | Foundation                   | Catalog: id, name, symbol, group, `resizes`, `cycleLength(for:)`; Half's sides and Quarter's corners |
| `Model/WindowPlacementEngine.swift`  | Foundation + CoreGraphics    | **Pure.** Command geometry, write order and Dock recovery state                          |
| `Model/WindowActionMemory.swift`     | Foundation + CoreGraphics    | **Pure.** Per-window cycle position                                 |
| `Service/AXWindowAccess.swift`       | AppKit + ApplicationServices | `@MainActor`. All AX calls, including timeout setup, frame writes and observers  |
| `Service/AXScreens.swift`            | AppKit                       | `@MainActor`. Shared display and window sampling, Cocoa ↔ AX conversion                 |
| `Service/WindowMover.swift`          | AppKit + ApplicationServices | `@MainActor`. Command policy: resolve, cycle, write                 |
| `Service/DockShrinkGuard.swift`      | AppKit + ApplicationServices | `@MainActor`. Undoes a Dock-height shrink, held or seen, once the reservation clears |
| `Service/DockReservationMonitor.swift` | AppKit                     | `@MainActor`. Logs the Dock's reservation, windows and app switches |
| `Service/DockLogExport.swift`        | AppKit                       | Writes the last days of that log to a file the user picks           |
| `Service/WindowTarget.swift`         | AppKit                       | `@MainActor`. Which window a command acts on                        |
| `UI/WindowCommandCoordinator.swift`  | AppKit                       | The one funnel from a palette row or a global hotkey                |

The first three compile into `Tests/window-command-test.swift`, so none of them may gain an AppKit,
SwiftUI or `NSScreen` dependency, and all must stay pure — `WindowActionMemory` takes `now` as a parameter rather than
reading a clock. CoreGraphics is needed only because `CGRect`'s `Equatable` conformance lives in that
overlay rather than in Foundation.

Adding a command is five edits in `WindowCommand.swift` (a case in `ID`, plus `name`, `symbol`,
`group` and `cycleLength(for:)` arms), arms in `WindowPlacementEngine.placement` and `firstStep`, and
bumping `commands.count == 8` and its group count in the harness. Every one of those switches is
exhaustive, so the compiler lists them. A command with a setting of its own also needs an arm in
`WindowManagementSettingsView.preference(for:)`, whose `default` will not flag a missing one. A
command opening a new family needs a `Group` case, a `SettingsAnchor` for its section, an arm in
the view's `header(for:)` and a search entry; `ID.allCases` stays in group order.

## Coordinate space

**`WindowPlacementEngine` works exclusively in AX space**: global coordinates, top-left origin, +Y pointing
_down_. `AXGeometry` is the only place that converts to and from Cocoa's bottom-left space.
The visible consequence is that a top-left Quarter has `minY == usableFrame.minY`, which the harness asserts
specifically to stop a bottom-left convention creeping back in.

The flip is anchored on the **primary** display's height — the display whose Cocoa frame origin is
`(0, 0)` — never on the window's own screen. Both global spaces are anchored on the primary; flipping
through the window's own screen height shears every rect on a differently-sized display by the height
difference. That bug is invisible on a single monitor and wrong on every mixed-size multi-monitor
setup, so it is worth stating twice.

Each `AXScreens.Snapshot` takes the frames, visible frames and primary anchor together. Placement
uses a single snapshot. A separate live read checks for constraints at readback. No command mixes
coordinates from two anchors.

Nothing here touches `backingScaleFactor`. `NSScreen.frame`, `NSScreen.visibleFrame` and AX
coordinates are all in points, so mixed-DPI correctness is automatic; a scale factor appearing anywhere
in this feature is a bug.

**Placement ignores the Dock.** The top of `usableFrame` comes from the visible frame, keeping the
menu bar and notch clear. The other three edges come from the full display, even with a pinned Dock.
The target app can still refuse that height. [Holding a tile over the Dock](#holding-a-tile-over-the-dock)
explains when Tinycast can safely recover it.

## Geometry

**Tiles** — Half, Quarter and Center — come from fractional bounds of `usableFrame`, with no gap
between windows. Rects are rounded on their four **edges**, not origin + size, so two tiles sharing a
fractional boundary (720.5 for halves of 1441) round it identically — no overlaps, no one-point seams.

**Free-floating commands** (Maximize and the four moves) work in `canvas`, the rounded `usableFrame`.

**Move Left / Right / Up / Down** push the window flush against that edge of the canvas, keeping its
size and its position on the other axis — a vertically centred window moved left stays vertically
centred, a top-aligned one stays top-aligned. A second press is a no-op, and neither the size nor the
display ever changes.

**Center** is a share of the display's width at its full height, horizontally centred. The share is
**Center width** in Settings, 75% unless changed, between 20% and 100%, and 100% is a Maximize.
settings.json and a backup refuse a width outside that range and keep the current one;
`clampedCenterWidth` catches anything else, such as a raw `defaults write`. Center normally anchors
a constrained size on both axes. A measured Dock fit keeps its safe Y while the accepted width is
centred horizontally.

An oversized or off-screen window is always clamped back onto the display; `clamped` pins the leading
edge rather than shoving the window off the far side.

## Cycling

**Half and Quarter cycle; nothing else does.** `WindowCommandCatalog.cycleLength(for:)` is the whole
rule: 2 for Half, 4 for Quarter, 1 for the rest. A step is an index into the command's own order,
`HalfSide.cycle` (left, right) or `QuarterCorner.cycle` (top left, top right, bottom right, bottom
left, so each step moves to a neighbouring corner rather than across the diagonal). Both commands
resolve through that one order, so a new side or corner joins the cycle by joining the array.

**Settings names where a chain starts, never where it goes next.** A press that starts a new chain
lands on `WindowPlacementEngine.firstStep` — **Half starts on** (Left unless changed) or **Quarter
starts at** (Top Left unless changed). A press that continues one takes the slot after the one the
window is in, which `WindowActionMemory` records as an index. Changing the starting position between
two presses therefore never reinterprets a chain under way: the window keeps moving from where it
is. The two choices travel with Center's width as `WindowPlacementEngine.Preferences`, and
`Preferences.standard` is the one place their defaults are written.

A press continues a chain only when the user hasn't moved the window since our last action, so
`WindowActionMemory` answers that once. It is generic over the key so it stays Foundation-only: the
app keys by `AXUIElement` (via `CFEqual`/`CFHash` plus the pid), the harness keys by `Int`.

`decide` is a pure query returning the next slot, or nil when the press starts a new chain — cycle
state is never hidden inside the geometry. Its rules, in order:

1. No record → nil.
2. The frame drifted from `appliedFrame` by more than 2 pt → nil.
3. A different command, a different display, a `cycleLength` of 1, or a lapsed `cycleTimeout` → nil.
4. Otherwise → `(step + 1) % cycleLength`.

**Rule 2 compares against the frame we observed, never the one we asked for.** Terminal resizes in
whole character cells and never lands exactly on target; comparing against the target would read as
"the user moved it" on every press and break cycling for such apps.

**A press that changes nothing moves on a slot.** With no chain to continue — a window tiled before
Tinycast started, or one evicted from the memory — a Half pressed on a window already at the left
half would otherwise re-apply the left half. `WindowMover.place` compares where the window *landed*
with where it was: when a new chain's first write moved it by no more than 2 pt, it writes the next
slot once. This works even for a window that never takes a slot exactly, such as Terminal or a
width-capped app. The candidate step replaces the first step only when its write returns a landing.

Growth is bounded three ways: an LRU cap of 64, an `NSWorkspace.didTerminateApplicationNotification`
observer (the house `NotificationToken` RAII idiom) dropping a quit app's keys, and lazy invalidation
when a read fails. Nothing is persisted.

## Choosing a target

Our panels are `.nonactivatingPanel`, so opening one never makes Tinycast frontmost and
`NSWorkspace.frontmostApplication` keeps naming the app *behind* it rather than the window the user
is looking at. `WindowTarget` is the answer to "what does this command act on": it prefers a key
window of ours, falling back to the frontmost app only when there is none.

`canBecomeMain` is the filter, and it needed no new flag — every transient panel in the app already
declines it, which leaves exactly the `AppWindowController` windows. When a key child window is in
front, `WindowTarget` looks one level up through `parent`, so the command places the window it
belongs to.

`PalettePanel` is the one main-capable panel of ours and would pass the filter. It never reaches
here, because `WindowCommandCoordinator.handOffTarget()` branches on `paletteCoordinator.isVisible`
first and a hidden palette cannot be key. **That ordering is the invariant; do not reorder those two
branches.** The palette branch reads `previousOwnWindow`, which `PaletteWindowController` records
from whatever held key at summon time regardless of which app was frontmost — for the same reason
this section exists.

## Applying a placement

`WindowCommandCoordinator` hands the selected target to `WindowMover.perform(_:target:preferences:)`.
Tinycast places its own windows directly through AppKit. An external command can prompt for
Accessibility access. It looks for a focused window, then a main window, then an eligible window in
the app's list. Every AX application and window element gets its own one-second messaging timeout
before any eligibility query. Timeout setup failure stops the command. The limit applies per message,
so synchronous AX work on the main actor can still take longer than one second in total.

The mover skips minimized windows, native fullscreen windows, non-window roles and windows without
readable geometry or writable position. Fixed-size windows keep their size inside the anchored slot.
Move commands only write position. For resizable windows, `WindowPlacementEngine.writePlan` chooses
the setters from the current frame, target and destination canvas.

**Only an exact match is skipped.** One point out is a visible seam between two tiles, so the 2 pt
tolerance judges where a window landed and whether a cycle continues, never whether to write. Sizes
are compared exactly in `writePlan`. It still lets a drift of up to 2 pt in the origin alone stand, so
`WindowMover` moves such a window itself.

| Geometry | Setters |
| --- | --- |
| Same size, origin within 2 pt | None |
| Only one component needs changing on a safe same-display path | Position or size alone |
| Growing, old size fits at the new origin | Position → size |
| Shrinking, new size fits at the old origin | Size → position |
| Unknown source, another display, mixed growth and shrinkage, or unsafe intermediate frame | Size → position → size |

The first size in the long sequence is best effort. A failed move after a resize attempts to restore
the original size. A failed resize after a move reports where the window is, since it did change.
The writer reads back the result before correcting any drift. An unexpected origin after a short
plan can trigger the long sequence once. A measured Dock fit preserves the observed Y even when an
app also caps its width. The writer makes at most one final anchored position correction and reads
back again if it moved. For example, Center asking for `(240, 30, 1440, 1050)` and getting `(240,
30, 1434, 990)` at line 1020 moves X to 243. The guard keeps `(243, 30, 1434, 1050)`.

Resizable AX operations temporarily clear `AXEnhancedUserInterface` when enabled and restore it on
exit. This mitigation remains unverified on macOS 27. It is skipped whenever VoiceOver is running.

## Holding a tile over the Dock

macOS can reserve space for a hidden Dock. Some apps fit windows to the new boundary immediately,
some wait until activation and others leave them alone. Tinycast keeps the intended frame while
the restriction stands. It never changes Dock settings, reveals the Dock or switches Spaces.

### Sampling and evidence

`AppCore` owns the one read-only `AXScreens.Sampler`, hands it to `WindowMover` and to
`DockReservationMonitor.start(observing:)`, then starts it. Startup, the two-second
tick, screen notifications, activation, unhide, Space changes and wake deliver a shared main-actor
snapshot. One on-screen WindowServer query supplies both the Dock surfaces and the layer-0 windows.
The monitor logs observations regardless of the feature switch. Only an enabled `DockShrinkGuard`
subscribes for recovery. Disabling it cancels work, removes observers and clears all recovery state.

Each sample carries raw optional Dock preferences. Explicitly disabled auto-hide or a known left or
right orientation rules out a hidden-bottom episode and discards pending recovery. A pinned bottom
Dock still stops windows at its edge, so a command gets that edge from `pinnedLines` as a boundary
to judge its landing by. Without it the final correction pushes the shortened tile back under the
Dock. A missing value stays unknown. Bottom insets up to 2 pt count as normal. A larger inset blocks
automatic writes on that display. Neither the tile size nor the presence of a Dock surface
establishes a shrink. Every tick refreshes the insets even when the window query fails. Commands
also report live changes before and during placement, covering an onset with no screen notification.

While enabled with Accessibility access, the guard keeps up to 128 normal on-screen windows from
other apps, keyed by WindowServer number with PID, display ID, AX frame and a monotonic snapshot
time. It retains no window titles. At onset it freezes a baseline at most three seconds old before
processing the abnormal sample. A still-tall window in the first abnormal sample can also supply
its own baseline. An already-short window with neither prior evidence nor command intent stays
untouched. Space changes and wake invalidate the normal snapshot. A removed or resized display
loses its records.

The guard remembers up to 16 measured boundaries per display during an episode. In AX points,
`line = screen.frame.maxY - rawBottomInset`. Recovery requires all of the following.

- The original bottom was at most 2 pt beyond the physical display and more than 2 pt below a
  measured line. The observed bottom ends within 2 pt of that line.
- The bottom rose by more than 2 and at most 160 pt. The top can stay put or rise without growing
  the window beyond tolerance. X and width stay within 2 pt.
- A pressed pointer on the changed window, including 16 pt of edge margin, cancels recovery.
  An unrelated move or resize also releases ownership.

**A fit caught mid-animation decides nothing.** While the reservation stands, a window whose bottom
has risen but not yet reached the latest line keeps its record, unless the pointer is on it. One still
short of the line when the reservation clears was resized by its owner and is released.

A 60 pt reservation can therefore lift a bottom-aligned window by 60 pt or a window already inset
20 pt by 40 pt. An unrelated 8 pt terminal resize misses that line. The clearing sample is compared
against the episode before the display is retired. Fresh late refits have three seconds to appear.
An already shortened window can wait passively for up to ten minutes **from clearance**, even if
the episode itself lasted longer. A new episode discards old pending repairs on its display.

### Ownership and repair

`WindowPlacementEngine.DockRecovery` has one record per window number. A bottom-reaching command
replaces that window's episode record with a hold. The mover resolves the target number once and
carries it through placement. The private read-only `_AXUIElementGetWindow` symbol is looked up
dynamically. When unavailable, the fallback requires a unique same-PID frame match. A failed
numbered lookup cannot fall back to guesses. Two identical siblings never cancel each other by
geometry. Replacing a hold, quitting, dragging or closing also cancels pending work for that ID.

Up to 64 external holds retain AX handles, oldest evicted first. Each attempts to observe moves,
resizes, deminiaturization and destruction. Creation and each subscription are checked. A hold
survives an unavailable observer and can recover from the shared samples alone. A measured clamp
preserves vertical intent with the accepted X and width. A fixed-size bottom tile keeps its anchor.

At clearance the guard waits 500 ms, checks for mouse-up and revalidates the candidate. It checks
per-app permission without prompting, process, display, on-Space visibility, AX identity, role,
minimized and fullscreen state, frame and writable attributes. A held handle alone cannot authorize
a write. It refreshes the screen and visible WindowServer rows after AX checks. A hidden, minimized
or off-Space window waits for activation, unhide, deminiaturization or a Space change. An unrelated
long mouse hold can resume on a later sample after mouse-up.

The final mouse veto spends no attempt. A window gets at most two attempts in ten seconds. After
1.2 seconds the verification pass reads first and writes only if the measured shrink still holds.
The frame it restores is the window's own, so one that hung off the display goes back there unclamped.
A transient AX read error can retry once. A successful or independently adjusted landing therefore
avoids a second resize. All tracking is in memory.

## Recording Dock episodes

The `com.tinycast.app` unified log uses `dock-watch` for diagnostics and `window-management` for
command landings, recovery, failed AX subscriptions and read failures. Public diagnostic fields
include app names, window numbers, AX frames, Dock settings, mouse position in AX points and button
state. The monitor logs startup, screen changes including silent ones, reservation duration, window
growth and shrinkage, app and Space changes, screen sleep and wake, and session events. A failed
WindowServer query is distinct from an empty list. Commands log height loss and upward shifts,
including intact-height landings.

Dock identification uses the running `com.apple.dock` PIDs. Only when none are available is an owner
name match logged at lower confidence. The monitor labels nontransparent narrow bottom strips per
display and separates layer-20 surfaces wider and taller than 200 pt as possible backdrops, following
the Spaceman #729 heuristic. These labels describe evidence. A backdrop can coexist with a pinned
Dock, and a strip alone gives no reason to move a window.

Settings › Window Management › Options › **Dock log › Save…** exports the last three days for
both categories. The header includes build, macOS version, current displays, Dock surfaces and
optional preferences, with missing values marked unknown. To watch the diagnostic stream live, use
`log stream --predicate 'category == "dock-watch"'`.

## Wiring

- **`AppEntry.Kind.windowCommand`** — entries are `window-command:<id>`, published by
  `AppIndex.setWindowCommandsVisible(_:)` between the system-action and built-in command slices.
  `LauncherView.rows` mirrors that position with a "Window Management" section; the slice order is the
  flat-selection invariant, so the two must move together.
- **`HotKeyAction.windowCommand(id:)`** — persisted under
  `hotkey.windowCommand.<raw-id>`, matching the shared `HotKeyAction.defaultsKey` convention. Unlike
  folder commands there is no bound-ID index to maintain: the catalog is fixed, so `HotKeyManager.start`
  and `conflictOwner` iterate `WindowCommand.ID.allCases` and `register` no-ops on an unbound command.
- **`WindowCommandCoordinator.runWindowCommand(id:)`** is the one funnel for both palette activation and the global
  hotkey, so the feature switch cannot be bypassed by either.
- **Settings** — `windowManagementEnabled` (off), `windowManagementShowInLauncher` (on),
  `windowHalfStart` (`.left`), `windowQuarterStart` (`.topLeft`) and `windowCenterWidth` (75). All
  five ride in settings backups: they grant no permission class of their own. Each of the last three
  sits in Settings › Window Management directly under the command it tunes.
- **Per-command visibility** reuses `VisibilityStore` as-is; clearing a recorded shortcut is how a
  hotkey is disabled, so there is no separate per-command enabled flag. Each command
  row carries an alias field, dimmed while its entry is hidden from the launcher. Window commands
  deliberately get **no** launcher-category pane of their own — they are managed inside Settings ›
  Window Management.

## Testing

`Tests/window-command-test.swift` exercises command geometry, cycle memory, measured boundaries,
pointer margins, smart write ordering and a deterministic geometry sweep. `Tests/dock-recovery-test.swift`
replays the recovery state and AX writer with synthetic inputs. It covers silent clearance, stale and
fresh baselines, multiple displays, late refits, hidden-window expiry, identity ambiguity, ownership,
mouse vetoes, pinned and side Docks, strip and backdrop classification, capped Center and bottom
tiles, rollback, origin drift and read retries. `window-file-test` covers settings file syntax.
Run each harness separately with `./scripts/run-tests.sh <harness-name>`.

Hardware checks still require a Mac with real target windows.

1. Try a fixed-size window. It should retain its size and move only if the position is writable.
2. Tile a window on a secondary display above the primary, then unplug that display during a pending
   repair. The old rectangle must never be written on the remaining display.
3. Press Half and Quarter repeatedly. Check cycling, user-drag cancellation and the first step after
   a failed write. Include a cell-based terminal.
4. During a genuine auto-hide reservation, place two siblings identically. Hide one, move the other
   and let the reservation clear. Only the unchanged sibling should recover on return. Confirm a
   pinned Dock and a manual resize leave no pending automatic write.
5. Save a Dock log and check its header, AX pointer coordinates, app events and any observed surface
   classifications. Confirm disabling window management leaves diagnostics running and stops repairs.
