# UI & Design System

The design system for Tinycast's UI, written so an agent restyling or extending it stays consistent
with what's already there. This documents **Tinycast as built** — every rule here maps to code in
`Tinycast/`. `DesignSystem/Theme.swift` is the single design-token source.

Read this before touching any view body, `Theme` value, or the panel chrome.

---

## The look, in one paragraph

Tinycast is a **command palette**: one borderless sheet of **Liquid Glass**, lightly shaded so text
holds over any desktop. Everything on it is white at a fixed alpha ramp, and the only colour is the
system accent, thin, on the row the keyboard is on. The search bar and the footer are not bars at all:
they are bare controls floating on the same sheet, and rows **dissolve** before they reach them. The
compact launcher is that sheet at its smallest, a capsule, and it grows into the panel.

That describes **Dark**, which is the design. Light is the same design with the ink inverted: a white
shade over the same glass, and a black-alpha ramp at matched stops. Geometry, type, motion and state do
not change between them.

Five load-bearing ideas, in priority order:

1. **One material.** Every borderless surface is `glassSurface(cornerRadius:)`. Depth comes from the desktop showing through.
2. **One alpha ramp, never grays.** Ink at fixed stops — white over the dark surface, black over the light one.
3. **One lit selection.** The accent marks what the keyboard will act on, and nothing else.
4. **Floating controls, not chrome.** Header and footer are transparent; the list fills the whole panel.
5. **Edges dissolve, they don't clip.** Masks, no separators between list and controls.

---

## Non-negotiable invariants

These are the things that quietly break the look if changed. Preserve them unless the task is explicitly to change them.

