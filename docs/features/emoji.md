# Emoji picker

A palette sub-screen (reached like Clipboard / Calculator History) presenting a searchable emoji grid.

## Invariants

- **`Model/` stays Foundation-only** — `EmojiCatalog`, `EmojiGridGeometry` and the generated dataset are
  compiled by `emoji-test`, so an `import AppKit` there breaks the test suite.
- **`EmojiData.generated.swift` and `Resources/EmojiKeywords/` are emitted by `bun scripts/gen-emoji.js`**
  and are never edited by hand. Regenerate and commit instead.
- **Keyword packs are plain files, never `.lproj` folders.** One localization folder in the bundle
  would switch AppKit's own menus and text out of English; the app stays English.

## Layout

| Path                                                | Role                                        |
| --------------------------------------------------- | ------------------------------------------- |
| `Model/EmojiCatalog.swift`                          | The catalog model — groups, names, keywords |
| `Model/EmojiGridGeometry.swift`                     | Pure grid math — columns, item sizing       |
| `Model/EmojiData.generated.swift`                   | The dataset                                 |
| `Resources/EmojiKeywords/<language>.txt`            | CLDR keyword packs, `glyph\|terms` per line |
| `Service/EmojiIndex.swift`                          | Search index over the catalog               |
| `Service/FrequentEmojiStore.swift`                  | Persisted emoji history and usage counts    |
| `Service/PinnedEmojiStore.swift`                    | Persisted pins, in the order the user set   |
| `UI/EmojiGridView.swift`                            | The SwiftUI grid                            |
| `UI/EmojiScreen.swift`, `UI/EmojiCoordinator.swift` | The palette screen and its action surface   |

The index and the store are **effects**, so they live under `Service/` — only the three files above them
are pure.

Modified left and right arrows stay with the search field for text editing. An empty result grid
declines navigation so it cannot consume an arrow press.

## Search

- **Keywords keep their CLDR phrase boundaries.** The generator joins them with commas and keeps every
  annotation, and a single-word query fuzzy-matches the name and each keyword on its own, so a
  subsequence never spans two keywords.
- **For multiword queries, each term must start a word** in the name or a keyword, in any order.
  A literal phrase outranks words found in the name, which outrank words assembled from name and
  keywords.
- **If a phrase has no matches**, the picker drops common English filler words and scores the
  remaining words separately. It adds their scores for each emoji, counting only exact matches,
  prefixes and word starts. For example, `feeling tired` finds 😫. Phrases without filler words
  keep the first pass's results.
- **A full name ranks first, then a complete leading name word, then an exact keyword**, then a partial
  leading word: `birthday` keeps 🎂 first, and `pray` favours the annotation over "prayer beads".
- **Shortcodes work as you type.** `:fire` and `:fire:` have the same order as `fire`, and `:+1:`
  uses CLDR's `+1` annotation.
- **Other languages add keywords; English always stays.** `AppCore` loads one pack per language in
  `Locale.preferredLanguages`, matched by `Bundle.preferredLocalizations` (`zh-CN` reads `zh-Hans`), so
  a Simplified Chinese Mac finds 🐱 by `猫` and by `cat`. Pack terms join after the English keywords,
  so an English name match still ranks first. An English-only Mac reads no pack. The generator drops terms
  English already has, folds `’` to `'`, and gives katakana a hiragana twin, since an IME shows hiragana
  until conversion. Packs ship for German, Spanish, French, Japanese, Korean, Portuguese, Russian and
  Simplified Chinese.
- **Search text is folded once, at load.** `EmojiIndex` keeps a `FuzzyMatch.Candidate` for each name
  and keyword, so a keystroke folds only the query. For ASCII searches a per-entry byte mask and
  a subsequence check over the decomposed text reject impossible hits before scoring. The check
  starts over for each query word to allow reordered phrases. The index keeps the eight most
  recent rankings for backspacing, keyed by query, limit, catalog revision and usage history.
- **Usage breaks ties, never tiers.** The top 100 glyphs from `FrequentEmojiStore.top` add a 100…1
  bonus, and the store's identity and revision are in the search memo key.

## Rendering

**Selection reuses the layout.** The grid builds sections, flat selection order, navigation offsets
and row descriptors together. Changes to the catalog, pins, history, query, filter or column count
invalidate that layout. Each row receives only its selected column, or nil, so an arrow press
changes the inputs of at most two rows.

**Interaction lives on the row, never the cell.** Tap, double-tap, right-click and hover are attached
once per `EmojiGridRowView`. A fast scroll realizes every cell, and per-cell interaction
machinery — notably the `NSView`-backed right-click catcher — costs roughly **100 MB** at that scale,
which lazy containers never release. Per-row keeps it bounded to the handful of visible rows, so the
cell view stays pure content: no gestures, no overlays, no hover tracking. Hover is resolved by
mapping the pointer's x through the shared cell size and gap; points in a gap and empty trailing slots
of a partial last row resolve to nil.

**Rows sit directly under the outer `LazyVStack`.** A cell nested inside a `LazyVGrid` cannot be
scrolled to until it is realized, which broke keyboard scrolling on key-hold. Keeping rows as the
`ScrollViewReader`'s targets means any row can be reached even while off-screen. Row IDs are
section-namespaced, because a frequently-used emoji also appears inside its own category. Selecting
into the first row scrolls to the origin rather than the row, so the section header shows too.

The grid list uses the palette scrollbar (`.thinScrollbar()` + `.hideNativeScrollers()`). Its local
section header adds the item count without changing list headers elsewhere — see [ui.md](../ui.md).
Rows keep the same gap in both axes, while a selected cell expands its own blurred glyph behind the
foreground glyph so the colour wash and slim outer ring remain specific to that emoji.

## Categories, pins and density

The header category menu filters the same ordered section model used by rendering and search. The
default overview shows Pinned first, then Frequently Used and the catalog categories. Frequently Used
shows the most recently used emoji, regardless of count, in at most two rows at the current column
count; when a use or a density change rewrites it, the selection follows its emoji. Pinned glyphs live in `emoji-pinned.json` under Application Support; their order is explicit
user data and is also carried by the configuration backup. A new pin is appended without moving the
current selection; the Actions menu or ⌥⌘↑/↓ can then move it up or down inside Pinned. Every position
is counted over the pins the catalog can show, so a stored glyph it lacks — from a newer backup — never
shifts one.

The default skin tone is `EmojiSkinTone.none`. For a single modifier base, the tone goes immediately
after the base and replaces its variation selector if present. Joined components retain their own
selectors. Sequences with multiple modifier bases keep their original glyph.

Grid density is six through ten columns. Actual Size (`⌘0`) restores the ten-column default.
Zoom In (`⌘+`) removes one column and Zoom Out (`⌘-`) adds one. Removing the selected item from
the leading Pinned section keeps the selection on the neighbour that takes its place.