- **Dark is the baseline and its values are frozen.** Every `Theme.Colors` token resolves per appearance, and its **dark branch is the literal the forced-dark build shipped** — restated, never recomputed. Retune a light branch freely; touch a dark one only when the task is to change Dark. `AppCore.applyAppearance()` is the only place an appearance is assigned, from `AppSettings.appearance`; `.system` assigns `nil` so AppKit follows macOS.
- **New colors go through `Theme.Colors.ramp(dark:light:)`** (an alpha that inverts) or `adaptive(dark:light:)` (two explicit `NSColor`s, for anything that isn't a plain inversion — `glassShade`). Never a bare `Color.white.opacity(…)` in a view: it disappears in Light.
- **No grays, no opaque fills on the surface.** Reach for `Theme.Colors.*` instead of `.gray`, `NSColor.windowBackground`, etc.
- **Two things stay fixed in both appearances, on purpose.** The scroll mask gradients are **mask luminance, not color** — inverting them breaks the dissolve everywhere. And `IconCache` cannot use a dynamic `NSColor` at all: it rasterizes off-main, so the surface is carried explicitly and is part of the cache key.
- **An icon is drawn for a surface *and* a system icon style, and both move under you.** macOS restyles the icons `NSWorkspace` hands out when System Settings → Appearance → **Icon & widget style** changes, so `IconStyleMonitor` and Tinycast's own appearance both call `IconCache.invalidateStyled()`. **The monitor may not invalidate on the notification itself.** AppKit posts `NSWorkspaceIconAppearanceConfigurationDidChange` before IconServices has swapped what `NSWorkspace` vends — measured at 25–120ms behind, jittering run to run — and the images it hands back are live objects macOS restyles in place, so flattening one on the signal freezes the *outgoing* style into a bitmap nothing ever invalidates again. `IconStyleMonitor` therefore polls `IconCache.styleFingerprint()` until the pixels actually move, and only then invalidates. Waiting also sidesteps the cost: re-flattening every icon the instant a restyle begins forces a cold IconServices regeneration, measured at 160× the settled draw cost. That drops the cached bitmaps, bumps every cache key so an in-flight decode cannot repopulate a stale one, and moves `IconCache.style.generation`. **Any view that draws an icon must key its fetch on that generation** — wrap the view's own key in `IconRequest`, or call `IconCache.observeStyle()` where the icon is resolved synchronously in a `body`. It is reached through `IconCache` rather than injected precisely because icons are drawn in menus, popovers and every list, where a missed injection would be a silent staleness bug.
- **No hard dividers between the list and the bars.** The header and footer are `safeAreaInset` overlays with no background; each scroller keeps its content clear with `paletteScrollEdges()`. A list and its preview pane are told apart by the preview's card, not by a rule.
- **`glassSurface` owns the material, the shade and the clip, in that order, once per surface.** The root view ends with it (through `palettePanel(collapsed:)`), and so do the dialog, the HUD and the camera. Never restate the recipe in a view, and never put SwiftUI's `.glassEffect` around anything that holds a text field (see "Liquid Glass").
- **Don't use the native scroll edge effect** in a borderless panel: it renders a hard-bounded rectangle, or composites to nothing over the glass. Use `paletteScrollEdges()`. The Settings window is a titled `NSWindow` whose system titlebar draws the band itself (see "Settings").
- **Test over a light desktop.** Transparency and corner masking bugs only show over bright wallpaper. Dark wallpaper hides them.
- **No `NSAlert` or system popovers.** Every confirmation, failure report, value prompt and transient readout is Tinycast's own SwiftUI surface (see "Dialogs & HUD"). An Aqua alert on an alpha-over-vibrancy app reads as a different product, and its `runModal` run loop keeps Carbon hotkeys firing underneath.
- **A dialog has three independent axes; never let one infer another.** The **icon** (`DialogRequest.symbol`, required) is always the *subject's* own glyph — a command being confirmed uses its `SystemAction.sfSymbol`, so the Restart dialog shows the same icon as the Restart row. Tone never picks an icon. The **tone** (`DialogTone`: `.neutral` / `.success` / `.danger`) tints only that glyph. The **button** takes its color from `DialogAction.Role` (`.standard` white / `.destructive` red / `.cancel` secondary), so a red-glyph security warning can still carry a plain white button.
- **Resolve every glyph through `SymbolImage`, not `Image(systemName:)`.** Some catalog symbols are bundled assets in `Assets.xcassets` (`toggleBluetooth`), and `Image(systemName:)` silently renders nothing for those.
- **↵ runs the primary action, Escape cancels, and Cancel always renders leading** (the left button), matching macOS convention. A button never prints its key cap; a deliberate hover reveals its `KeyCapChip` in a `Tooltip`.
- **In the palette, a hover label is Tinycast's `tooltip`, never `.help()`**: an AppKit tooltip never appears while the app sits inactive behind the non-activating panel. A Settings window activates the app, so `.help()` shows there and stays the label to use. The tooltip hangs above its control by default; a control in the palette header passes `edge: .bottom`, since above it is off the window, and a label may run to several lines.
- **A transient readout is a HUD, not a dialog.** Every success or info confirmation goes through `MessageHUDController`'s pill, whose leading glyph *is* its `DialogTone`. A pill has no subject to name, so the icon rule above does not apply to it — and that mapping stays file-scoped so nothing can reach for it when building a `DialogRequest`. A new HUD means a new presenter, not a second shape bolted onto an existing controller.
- **Controls on glass are not glass.** Footer actions, dialog buttons and header pop-ups are bare or matte, so their roles stay legible. Only a surface that floats *over* the sheet — a menu, a dialog, the recorder callout — is glass of its own.

---

## Tokens

Source: `Tinycast/DesignSystem/Theme.swift`.

`Theme` is the single source of truth. **Never hardcode a spacing/radius/size/color that has a token.**
Add a token rather than a magic number when introducing a new value.

### Spacing (`Theme.Spacing`)

`xxs 2` · `xs 4` · `sm 6` · `md 8` · `lg 10` · `xl 12` · `cardInset 14` · `dialogInset 18` · `hudTrailing 18` · `xxl 20` · `xxxl 28`

`xxs` is the tight gap between adjacent keycap chips (used everywhere keycaps sit side by side).

Row content insets are `md`; list horizontal inset is `md`; the search icon aligns with rows via
`md * 2`; the `xl` gap after it starts the query on the row titles' column.

Section-header rhythm has two dedicated tokens: `sectionHeaderBottom` (header → first row) and
`sectionSpacing` (gap above every header **except the list's first**, which reads as the previous
section's closing padding). The emoji grid uses the roomier `emojiSectionSpacing` between its tile
groups. See "Section headers" below. `settingsSidebarInset` is the Settings sidebar list's own
section-header inset, which its version footer lines up under.

### Radius (`Theme.Radius`)

`panel 30` · `row 12` · `card 16` · `emojiCell 16` · `menuPanel 18` · `menuAttached 22` · `menuRow 10` · `dialog 20` · `dialogSymbol 16` · `menu 6` · `thumbnail 6` · `keyCap 6` · `recorderKeyCap 4` · `tooltip 8`

`panel` is half of `compactHeight`, so the compact bar is a true capsule and its corners do not move
while it grows into the panel.

**The footer actions carry no container.** A glass capsule around them read heavier than the list it
floats over. They are bare labels, a hovered one gets the `BarButton` capsule, and `paletteScrollEdges()`
takes the rows away before they could run under the text. The group sits on the `Spacing.md` gutter,
where the ⌘K menu's edge meets it.

A dialog takes `panel`, like the palette it answers for; the camera takes the tighter `dialog`.

`menu` is the shared small-control corner (sidebar tiles); `menuRow` is the slightly rounder hover highlight behind popover-menu rows.

Always `RoundedRectangle(cornerRadius:, style: .continuous)` — continuous corners everywhere, never `.circular`.

#### Concentric corners

**Where two rounded corners sit adjacent and are seen together, the inner radius is the outer radius
minus the gap between them.** Miss it and the curves stop being parallel: the inner corner reads
tight or slack against the one behind it, which is visible long before anyone can name it.

Inside a menu the rule holds exactly, and `menuRow` exists to keep it holding:

| Outer | Gap | Inner |
| --- | --- | --- |
| `menuPanel 18` | `Spacing.md 8` | `menuRow 10` |
| `panel 30` | `Spacing.md 8` | `menuAttached 22` |

**Alignment to a control outranks it.** Every palette menu hangs off a button, and its edge lines up
with that button's — `MenuPanel.inset` is `Spacing.md`, which is the footer's own horizontal padding,
and the header menus use `Spacing.md * 2` to meet the header button in its wider gutter. Anchor to the
control first, then close the corner.

**It applies only where corners actually meet.** A list row sits mid-panel with the header above and
the bottom bar below, so it shares no corner with `panel` and has nothing to be concentric with —
`row 12` is chosen for the row's own size. Forcing the rule there would round every row to 22 for no
reason.

If a pair ever does need closing, **move the gap, not the curve** — but only once you have checked
what else is anchored to that gap. A radius is shared by surfaces across several features, a placement
constant is not.

### Size (`Theme.Size`)

`panelWidth 750` · `panelHeight 475` · `headerHeight 44` · `headerPadding 8` · `compactHeight 60` ·
`bottomBarHeight 48` · `edgeFade 20` · `barButtonHeight 28` · `modeButton 36` · `glassRim 1.5` ·
`rowIcon 24` · `resultRowIcon 26` · `infoIcon 16` · `keyCap 18` · `recorderKeyCap 16` ·
`clipboardListWidth 290` · `clipboardFilterMenuWidth 200` · `emojiCategoryMenuWidth 220` ·
`menuIcon 20` · `menuVisibleRows 5.5` · `headerMenuVisibleRows 8.5` · `emojiGridInset 16` ·
`settingsSidebar 215` · `settingsSidebarTile 21` · `settingsFeatureTile 32` · `settingsRowIcon 20` ·
`hudHeight 40` · `dialogWidth 290` · `dialogButtonHeight 34` · `dialogSymbol 28` ·
`dialogSymbolContainer 52` · `dialogIcon 32`

`keyCap` sizes the palette's keycap chips; `recorderKeyCap` (both size and radius) is the intentionally-smaller Settings shortcut-recorder chip.

### Typography (`Theme.Typography`)

System text styles, except where a size is optical rather than textual: `searchField` (22pt Regular),
`answer` (28pt Semibold, the one line a lead card is there to say), the header glyphs and `menuSymbol`
(14pt Medium). `headword` is the system serif, as the Dictionary app sets one. Use `rowTitle`
(`.body`), `sectionHeader` (`.subheadline.medium`), `rowTrailing`/`bar`/`menuRow`/`keyCap`/`shortcut`
as named; no view states a size.

### Colors (`Theme.Colors`) — the alpha ramp

The **Dark column is the design and is frozen**; each value is the literal the forced-dark build
shipped. Light is the same stop with the ink inverted, and is the only column open to retuning.

| Token             | Dark           | Light          | Use                                              |
| ----------------- | -------------- | -------------- | ------------------------------------------------ |
| `glassShade`      | black **0.34** | white **0.45** | the shade over every glass surface               |
| `selectionTint`   | accent, 25% white, at 0.36 | same | the row the keyboard is on                       |
| `selectionEdge`   | white 0.22     | black 0.15     | its one-pixel rim                                |
| `selection`       | white 0.10     | black 0.09     | that row once a menu has the keyboard; a control held open |
| `rowHover`        | white 0.05     | black 0.045    | mouse-hover fill (always fainter than selection) |
| `emojiSelection`  | white 0.08     | white 0.60     | the tile under the selected emoji's glow         |
| `separator`       | white 0.10     | black 0.12     | hairlines inside a menu                          |
| `controlSurface`  | white 0.10     | black 0.08     | filled keycaps, glyph tiles                      |
| `border`          | white 0.20     | black 0.18     | control borders                                  |
| `textPrimary`     | white 1.00     | black 1.00     | search text and caret                            |
| `textSecondary`   | white 0.60     | black 0.60     | secondary labels                                 |
| `textTertiary`    | white 0.40     | black 0.42     | placeholders, shortcut hints                     |
| `menuSymbol`      | white 0.70     | black 0.70     | native popover-menu symbols                      |
| `iconPlaceholder` | white 0.06     | black 0.06     | the empty tile a row paints while an icon decodes |
| `sheen`           | white 0.04     | black 0.04     | the wash behind the Onboarding header            |
| `cardFill`        | white 0.05     | black 0.04     | settings/calc card fill                          |
| `cardStroke`      | white 0.10     | black 0.10     | settings/calc card border + inset dividers       |

`glassShade` is the ramp's inverse — it darkens the dark surface and lightens the light one — so it is
an `adaptive` pair, not a `ramp`.
`primaryAction`, `destructive` and `success` are fixed hues and adapt on their own.

Beyond these, `.secondary`/`.tertiary` foreground styles are fine for SF Symbols (they resolve against
the environment's appearance). **Selection always beats hover** when a row is both.

---

## Panel structure

Source: `Palette/PalettePanel.swift`, `Palette/RootPaletteView.swift`.

- **`PalettePanel`** is a borderless `NSPanel`: `isOpaque = false`, `backgroundColor = .clear`, `.palette` level (one above `.modalPanel`, so other apps' open panels never cover it), `hasShadow`, `animationBehavior = .none`. It hosts SwiftUI via `NSHostingView`. `PaletteWindowController` centers it slightly above screen center (`+8%`) and dismisses it on `windowDidResignKey`.
- **The results layer fills the whole panel.** The header and bottom bar attach via `.safeAreaInset(edge: .top/.bottom)` as transparent overlays that float _over_ the list. The list underlaps them and dissolves at the edges.
- **Header** (`headerHeight 44`, `Palette/PaletteHeader.swift`): a back chevron _or_ mode glyph, then the plain `TextField` (no border/background). Every sub-screen shows the back chevron; the launcher shows a magnifying glass. The search icon aligns horizontally with row content, and the query with the row titles.
- **The compact bar grows, it does not swap.** `palettePanel(collapsed:)` (`Palette/PaletteGrowth.swift`) lays the content out once at full height and animates only the glass's bottom edge, so rows are readable from their first frame. The outer frame's `minHeight: 0` is what holds the top line: the window resizes just after SwiftUI starts the growth, and without that floor the taller content is centred in the still-compact window and grows from its middle. It moves only for a change made in front of the user, and not at all under Reduce Motion. In that case the window also shrinks immediately and all shortcut buttons appear together. An expanded bar reserves no width for those buttons on hover.
- **A pointer over the compact bar brings the other screens** (`Palette/ModeShortcuts.swift`): one round button each, arriving in order. At rest, and to the keyboard, the bar stays bare.
- **Compact keyboard entry:** pressing `↓` in the collapsed launcher expands the results and selects the first row without replacing or defocusing the shared search field.
- **Footer** (`bottomBarHeight 48`, `Palette/PaletteFooter.swift`): the primary action (label + `↵`) and the Actions toggle (`⌘K`) on the right, no background. On the left, a screen's `caption(at:)` names what the rows cannot: the selected emoji, the app being uninstalled.
- **`BarButton`** is the shared bar control: bare label at rest, a `rowHover` capsule on hover, `barButtonHeight 28`. It carries the footer's two buttons and the header's filter, so those hover identically, and holds its fill while its menu is open. Hover state lives inside it, so sweeping one never re-renders the palette body.

---

## The edge dissolve

Source: `DesignSystem/Scrolling/PaletteScrollEdges.swift`.

Use `paletteScrollEdges()` on each underlapping list, before `thinScrollbar()`. One static mask covers both edges. Each ramp straddles the bar’s
inner edge, reaching zero opacity before a row can touch the query or action text.
Keep `ignoresSafeArea()` so both ramps use full-panel coordinates. The preview card and
scrollbar sit outside the mask. A partial scroll must never paint a second line of type
through the search field, even in the first few points of travel.

---

## Rows, selection, hover

Source: `Launcher/UI/LauncherList.swift`, `Clipboard/UI/ClipboardView.swift`,
`Uninstall/UI/UninstallView.swift`.

All lists share one row grammar so launcher and clipboard look identical:

- `HStack(spacing: lg)`: leading 26pt icon/thumbnail, title (`.body`, `lineLimit(1)`), optional trailing keycaps/kind label, `Spacer`. Insets: `.horizontal md`, `.vertical sm`.
- **The palette result slot is always `Theme.Size.resultRowIcon`, whatever fills it.** A glyph smaller than an app icon — the uninstall list's 16pt checkbox — is centred _inside_ that 26pt slot rather than sizing the slot to itself. Every list then starts its title at the same x, so switching palette modes doesn't jog the column sideways. The search bar uses that slot and the same gap, so its glyph centres over the icons and the query starts over the titles. The slot doubles as the hit target. Settings keeps the existing 24pt `rowIcon`.
- Clipboard thumbnails use `IconCache.appIconExtent` within that slot; synthetic row symbols use the same app-icon-shaped tile as the launcher, and say what a clip is — text, link, email, file.
- **`.rowHighlight(selected:hovered:)` (`DesignSystem/RowHighlight.swift`) is the only thing that draws a selection or a hover**: selection → hover → nothing. Every row, menu row and lead card uses it, so none can answer the keyboard differently. Only an emoji cell says it its own way: it glows in its own glyph's colours, and stops glowing on the same terms.
- **Only one selection is lit.** The shell sets `selectionHasKeyboard` to false while a menu is open, and the row behind it drops from the accent to the neutral `selection`. Increase Contrast turns the rim solid.
- **Hover state lives on the row**, not the list, so a mouse sweep repaints only the rows entering/leaving (a list-level hover rebuilds every row per move — don't do that).
- **Hover is armed by pointer movement, not by the pointer's position** (`armedHover`, `Palette/HoverArming.swift`). A palette shown under a resting pointer lights nothing, and keys or a scroll drop the highlight until the pointer moves clear of the slop radius around where it stood — a row must never light up because it *slid under* a still pointer. Two measured facts the rule rests on: SwiftUI fires hover phases for rows arriving under a stationary pointer, but **not** for a lit row that merely shifts, so `PaletteState.hoverDisarmToken` clears what is already lit; and a wheel gesture ends with a mouse-moved event carrying no displacement, so *event type is not evidence the pointer moved*. `Tests/palette-navigation-test.swift` pins both halves.
- **Scroll moves only on keyboard nav/reset**, driven by a `ScrollIntent` (`DesignSystem/Scrolling/ScrollIntent.swift`) — mouse selection targets a visible row and never yanks scroll. `.top` scrolls to the origin anchor that `scrollOriginAnchor()` installs — a zero-height overlay applied to the scrolled content _after_ its padding, so it marks offset 0 without joining the layout and the restored origin is exact (targeting the first row instead leaves the top padding hidden under the header); it is restated when the header's inset settles after mount, which moves the resting offset. A `.follow` that lands on flat index 0 restores the origin instead, so that row's section header comes back into view. A reset lands on the screen's `landingSelection` through `RootPaletteView.land()`: row 0 takes `.top`; a later row takes `.center`, which brings a row the lazy stack has not built in by id, centres it once its frame is measured and then lets go — restated, like `.top`, when the inset settles. The intent lives on `PaletteState.scrollIntent`, and only each list's `scrollFollowsSelection` reads it, inside the modifier: a new intent re-evaluates that modifier and nothing above it. One intent serves every mode — they never coexist.
- **`.follow` is an invariant, not a command** (`scrollFollowsSelection`, `DesignSystem/Scrolling/`). Each list marks its selected row with `selectionFrame(_:)`, and the modifier keeps that row inside the band between the floating bars, re-checking as the geometry and the row's frame settle, then **stops watching the moment the row is inside**. That self-release is what keeps it safe: once a keystroke has landed nothing is observing, so a wheel scroll — or a scrollbar-thumb drag, which `onScrollPhaseChange` cannot see at all — is never pulled back. Two measured facts it rests on: `frame(in: .scrollView)` reports the *inset-excluded* space, so the band is simply `0…containerSize.height`; and SwiftUI's minimal scroll-to-visible counts the strip behind the bottom bar as visible while its *destination* math respects the insets. Hence the split — Tinycast decides **whether** to scroll (`SelectionReveal`, pure, pinned by `Tests/scroll-reveal-test.swift`) and SwiftUI performs the move with an explicit `.top`/`.bottom` anchor. Scroll far by hand and the lazy stack drops the selected row, so there is no frame to measure at all: the fallback brings it back by id and the invariant, still standing, re-checks the moment it reports — which is why arrowing after a long mouse scroll lands the selection on screen rather than moving it out of sight. A one-shot `scrollTo` here left the highlight stranded under the pill whenever the target row's layout was not yet known, with nothing looking again until the next key press. **The id passed to `scrollFollowsSelection` must be the lazy container's own `ForEach` identity** — an `.id()` applied inside a row registers only once that row has been realized, which is exactly when scrolling to it is unnecessary, and the fallback that brings a dropped row back by id then has nothing to aim at.
- **A chord beside a label is a `ShortcutHint`**: bare glyphs, as macOS menus set them. `KeyCapChip` is for the places a key is the content — a tooltip, the shortcut recorder.
- **A row says what kind of thing it is only when its section doesn't.** Suggestions and search results show the trailing kind label; rows under "Applications" do not repeat it.

### Section headers

The palette lists (App Launcher, Clipboard, Emoji, Calculator History, Uninstall) render category labels
through one shared **`SectionHeader`** (`Features/Launcher/UI/SectionHeader.swift`).
The launcher shows a single "Results" header over search matches, and per-kind sections
(Suggestions / Applications / Commands) for the empty query; clipboard/history use
date buckets (Today / Yesterday / …), and the clipboard adds a "Pinned" section above them holding
every pinned entry (filtered searches included).

Spacing lives in `Theme.Spacing`: `sectionHeaderBottom` (header → first row) and `sectionSpacing`
(gap above every header **except the list's first**, which reads as the previous section's closing
padding). Each list passes `isFirst: row.id == <rows>.first?.id` so only the very first row skips the
leading gap. Headers are non-selectable display rows, so selection (keyed by id) is unaffected.

---

## Liquid Glass

Source: `DesignSystem/GlassSurface.swift`, `DesignSystem/PopoverMenu.swift`.

`glassSurface(cornerRadius:)` is the palette, the dialog, the HUD and the camera. It is three layers,
and each is there for a measured reason:

- **`NSGlassEffectView` behind the content, not `.glassEffect` around it.** Wrapping a focused text
  field in SwiftUI's modifier re-focuses it at unpredictable moments, which selects the typed query, so
  the next key replaces it. In the background the field is never touched.
- **`glassShade` over the glass, not a glass tint.** A tint is dropped whenever another window takes key,
  so the panel would change shade every time a menu opened. It is inset by `glassRim` so the system's
  lit edge stays visible.
- **The clip, on the backdrop as well as the content.** The glass view draws a shadow of its own, which
  the window's bounds would cut square. `NSPanel.hasShadow` draws the only shadow.

Text over glass is the thing to test: use the photo, white, black and dense-text backdrops.

- **Menus are Tinycast's own, not system popovers.** `.contextMenu`/`NSMenu` stall clicks for seconds inside a `LazyVStack` and spill outside the panel. `MenuPanelController` hosts `PopoverMenu` in a window of its own, hung `MenuPanel.inset` in from the panel's corner, or under the header control that opened it so their edges line up.
- **A menu's `width` is fixed, never intrinsic**, so it can't jitter as its rows change. Every header menu states its own token in the `PaletteHeaderMenu` its screen builds (`clipboardFilterMenuWidth`, `emojiCategoryMenuWidth`), so retuning one never moves another. Native footer menus add 30pt without changing those header widths.
- **`PopoverMenu`** uses `glassEffect(.regular)` with `menuPanel 18` corners and **no hand-tuned shadow** — Tahoe glass carries its own elevation; adding a drop shadow reads heavy and non-native. A footer menu raises only its attached bottom corner to `menuAttached`, the panel's radius less the 8-point inset, so the two corners are concentric.
- Its native search field is a row-height sibling of the scroller, above header menus or below footer menus. Its magnifying glass and text share the rows' own columns, so what is typed lines up with the titles it narrows. The top field stays vertically symmetric; the bottom field keeps its 1pt optical lift. Menus omit the adjacent edge dissolve and centre **No Results** in one row when their filtered rows are empty. The 8pt resting list inset belongs to the scroll content, so rows can reach the surface edges without shifting their initial position; hover fills keep the dedicated `menuRow 10` corner.
- `PopoverMenuRow`: leading glyph, label, trailing `ShortcutHint`, and `rowHighlight` on the selected row. In a menu that picks one value, `isCurrent` ticks the one in force. A header menu shows up to `headerMenuVisibleRows`, a footer menu `menuVisibleRows`. Menus animate in with opacity and scale from the anchored corner, stretching briefly to 1.003 before settling; `Theme.MenuMotion` owns the entry, settle and exit timings.
- The glyph is a `PopoverMenuIcon`: `.symbol` (SF Symbol, `monochrome`, `menuSymbol` — or **red** when `isDestructive`) `.file` (a real app icon via `IconCache`, used by the paste rows to show the paste target) or `.thumbnail` (a picture's own preview, cropped to the slot). `PopoverMenuItem` keeps a `systemImage:` convenience init, so symbol rows read exactly as before.
- **Every glyph kind shares one square `menuIcon` (20) slot**, which pins one row height. A native SF Symbol uses the dedicated 14pt Medium `menuSymbol` font; a file icon keeps its own artwork sizing inside the same slot, and a thumbnail fills it.
- Menu rows use the `md` icon→label gap; the fixed slot adds the remaining optical slack.
- **A menu's rows are a `LazyVStack`**, so opening one builds only the rows in view: the model menu runs to hundreds, and laying all of them out took seconds. The viewport's height is worked out from the row count, never measured, so nothing needs the rest. The rows hold no AppKit control, which is what keeps a lazy stack safe here (see Settings lists below).

---

## Dialogs & HUD

Source: `Windows/Dialog/`, `Windows/HUD/`.

Tinycast owns its dialogs; `NSAlert` is never used. `DialogController` is owned by `AppCore` (the
sole owner rule) and is the only presenter, so every confirmation in the app looks and behaves alike.

- **Three independent axes.** The **icon** says _what_, the **tone** says _how serious_, the **button
  role** says _what happens if you click_. None of them derives another — that separation is the
  whole point of the design, and collapsing any two of them back together is a regression.
- **Icon.** `DialogRequest.symbol` is required and is always the subject's own glyph: a system
  command passes its `SystemAction.sfSymbol`, so the Restart dialog shows `arrow.clockwise` and
  Empty Trash shows `trash.slash` — the same glyph as the launcher row the user just activated.
  The settings-file Import dialog uses `square.and.arrow.down`. Symbols render
  through `SymbolImage` (`DesignSystem/SymbolImage.swift`), never raw `Image(systemName:)`, because some
  catalog symbols are bundled template assets rather than SF Symbols — `toggleBluetooth` ships its
  own artwork since the logo is a SIG trademark, and a raw `Image(systemName:)` draws nothing for it.
- **Tone.** `DialogTone` is `.neutral` (secondary gray), `.success` (green) or `.danger` (red), and
  it tints the leading glyph and nothing else. The dialog tile lifts a neutral glyph to
  `textSecondary` for the same legibility as a key-cap symbol; semantic colours stay unchanged.
  `.neutral` stays gray rather than system blue on purpose, since a hue here should mark a state the
  way the other two do, not decorate an otherwise neutral message. There is no separate
  warning-vs-error case: both read equally severe and were only ever told apart by the icon's shape,
  which the action-derived icon now owns.
  `MessageHUDController.show(message:tone:)` (the pill; see below) takes the same `DialogTone` for its
  status dot, so the pill and the dialogs speak one tint vocabulary even though they render it
  differently. `AppCore` derives a system action's tone from `SystemActionFeedback.isNoOp`, so
  "Trash Emptied" reads `.success` and "Trash Is Already Empty" reads `.neutral`, rather than every
  pill defaulting to the same green dot regardless of whether anything happened.
- **Button role.** `DialogAction.Role` colors the label: a default `.standard` action uses
  `primaryAction`, another `.standard` uses `Color.primary`, `.destructive` uses
  `destructiveActionLabel`, and `.cancel` uses `textSecondary`. The destructive label mixes 40% primary
  ink into the system red to stay legible on a red fill. Because role is independent of tone, a
  red-glyph security warning can carry a plain white button, and enabling an opt-in feature is
  `.neutral` + `.standard` rather than a red alarm.
- **Surface.** A dialog is a `glassSurface` at `Radius.panel`, `dialogWidth 290` wide, and the pill is
  one at half its own height, so both are cut from the launcher's sheet. `DialogPanel` clips its
  `NSHostingView` layer to the same continuous radius, then lets AppKit draw the native window shadow;
  this avoids both the rectangular outline of an unshaped panel and the hard bounds of a SwiftUI blur.
  The launcher's root gains a `dialogDimming` overlay only when it remains visible behind the panel;
  actions that hide the launcher first do no dimming work. Its fade follows `dialogEnter` / `dialogExit`
  so both surfaces separate as one transition. Matte button fills come from `controlSurface`, while a
  destructive action uses the destructive tint.
- **Layout.** Subject glyph in a low-opacity rounded tile, then title (`panelTitle`) + wrapped
  secondary message and full-width actions. Everything shares one
  `dialogInset 18`. One action spans the row; two sit side by side with
  **Cancel rendered leading** only while both labels fit on one line, then `ViewThatFits` stacks them.
  Three or more always stack in the caller's semantic order. `DialogView.visualOrder` reorders only
  horizontal display;
  `onChoose(index)` still dispatches against `DialogRequest.actions`' original order, so a caller
  never has to think about layout position when it builds a request. Every role uses the regular
  callout face; semantic roles change colour, never weight. `dialogButtonHeight 34` is shared by the
  actions and dialog text fields. The fields use the non-pill `row 12` radius.
- **Keys.** `DialogPanel.sendEvent` intercepts Esc and ↵ directly instead of relying on SwiftUI
  `onKeyPress`, so the keys work without anything inside the dialog holding focus. Buttons don't print
  a key cap; after `tooltipDelay` of deliberate hover, `.tooltip(keyCap:)` fades in the shared
  `Tooltip` tile holding a `KeyCapChip` for the key the panel actually handles (`↵`, `⎋`).
  Only those two keys are ever advertised, so a shown cap cannot drift from dialog behavior.
  **↵ runs the dialog's primary action; Escape cancels**, on every dialog including destructive ones.
  Click-away resolves as a dismissal.
- **Async, not modal.** Presentation is `async` (`withCheckedContinuation`), so there is no nested run
  loop. A held hotkey can't stack dialogs: while one is up, a second request resolves immediately as a
  dismissal — which is why the old `isConfirmingCommand` re-entrancy flag is gone. The guard is keyed
  on the live continuation, not on the panel, so a dialog still fading out can't swallow the next one.
- **Entrance and exit.** A dialog starts 3pt below its final position at 8% opacity. AppKit moves the
  cached full-panel surface upward over `dialogEnter` (0.12s), with the alpha following the same curve
  so the fade masks the window's whole-pixel movement and the native shadow travels with the glass.
  There is no SwiftUI scale: scaling the content inside a full-size shadow produced a transient rim.
  Exit is an interruptible `fadeOut` over `dialogExit` (0.10s); its handler hides the window only if
  the alpha is still 0. The
  continuation resumes **before** that fade, so confirming Restart is never held up by animation.
  Other borderless surfaces retain the shared `Duration.enter` / `Duration.exit` timings and
  `PanelTransition` behavior.
- **Non-activating**, like the palette: the dialog takes key focus for its own keys without pulling app
  focus off whatever the user was in. It sits at `.dialog`, above the palette's `.palette`, and is
  centred on the **cursor's** display with the same slight optical lift the palette uses.
- **`MessageHUDController`'s pill** is every transient
  confirmation: every system action whose effect
  is invisible (`Trash Emptied`, `Hidden Files Shown`, `Bluetooth Off`). One capsule shape, sized to
  its message (`hudMaxWidth 420` ceiling), a capsule `hudHeight 40` tall, with a solid status glyph leading
  the message: a green check for `.success`, a red warning triangle for `.danger`, a grey `info` for
  `.neutral`. Only the glyph is coloured. **Here the glyph is the tone** — the
  one place that's true, because a pill has no subject to name the way a dialog does; the message
  already says what happened ("Trash Emptied"), so the icon only has to say how it went. The mapping is
  `fileprivate` in `MessageHUDView.swift` precisely so nobody can reach for it when building a
  `DialogRequest`, where the icon rule is the opposite. It leads, so the outcome lands at a glance
  before the sentence is read. Auto-dismisses after
  `Duration.messageHUD` (2.4s), and a repeat call replaces rather than stacks.
- **The same pill reports work still running**, through `showProgress(message:)`: reading
  the text out of a clipboard image has no panel to watch the answer arrive in, so the pill says
  `Reading text…` in its place and the result message replaces it when the read is done. Its leading mark is a spinner rather
  than a tone, which is why `MessageHUDView.Accessory` exists — a tone says how something *went*, and
  nothing has gone anywhere yet. The spinner is **`progress.indicator` with
  `.symbolEffect(.variableColor)`, never a `ProgressView`**: AppKit draws that one itself and ignores
  every tint given to it, so a blue spinner is only reachable as a symbol. Progress has no natural
  dwell, so it is shown with `dwells: false` and stays up until something replaces it — the caller
  owns that, so every exit from the work it covers must end in a message of its own.
- **`HUDPresenter`** owns how the pill comes and goes: one panel at a time, replace rather than
  stack, fade in, sit out its dwell, fade away, centred horizontally `hudEdgeOffset 48` above the
  bottom of a screen. **It sizes its window from a local, never from `host.frame` after attaching the
  content view**: assigning a content view resizes it to the window's current content rect, which is
  zero on a fresh panel, and a zero-width window "centers" with its leading edge on the screen's
  midline — visible only on the session's first HUD, which is what makes it easy to miss. Add a
  second HUD by constructing another presenter, not by teaching the pill's controller a second shape.

## Scrollbars

Source: `DesignSystem/Scrolling/ThinScrollbar.swift`.

Custom thin overlay scrollbar (the native one flashes and reserves a gutter inside a transparent panel).
`.hideNativeScrollers()` on the scroll _content_ forces the backing `NSScrollView` to a hidden `.overlay`
style; `.thinScrollbar()` on the scroll view draws a hairline thumb (`Color.primary` alpha 0.30 rest →
0.42 hover → 0.5 drag) that fattens on hover, with a faint rail revealed only while hovering/dragging.

Routing: the palette lists (App Launcher, Clipboard history, Emoji, Calculator history) use
`.thinScrollbar()` + `.hideNativeScrollers()`; the Clipboard preview (right pane) and every Settings
pane take the native scroller as-is. Don't reintroduce native scrollers on the palette lists.

**Native scrollers are overlay app-wide, set once.** `AppDelegate.applicationWillFinishLaunching`
writes `AppleShowScrollBars = WhenScrolling` into Tinycast's own defaults domain, which outranks the
global one. Under the system's "Automatic" setting AppKit otherwise switches every scroll view to
thick legacy scrollers the moment it sees a mouse — a scroll view is born overlay and flips ~half a
second later, which read as a thick bar flashing at the right edge of each pane. There is no
per-scroll-view shim: chasing that flip after the fact is what caused the flash.

---

## The camera panel

`CameraPanel` is the third borderless surface, beside the palette and the dialog. `CameraView` takes
the same `glassSurface`, at `Radius.dialog`, and the same optical lift a dialog takes, but the panel sits at `.floating` rather than `.dialog` so a failure report still lands
on top of it.

`AVCaptureVideoPreviewLayer` is hosted in one `NSViewRepresentable` and nothing else; the buttons
around it are Tinycast's own, `CameraButton` over `ModalActionButtonStyle`.

## Settings

Source: `DesignSystem/SettingsComponents.swift`.

Settings runs in its own resizable `NSWindow` (the SwiftUI `Settings` scene is unreliable for accessory
apps) with real traffic lights and a lifecycle wholly its own. It does not share the palette's look: **every pane is a stock
`Form` with `.formStyle(.grouped)`**, so the cards, headers, row insets and hairlines are all
system-drawn and a pane reads exactly as macOS System Settings does.

- **A row is a stock control.** `LabeledContent`, `Toggle` or `Picker`, each with a two-view label —
  the first view is the title, the rest become the secondary subtitle. Never a hand-built `HStack`
  with its own padding.
- **A row with a custom trailing control uses `SettingsRow`, not `LabeledContent`.** `LabeledContent`
  wraps its value in a selectable text field, which swallows the taps a `ShortcutRecorder` needs —
  the recorder renders but never starts recording. Stock `Toggle`/`Picker`/`Button` trailing content
  is unaffected.
- **`.settingsEnabled(_:)`, never a bare `.disabled(_:)`.** It dims as well as disables, so a
  switched-off row reads as unavailable. Keep 65% opacity on the group because macOS already
  dims disabled controls and their secondary labels. A hidden item with an active shortcut
  dims only its name and icon.
- **A secret is a `RevealableSecureField`, never a bare `SecureField`.** One eye, one place, so an API
  key, a header value and a passphrase all offer the same way to check a pasted value before saving.
  It re-hides on its own once the field is cleared, and its eye is disabled while it is empty.
- **A `TextEditor` ignores `.disabled(_:)` on macOS** — its own and an ancestor's alike. The backing
  `NSTextView` keeps its caret, its keyboard and its selection, so a "disabled" prompt box still takes
  typing and still gives up its text to ⌘A ⌘C. Swap the editor for a `Text` when it must be read-only,
  the way `SystemPromptEditor` does; dimming an editor that still accepts input is the bug, not the fix.
- **A group is a `Section`**, with `header:` for its name and `footer:` for the caption that used to
  ride under the last row.
- **A pane scans as section → setting → control, so its words are rationed.** A subtitle is a short
  phrase, and only where the title leaves out a consequence or a limit ("Shortcuts still work when
  hidden."); a footer carries a caveat, such as privacy or cost, never a restatement of its header. A
  fact every list would repeat lives once, in a tooltip — `launcherVisibilityHelp()` on each launcher
  checkbox.
- **Settings is one SwiftUI `NavigationSplitView`** (`SettingsRootView`), hosted with
  `sceneBridgingOptions = [.toolbars, .title]` so its toolbar, title and search field reach the AppKit
  window. It was an `NSSplitViewController`; in that sidebar every search bar drew a hard scroll edge
  with a hairline, which no `scrollEdgeEffectStyle` or accessory style could soften.
  `.toolbar(removing: .sidebarToggle)` goes *before* `navigationSplitViewColumnWidth`, or the column
  shrinks to AppKit's default thickness.
- **The pane's own title is not in the pane.** `.navigationTitle` puts it in the titlebar beside the
  Back/Forward chevrons. `SettingsWindowChrome` installs *before* the content mounts: the bridged toolbar
  restores the title flags it mounted over, so a later `titleVisibility = .visible` is undone on the
  first navigation.
- **Settings is the window that keeps the system titlebar.** `AppWindowController` builds
  every window with `titlebarAppearsTransparent = true`, which opts the titlebar out of the system's
  glass band; `SettingsWindowChrome.install(in:)` sets it back to `false`, so the band and its scroll
  edge effect are drawn by AppKit as a pane's `Form` scrolls under it. `.fullSizeContentView` and
  `titlebarSeparatorStyle = .none` stay — the content still runs under the bar, and a hairline would
  split the surface the band unifies. It also clears `isMovableByWindowBackground`: stock Settings
  isn't dragged by its content. Onboarding keeps the transparent titlebar it was
  tuned for. Never hand-draw a header band; a main surface takes the system's
  material, not `glassEffect`.
- `SettingsComponents.swift` holds only what more than one pane needs: **`SettingsRow`**,
  **`SettingsTabIcon`** (a pane's tile: a white glyph on the pane's own colour, as System Settings draws
  one, in the sidebar, its search results and beside the switch that turns the pane on),
  **`SettingsFeatureToggleLabel`** (the icon, title and subtitle of a feature's master switch),
  **`SettingsFilterField`** (the filter row above a long list) and **`launcherVisibilityHelp()`**.
  `ModalActionButtonStyle.swift` keeps every borderless surface's actions on one
  implementation — dialogs and the camera footer. `Onboarding/OnboardingCard.swift` keeps the older hand-drawn card,
  which that window still uses.
- **The sidebar searches every pane *and* its rows.** `.searchable(placement: .sidebar)` sits above the list and
  swaps it for a flat, ranked result list; each result carries the pane's tile, the row's
  title and a `Pane › Section` breadcrumb, and arrowing through them moves the pane, as System
  Settings does. Selection runs through `SettingsNavigationState.select`, so a result is an ordinary
  navigation the Back/Forward chevrons can walk. **A row result also reveals its section**: the pane
  scrolls the matched setting to centre and pulses its own name once (`Colors.searchFlash`) before
  settling; a result no single row answers pulses the section's header instead.
  It is a **second `List`**, keyed by
  `SettingsSearchEntry.ID`, so result identities never share a selection namespace with `SettingsTab`.
  ⌘F focuses the field, Escape clears it.
- **`SettingsSearchCatalog` is hand-written, and that is the only option.** A `Form` cannot be asked
  what rows it holds, so a new row is searchable only once it is listed there — with its anchor, its
  title and the keywords the title doesn't contain ("caps lock" for Hyper Key).
  Matching reuses `FuzzyMatch` (`Launcher/Model/FuzzyMatch.swift`), multi-term:
  every term must hit the title, the breadcrumb or a keyword, a title hit outranks the rest, and a
  pane outranks its own rows so a bare "clipboard" lands on the pane. `Tests/settings-history-test.swift`
  pins that every pane is covered and that identities are unique; row-level drift is caught in review.
  **Match ranges are deliberately not highlighted** — `FuzzyMatch` returns tier and score only.
- **`SettingsAnchor` names a section once, so the catalog and the pane cannot disagree.** An entry
  takes its pane *from* the anchor, so a row filed under the wrong pane won't compile.
  `SettingsSectionHeader(_:)` in a section's `header:` supplies the name and the id a group result
  scrolls to; `SettingsRowTitle(_:_:)` stands in for the `Text` of a row's own label and does the
  same for one setting. A section with no header of its own takes `.settingsAnchor(_:)`, an id and
  nothing else. **A catalog entry is `.init(anchor, title)` for one row and `.init(group:_:)` when
  no single row answers it** — a list, a section's master switch, a button that lives in another
  row's trailing edge. The half the compiler can't reach — a target nothing declares, which
  navigates and then sits there — is caught by `scripts/check-settings-search.js`, run from
  `scripts/lint.sh`. **Add the entry and its marker together, or lint will say so.**
- **The reveal lives in modifiers, never in a pane** (`SettingsScrollTarget.swift`).
  `.settingsScrollTarget()` on a pane's `Form` holds the `ScrollViewReader` and one `.task(id:)` keyed
  on the request, so a second jump cancels the first mid-pulse and the pane releases the request when
  it settles; `.settingsAnchor(_:)` on a `Section` supplies the `.id` and paints the wash, reading
  which anchor is lit from `\.settingsFlash` rather than having it threaded down. A collapsible
  section — Search Scopes, closed by default — puts `.settingsRevealExpands(_:for:)` on its header,
  which opens it when a result lands there; the header, because a closed section has no rows for a
  `Section`'s modifiers to run on. Any navigation that isn't a reveal clears the request, so a later
  visit to the pane neither re-pulses nor re-opens anything.
  `SettingsScrollRequest` carries a token because picking the same result twice has to scroll again
  rather than compare equal and do nothing.
- **The pulse is a pill on the name, and nothing around it is touched.** A grouped `Form` applies a
  `.background` to a row's whole *content* box, so lighting a section — or a row — paints ragged
  blocks at the width of every label, button and footer paragraph in it. (`.listRowBackground` is a
  no-op here, at section and at row level, and `.overlay` strokes every row separately.) Putting the
  pill on the label instead is one fixed shape nothing can render badly, it leaves each row's
  subtitle and control alone, and it marks exactly the words the result row showed.
- **The light is the window's, not the pane's** (`SettingsNavigationState.flashing`). Both panes are
  briefly alive across a swap, so a pane-local `@State` pulse dies with the pane that lit it, and an
  `@Environment` value doesn't reliably repaint an already-realized `Form` row. Two rules fall out:
  a cancelled reveal returns *without* ending the pulse, since cancellation means a later jump owns
  the light now; and `scrollRequest` is released only once the pulse is over, because it keys the
  pane's `.task(id:)` and clearing it early cancels the very task doing the revealing.
- **The sidebar's field is the system's, not `SettingsFilterField`.** That one is borderless because
  it lives inside a `Form` row; the sidebar's is `.searchable`, which AppKit seats as a split-item
  accessory with a soft scroll edge — the list blurs out under it, as in System Settings.
- **The sidebar's groups have no titles**, as in System Settings: the gap says enough, and the pane names
  already say what they hold.
- **An empty alias or shortcut has no box until it is pointed at** (`settingsWell(width:isLit:isFocused:)`). A
  column of identical wells read louder than the rows it served. A focused alias takes the accent rim.
  The alias uses 76pt to leave room for the command name at the minimum width. The 120pt shortcut
  column stays fixed, and titles without subtitles may wrap to a second line within the 45pt row.
- **App exclusions stay editable across Macs.** Fold missing apps into a single Not Installed
  disclosure so bundle identifiers stay out of the default list and can still be removed.
- **The sidebar's foot names the running release** (`Bundle.appVersionTitle`). It is a
  `safeAreaBar`, so browse and search lists both scroll softly under it.
- **A `Form` realizes every row it is handed, and a lazy stack rebuilds a row's AppKit controls.**
  Handed 400 apps directly, a `Form` took 750 ms and 2040 views; a `LazyVStack` in one Form row
  fixed that, but tears a row's `TextField` and checkbox — both `NSView`s — down when the row scrolls
  off and builds them again when one scrolls on, about 7 ms and 4 ms on macOS 27. A fast scrollbar
  drag replaces a screenful of rows per update, so the list froze for 100–400 ms at a time.
  The Applications and folder-command lists therefore use `LauncherItemsTable`, an `NSTableView`
  filling one Form row; the shorter launcher-item lists use native Form rows. The table keeps a
  screenful of cells and hands each a new entry, and each cell hosts the
  SwiftUI `LauncherItemRow`, so a reused row's controls update in place. A hosted row inherits nothing
  from the pane, so the table injects the stores the row reads, and moves Tab on to the next row's
  alias field itself; rows are a fixed 45 pt to match the native Form rows. A negative `.padding`
  doesn't move an AppKit view, so the table hangs 11 pt into the Form row's padding at the top
  (including the search divider) and 10 pt at the bottom, matching native row origins without
  adding space after the last row.
  `SettingsListMetrics` keeps row icons at one size, and `SettingsScopeRow` renders folder and
  application scope icons consistently across pages.
  A long list whose rows hold no AppKit control can stay a `LazyVStack`.

### The shortcut recorder callout

`ShortcutRecorder` is a **120pt** field showing only the binding. A single modifier binding puts a small
L/R beside its glyph inside the same cap; double presses show only the two glyphs. The side follows
the modifier identity macOS reports after remapping. Ordinary combos have no side label. Recording is
narrated by `ShortcutRecorderPopover`, a small **132 × 82** callout above it: caps, one label line, an
`esc` cap in the top-left corner. Its fixed frame shows the prompt (`⌥ A` at half opacity, "Type a
shortcut"), live held keys with their reported side, a pending second modifier tap, or a conflict
(rejected caps + owner, orange).

- **An ancestor draws it.** The open recorder publishes its bounds via `ShortcutRecorderAnchorKey`;
  `.shortcutRecorderPopoverHost()` sits on `SettingsDetailView` — one host above every pane's
  `Form`, and on `OnboardingView`. An overlay on the row would be clipped by the scroll view. A
  recorder in a `LauncherItemsTable` cell sits in its own hosting view, where the preference stops,
  so the cell reports the recorder's frame and `LauncherItemsSection` republishes it as the anchor.
- **`shortcutPopover.width` is load-bearing.** The callout centres on the recorder only while it
  fits either side of it; wider than that and the clamp kicks in and skews the caret.
  `Tests/callout-test.swift` pins this.
- **One glass shape.** `CalloutShape` (`HotKeys/UI/`) draws body and caret as a single path so `glassEffect`
  lenses them together. The caret is two straight edges meeting at an arc — a rounded-tip triangle,
  not a dome. Stock `.regular` glass, no hand-tuned shadow, as in `PopoverMenu`.
- **Placement is pure.** `CalloutPlacement` (`HotKeys/UI/`) picks above-vs-below, clamps, and walks the caret;
  the harness compiles it against the real `Theme` so a retuned token can't outdate the assertions.
- **`KeyCapChip.Scale`** is `compact` / `standard` / `hero` — three tokenised sizes, no stray frames.
- `allowsHitTesting(false)`: clicks reach the capture session's mouse monitor; a click on the active
  recorder toggles it off, and a click elsewhere closes it.

### Lead cards

Source: `Launcher/UI/LeadCard.swift`, `Calculator/UI/CalculatorCardView.swift`, `Launcher/UI/ColorCard.swift`.

An answer to the query itself sits above the results as a lead card. `LeadCardAnswer` is its one layout:
a leading glyph on the rows' own column, what was asked in `rowTrailing`, the answer in `Typography.answer`
beneath it, and one trailing slot — the units a conversion crossed, or the colour itself. The calculator
and the colour card both fill it in, so neither can drift from the other. A trailing operator keeps the
last complete result visible while the next operand is being typed, and digits roll to their new value.

---

## The palette search field

Its placeholder is drawn by Tinycast, not by the field's `prompt` — an `NSTextField` renders a prompt
through either its cell or its (one point taller) field editor, so a real prompt steps vertically when
focus moves. Don't reintroduce `prompt:` on that field. Drawing it costs one thing the real prompt
gets free: it must be gated on `PaletteState.isComposing` as well as an empty query, or it sits under
an IME's marked text. See
[features/palette.md](features/palette.md#the-placeholder-is-tinycasts-not-the-fields).

## Rules for agents working on the UI

- **Restyle from rendered screenshots, not guessed values.** Compare rendered screenshots over a light desktop. There's no screen-recording from the shell here — verify AppKit rendering with a `swiftc` harness that prints layer state, and let the user do visual sign-off.
- **Don't add behavior that wasn't requested.** A restyle changes appearance, not interaction — keep selection/scroll/dismiss/focus flows exactly as they are unless the task is about them.
- **New tokens go in `Theme`**, referenced everywhere. No magic numbers in views.
- **Keep the shared grammar shared.** If you change row insets, section-header style, or how a chord is set, change it for _all_ lists — divergence is the bug, not the feature.
- **Build & verify** with the real toolchain (see [`development.md`](development.md)); a design change that doesn't compile under Swift 6 mode isn't done.
