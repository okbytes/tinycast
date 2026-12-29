# Clipboard history

## Invariants

- **`clipboardEnabled` ships on — the only feature switch that does.** Absence of the key therefore
  has to outrank a stored `false` in `AppSettings.init`, and off means fully off: the poller stops,
  the SQLite file closes, the launcher commands and their shortcuts go, and Tab skips the screen.
  `ClipboardCoordinator.applyEnabled()` is the single place that applies it.
- **↵, ⌘↵ and ⌃⌘↵ trade places around one setting, and
  `ClipboardDefaultAction.action(for:on:)` is the only place that says which chord runs what.**
  Paste owns ↵, Copy ⌘↵ and Paste as Plain Text ⌃⌘↵; `clipboardDefaultAction` moves one to ↵ and
  Paste takes the chord it left, so a Copy default keeps the ↵/⌘↵ swap it always had.
  `ClipboardCoordinator.activate(_:chord:)` runs it, and ⌘1…⌘0 on a pin and a double-click go
  through the same call, so no surface can drift from the setting; ⌥↵ pastes regardless, since
  keeping the window open is a paste-only idea. The ⌘K menu lists the three in chord order, which
  puts the default first with the ↵ chip.
- **Paste as Plain Text writes `ClipboardItem.plainText` and nothing else**: the text itself without
  the [formatting](#formatting) it was copied with, or a file entry's path without its
  `public.file-url`. An image has none, so it gets no plain row, a
  plain-text default pastes it as it is, and ⌃⌘↵ on it falls back to ⌘↵ as on every other screen.
- **Clipboard writes stamp a private `internalType` marker** so the poller skips Tinycast's own writes.
  If the writer and the poller ever disagree, the app re-captures its own pastes in a loop.
- **Paste Sequentially never promotes, and its walk is frozen at the first press.** `PasteSequence`
  keeps every entry's id, newest first, and resolves each against the live history, so a promotion
  cannot repeat or skip an entry and a deleted one is passed over rather than pasted.
- **`ClipboardStore` is the resident history and its one connection; everything it needs is a file
  beside it.** `Model/` stays free of AppKit, and the store uses `isolated deinit` to close SQLite.

  | File | Holds |
  | --- | --- |
  | `ClipboardItem.swift` | the entry, its derived `textForm`, and what each type filter keeps |
  | `ClipboardStore.swift` | the window in memory, capture, pins, retention, the byte cap |
  | `ClipboardSQL.swift` | schema, statements and row mapping |
  | `ClipboardTextSearch.swift` | the full-text half of a search, and the results it last returned |
  | `ClipboardQuery.swift` | `from:`, `type:`, `today` and `yesterday` |
  | `ClipboardArchive.swift` | whole-table reads and writes on a second connection, for backup |
  | `ClipboardBlob.swift` | hashing, sizing and removing image files |
  | `ClipboardPreferences.swift` | retention, the default action and its chords |

- **A search always observes the history, even when it answers from its memo.** `search(_:filter:)` reads
  `items` before it looks in the memo; without that a view drawn from a cached answer never hears about
  the next copy. `clipboard-search-test` pins it.
- **A database that cannot be opened is never deleted.** Clips are captured but pins are authored,
  and nothing else can put either back. A damaged file is set aside as `.damaged`; a file that was
  only locked, unreadable or short of disk is left exactly as it was. See [Store](#store).
- **`items` and the image files follow what SQLite committed, never what was asked of it.** A
  refused insert, pin, promotion, delete or retention cut changes nothing on screen or on disk and
  says so through `onPersistenceFailure`.
- **A link or an address is derived from the text, never persisted.** `ClipboardItem.Kind` holds
  only what capture can tell apart on the pasteboard — `text`, `image`, `file` — so improving the
  *classifier* stays a code change rather than a database migration plus a backfill, while a new
  kind needs a new pasteboard type to justify it. `textForm` is nil for anything but `.text`, which
  is what keeps a path shaped like `apple.com/report.pdf` out of the links.
- **A `.file` entry references the file where it lies and never copies it.** Its absolute path is
  the `text` column, so the trigram index finds it by name or by folder for free, and `imagePath`
  stays nil — which is what keeps `prune`, `deleteBlob` and `owns` from ever reaching a file
  Tinycast did not write. `kind` is a plain `TEXT` column, so the case cost no migration; an older
  build simply fails to decode the row.
- **A colour is parsed from the text on demand, never stored.** `ColorValue` is the single parser
  behind the clipboard's swatches and the launcher's colour card, so the two can never disagree
  about what counts as a colour or what it converts to.
- **Formatting never rides on `ClipboardItem`.** RTF and HTML live in `item_rich` and are read when a
  clip is pasted, because a thousand resident clips would otherwise hold up to 512 KB each. They are
  opaque bytes throughout: nothing renders them.
- **The byte cap evicts only what holds bytes.** Pins, prose and referenced files are never taken by
  it, since removing one would free nothing it counts.
- **Recognized text is search metadata and nothing else.** It lives in its own `item_text` table,
  never on `ClipboardItem` and never in the resident window, so no surface can paste it, copy it,
  or classify an entry by it. The one exception is Copy Text, which the reader invokes explicitly:
  it extracts fresh in the helper and puts the text on the pasteboard — the `item_text` table
  itself is still never copied from. What an entry *is* still comes from the content that was
  captured.
- **No recognition ever runs in the app process.** `ClipboardTextWorker` spawns one bundled
  `ClipboardTextHelper` per item and reaps it, which is the whole reason Vision's and PDFKit's
  allocations do not accumulate in Tinycast. The helper is handed a path and answers with text.

## Editing and previewing

**Edit Entry** (⌘E) opens a plain-text editor for the selected text clip. Return inserts a line,
⌘Return saves and Escape cancels. Saving updates the same row and its search index, preserves its
source and pin, drops the formatting it was copied with, and copies the edit. The list keeps that
entry selected, clearing a filter or query if necessary. Deleted entries stay deleted. Blank text
and edits `ClipboardStore.fits` refuses, over 32,000 UTF-16 units, are rejected.

**Quick Look** (⌘Y) toggles a preview for an image or a supported file. `QuickLookPolicy` filters
file types. The panel closes when the selection changes or the palette closes, and moving focus
between the two panels keeps the palette open.

## Poll-based capture

**A file URL is read before the text**, because that is the whole of the bug this ordering fixes:
Finder puts the file's *display name* on `public.utf8-plain-string` beside `public.file-url`, so a
text-first poller records `IMG_1234.png` as prose. The read sits after the `internalType` and
sensitive-type guards, which stay unconditional — a secret must never be recorded whatever shape it
arrives in. `NSPasteboard.types` is the union over every item, so a marker on any one of them
condemns the whole copy. A bare screenshot carries no file URL and still falls through to the
`.png`/`.tiff` branch.

**One capture reads one copy.** `poll` consumes the `changeCount` it saw, and `capture` admits a
payload only if that count still stands once the payload is read. Another app can replace the board
between two reads, and the markers checked at the start say nothing about the copy that replaced it:
a password would be recorded as the plain text before it. The newer count is left unconsumed, so the
next poll reads that copy with its own markers.

**Size is checked before content.** Text is weighed as raw bytes first — over three per UTF-16 unit
of `maxTextLength` it can never fit — because decoding and counting a 10 MB copy holds the main
thread for about a second, with the summon shortcut dead meanwhile. An image is refused over 32 MiB
encoded or over 8,192 pixels on an edge, and a refusal is logged. Images are converted one at a time,
in the order they were copied, so a run of TIFFs never holds more than one decoded bitmap.

**An image's own header says what it is, not the type it was offered as.** `storablePNG` keeps a real
PNG byte for byte and re-encodes anything else, so a JPEG offered as `.png` is not stored as one. What
is re-encoded has to be decoded first, so its header must also promise no more than 64 MiB of pixels,
counted as four channels at the image's bit depth: a 5K screenshot (5120 × 2880) fits at 8 bits a
channel and not at 16. The PNG that comes out is held to the same 32 MiB.

With inline pixels present, the source app’s own sandbox container counts as temporary storage.
If the board supplies no usable file, plain text or image, capture can extract text from RTF or
UTF-8 HTML up to 256 KiB. The HTML reader skips scripts and styles, blocks external entities and
does no web rendering. The entry is that plain text, with the original kept beside it as
[formatting](#formatting).

`ClipboardManager.fileURLs(on:volatileRoots:)` takes both the pasteboard and the roots as
parameters, so `pasteboard-test` can drive an `NSPasteboard.withUniqueName()` and its own scratch
tree: a harness that touched `NSPasteboard.general` would land in the reader's own running Tinycast
as a genuine copy. `PasteboardFiles` reads each item's own `public.file-url`, so a copied `http` URL stays a link;
returns nil rather than an empty array, so the text branch runs; caps a batch at
`maxCapturedFiles`, so a Finder select-all cannot insert ten thousand rows on one tick; and
**rejects a file under a volatile root** (`/tmp`, `/var/folders`, `~/Library/Caches`), because an
app that stages a temp export beside better inline content must keep the inline content. Paths come
back reversed so the *first* file copied ends up leading the history. Durability checks stop after
32 accepted files, and decoding stops with them: the reader takes the cap and the durability test
together rather than filtering a list it has already decoded whole. Rejected paths do not consume
the cap, a path rejected once is not looked up again in the same pass, and even a rejected modern file URL suppresses the legacy filenames fallback. The uncapped
`PasteboardFiles.urls(on:)` that attachments use is the same reader with no limit and no test.

`ClipboardManager` runs a 0.5s `Timer` watching `NSPasteboard.general.changeCount`. To avoid
re-capturing Tinycast's own writes, every write stamps a private `internalType` marker on the
pasteboard and the poller skips anything carrying it. `Paster.willWriteGeneral` runs before every
write `Paster` makes to the general pasteboard, whose previous copy the write would otherwise erase
before a poll had seen it.

`stop()` is the off switch: it drops the timer and the fast-user-switching observers, and clears the
`isCapturing` flag that `prepareForTinycastPasteboardMutation` reads — so a paste Tinycast performs
itself no longer drains the pasteboard into history either.

Existing clips survive being switched off, since a history is captured rather than authored and
nothing else can put it back. **Clear history stays live with the feature off** —
`ClipboardCoordinator.clearHistory()` reopens the file, clears the unpinned rows and closes it again — so a reader
who turns the feature off can still erase what it kept.

## Formatting

A text copy keeps the `.rtf` and `.html` beside its `.string`, so ↵ pastes bold, links and tables as
they were copied. `Paster.write` puts all three on **one** `NSPasteboardItem`, so a rich editor and a
plain field each take what they understand; Paste as Plain Text writes the string alone.

- **A flavor is kept whole or not at all.** Each has its own cap of `ClipboardStore.maxRichBytes`
  (256 KiB), and one past it is dropped, since truncated markup is broken markup. The text is kept
  either way.
- **It is read in the same capture as the text**, and `changeCount` is checked after the last read, so
  a copy that lands in between costs the whole capture rather than mixing two.
- **A copy of several pasteboard items keeps none.** `.string` joins every item's text, but a flavor
  reads from the first alone, so pasting it would silently lose the rest.
- **It belongs to the exact text.** A trigger drops the row when `updateText` changes the text, inside
  the same statement. A save that changes nothing keeps it.
- **Repeating a copy replaces it whole**, never one flavor at a time. A plain repeat brings nothing to
  replace it with and leaves it alone.

Backups carry the plain text only.

## Store

`ClipboardStore` is SQLite-backed: rows plus a trigram FTS5 index in `clipboard.sqlite3`, with image
blobs as loose PNG files, all under `~/Library/Application Support/<bundle-id>/`. The images folder
is mode 0700, and a new database or image is 0600. The `items` window keeps up to 1,000 rows plus any
pins that prevent further trimming. FTS search reaches older rows. A multi-file copy is one
transaction and one write to `items`, since each write re-renders the list and restarts a text
search.

**A copy already in history leads it again instead of adding a row**, however far back it is. The row
keeps its id, its pin and its recognized text, and takes the new time and source app; a pinned one
holds its place in the Pinned section. `items_text_prefix` indexes the first 64 characters, so
finding a repeat does not scan the table on every copy (26 ms at 200,000 rows without it). Only
identical text matches. Where an older history already holds twins, the pinned one is preferred and
the others are left to age out.

**An image is matched by the SHA-256 of its PNG**, kept in `item_hash` and computed off the main actor
before anything is written, so a repeated screenshot costs no second file. The match counts only
while its file is still on disk. Restored images are hashed once their rows commit. Images captured
before this table existed have no hash, so the first repeat of one is stored again.

**Unpinned clips may hold 512 MiB on disk**, `defaultMaxStorageBytes`: the image files Tinycast owns,
plus the bytes in `item_rich`. Past that `prune` evicts the oldest clips that hold any, in the same
transaction as the retention cut, and removes their files once it commits. Rows without such bytes are
passed over. **Oldest means `created_at DESC, rowid DESC`, never the rowid alone**: a restore gives
old clips the newest rowids, and by rowid they would push out newer copies made here. A clip that does
not fit in what is left is evicted without being counted, so it costs no older clip that still fits.
Unpinning ends a clip's exemption and runs the cap at once. Weighing every clip took 137 ms at 200,000 rows, so `storageBound` keeps a figure the
true total never exceeds: it starts as everything on disk, grows with each copy, and the clips are
weighed only when it passes the cap.

**Application Support, not Caches.** `~/Library/Caches` is excluded from Time Machine and the system
may reclaim it at any time without telling the app, so a history kept there survives neither a restore
nor a full disk — while the retention setting offers **Forever** and a pin is an explicit act.

**A failed open is classified by SQLite's result code**, read before the handle is closed:

- **Damage** — `SQLITE_CORRUPT`, `SQLITE_NOTADB`, or `SQLITE_ERROR`, a schema this build cannot
  prepare. The database moves to `clipboard.sqlite3.damaged` with its `-wal` and `-shm` beside it,
  replacing any older set, and a new history starts. The suffixes stay last so that `sqlite3` can
  still open the set, and the log moves too because the newest clips may exist only there. Image
  files stay where they are, since the damaged rows still point at them.
- **Anything else** — busy, locked, unreadable, out of space, an I/O error. No file is touched. The
  history lives in memory for the session, and the next `open()` tries again. Those copies are not
  written back afterwards, which is why the message says how long they last. **Images are not kept at
  all without a database**: no row would name the file, so nothing could ever delete it.

`onPersistenceFailure` carries a sentence fit to show. Failures the reader's own action caused always
speak; ones every copy would repeat speak once, until a write succeeds. The store opens in `init`,
before anyone can listen, so news of a quarantine waits for the callback to be set. The connection
waits 250 ms for a lock, on the main thread, which outlasts another connection's commit.

Image capture (TIFF→PNG re-encode + blob write) runs off the main actor via detached tasks; row
inserts, original-text search, and pruning stay on the main actor.
Clear and close both invalidate pending captures. A late write removes its blob without publishing a row.
Image copy publishes the original PNG, a file URL and the private marker together, so compatible
terminals can accept a path and image editors can use pixels. The path lasts only as long as the
image in history. Save a separate copy for permanent use.

For large images owned by Tinycast, `ClipboardTextHelper` creates 256 px and 1,080 px PNGs on
demand under `.thumbnails`. Decoding falls back to the original if a copy fails. One queue orders
generation and removal. Deleting the original schedules deletion of both copies, and a sweep at
load removes orphans. Referenced files never get sidecars.

**A backup reads the whole table, not `items`.** `ClipboardArchive.forEachItem(inDatabaseAt:)` is `nonisolated`
and opens a second connection, because the resident window stops at 1000 rows while the table is
capped only by age — an export that read `items` would silently drop the rest of someone's history,
and walking an uncapped table is not main-actor work. That connection is `SQLITE_OPEN_READWRITE`,
not read-only: a read-only connection to a WAL database still has to create its `-shm` file, and
fails confusingly when it cannot. It reads in `rowid` order, oldest first, so a streaming
import rebuilds the same order it exported.

**A restore streams back the same way.** `ClipboardArchive.importItems(inDatabaseAt:adoptingImagesInto:_:)` is the
one insert path a bulk import takes, `importEntries` included: it hashes the existing rows once into a
dedupe set rather than scanning the table per candidate, holds one transaction, and moves a staged blob
into `imagesDir` for a new entry or to repair a missing file. It answers with the rows it committed: an id
already in the table costs its own row, and any other failure rolls the whole batch back and removes
the blobs it had moved in. `adoptingImagesInto` is nil where the paths
handed in are already the ones to keep.

**A file already under a restored image's name is reused only if it is that image**: a regular file,
not a link, with the same bytes. Even when a history row holds that name, a different file stays intact
and the incoming image gets a fresh
`<UUID>.png`. Its row then no longer matches the backup by path, so a repeat of that restore is
recognized by hash. A clip already in history whose file is gone gets the file back. Adoption first
waits for the queue that deletes blobs, or a file it reuses could still be removed with its old row.

**The load query is deliberately two indexed branches**, not one `pinned_at IS NOT NULL OR rowid >= ?`.
It fetches every pinned row plus the newest `memoryWindow` unpinned ones, keyed off the floor rowid
that `windowFloor` looks up. The planner cannot drive an `OR` from an index while preserving row
order, so the single-predicate form reads the whole table instead. The floor is 0 — meaning no floor,
load everything — while the history is shorter than the window.

Searching is trigram FTS, which needs **at least three characters**; shorter queries, and the
no-database fallback path, filter the in-memory window instead. Results are memoized one query deep,
with a second memo for the empty query, and both are invalidated whenever `items` changes.
The FTS query stops at the newest `searchLimit` rows that qualify, so a broad query never builds more
items than it can show. **Eligibility sits inside that limit.** Pins are matched separately in
memory, so the statement skips them, and it takes the one `kind` a type filter can match; filtering
afterwards let 200 newer pins or files hide every older match. Telling a link, colour or email from
prose is done in Swift and still applies after the limit. `promote` updates the row's timestamp and rowid in one statement
rather than deleting and re-inserting it, because a delete would take the row's recognized text with
it; an update trigger moves the original-text FTS entry to the new rowid. The UUID and the image blob
are untouched.

Files under the store's own `imagesDir` are **owned**: pruned and deleted with their row. External
references — an image imported from another app's cache — are left on disk when the row goes. A
retention cut can strand hundreds of files, so those deletions run on `ImageDerivative.queue` to keep
capture-time pruning from hitching.

## Image and PDF text search

**Search text in images and PDFs is off by default.** The per-machine switch is excluded from
settings backups. A cold disabled launch creates no OCR schema, indexer, search task or Vision request,
and loads no extracted strings. Existing derived data stays on disk when disabled and is reused on
reenabling; deletion and retention still remove it with its original item.

When both clipboard history and text search are enabled, `AppCore` creates its
`ClipboardTextIndexer`. It recognizes locally with Vision's `RecognizeTextRequest`, starting one
background-priority job after two seconds without input, even while the palette is open. A 250 ms
pause separates items; continued typing or mouse movement defers the next job. Existing and imported
history is backfilled, including rows beyond the resident window. Nothing recognizes on the capture
or search path. When only failed work is left the indexer sleeps until a retry is due — a new capture
wakes that wait — and an empty queue exits rather than polling.

Turning either switch off cancels the run in flight; the indexer is kept and reschedules itself once
that run winds down, which is why `applyClipboardTextSearch` can be called again at any time.

Recognition runs in a bundled `ClipboardTextHelper`, one item at a time, and Vision's and PDFKit's
state leaves with it. The parent accepts at most 32 KB from the helper's output pipe, propagates
cancellation, and terminates and reaps a helper that runs past 60 seconds. One that ignores
`SIGTERM` for 600 ms is killed, so a wedged framework call cannot hold the queue. `ClipboardTextWorker`
does its blocking read and wait on its own `DispatchQueue`, never the cooperative pool. No helper
exists while text search is off or the queue is empty — a Copy Text trigger is the exception: the
helper is bundled either way, so an explicit extraction spawns one with the search switch off.

Images include owned clipboard PNGs and referenced image files. Referenced PDFs use PDFKit's embedded
text page by page, with Vision OCR for pages without text. Mixed text-and-scan documents therefore
remain searchable; images embedded on a page that already has text are not separately OCR'd. All
processing stays on this Mac. Extracted text is search metadata, never the value pasted or
copied — Copy Text below is the deliberate exception, a copy the reader asks for.

The derived `item_text` table and its trigram FTS index persist metadata without adding extracted
strings to `ClipboardItem` or loading them into the resident history. Original text/path search returns
immediately. A cancellable off-main SQLite query adds OCR-only matches for All, Images and Files;
Text, Links, Emails and Colors never consult OCR. Type classification always uses original content.
There is no spinner or skeleton. Pins lead in pin order, ordinary unpinned matches keep theirs, and
OCR-only unpinned matches of the active type fill what is left of the same `searchLimit` budget, in
history recency rather than extraction order — a deliberate choice to let an ordinary match answer
first. Queries under three characters consult only the resident window and pins.

Each reader takes a 2 MiB SQLite cache budget and closes its connection when it finishes. A new
query or filter, palette dismissal, disabling, and any history mutation cancel work that is now
obsolete, and a request identity keeps a late answer from publishing. Publication follows the
selected item by UUID; pinning and promoting keep the matches already on screen while it refreshes.
Clearing or reloading rotates the extraction generation, and the insert selects its row rather than
naming it, so it cannot recreate a deleted entry. Backups stream the original fields and never load
OCR metadata.

Work is bounded: files up to 32 MB, the first 64 PDF pages, a 4,194,304-pixel bitmap budget with a
4096-pixel maximum edge, and 32 KB of UTF-8 text per item. An empty, unsupported or oversized input
is a completed attempt. Failed recognition, a locked or unreadable input and a helper failure go to
`item_text_failures` instead: up to three attempts 30 seconds apart, which never block another item.
Success and deletion clear that state. Enabling text search resets failures and earlier empty
attempts so they can be tried again, keeping recognized text that is not empty — so an empty input
may be reprocessed on a later launch, but nothing retries forever inside one session. Tall bitmaps
are recognized in full-width 2048-pixel strips overlapping by 256 pixels, with Vision's relative
minimum text-height cutoff disabled so it cannot discard small text on a tall screenshot or page.
Strips never split a line across columns, and each keeps only the lines centred in its half of an
overlap, so a line is read once and the text keeps its reading order. A referenced file is read once
when it is indexed; editing it later does not refresh the historical search text. Backups carry the
original content and references, and a restored entry is recognized again.

## Copy Text from an image

**Copy Text** extracts the text in the selected image entry and puts it on the pasteboard. One
coordinator entry point, `ClipboardCoordinator.copyImageText(_:)`, sits behind both surfaces: the
⌘K Actions-menu row and the **⇧⌘T** chord (which requires the expanded list, like the other row
chords, and closes an open menu). `ClipboardItem.offersTextExtraction` is the one eligibility
answer — a captured `.image` entry, or a `.file` entry whose kind is an image (a screenshot copied
in Finder) — and it is never a PDF, which stays a background-indexing capability.

The action closes the palette and shows a "Reading text…" progress pill, then stats the file off
the main actor, since a stat on an unmounted volume can stall: a vanished referenced file raises the
HUD every action on that row uses, and a pruned blob says "That image is no longer available." —
the palette is already down, so a HUD is the only thing that can speak. `ClipboardTextWorker` then
spawns the bundled helper: no Vision runs in the app process, nothing reads the `item_text` table,
and nothing depends on the text-search switch, whose helper is bundled either way. The extracted
text is written with `Paster.copyPlainText`, **unmarked**, so the copy enters history like Copy
Path does, and the pill is replaced by the outcome — **Copied text**, **No text found** when the
helper succeeded but recognized nothing, or **Couldn’t read the text** when it failed.

Only one extraction is in flight: a second trigger cancels the first, whose helper is terminated
and which reports nothing. A result never overwrites a newer copy — when the pasteboard's
`changeCount` moved while the helper ran, the text is dropped and the pill says **Clipboard
changed, text not copied**.

The bounds are the indexer's, stated precisely: the helper truncates its output at 32,000 UTF-8
bytes, so a text-dense scan can copy *partial* text under a success HUD, and an input over 32 MB
extracts as empty and lands in **No text found**. The source row is not promoted — a copy is not a
paste.

## Type filter

`ClipboardScreen.headerMenu` hands the palette a `PaletteHeaderMenu`, which the shell draws as the
button at the trailing edge of the search field and as the menu under it, so this menu, the emoji
picker's and ⌘K are the same view on the same glass. **⌘P** toggles it; ↑/↓, ↵ and Esc come free from `RootPaletteView`'s one menu path, and the
menu opens highlighting the *active* filter, ticked, the way a pop-up button does.
A native, row-height search field above the rows filters their titles with the shared fuzzy matcher;
an empty result centres **No Results** in one row. Escape clears a non-empty query before closing.
The filter is not gated on the list having rows: an over-narrow filter empties it, and the button is
the way back out.

`ClipboardFilter` owns the seven cases and everything the UI needs from them — title, glyph, and the
`emptyMessage` that stops "Clipboard history is empty" from appearing over a history that only looks
empty. A typed query that finds nothing says "No matching entries" instead. The cases are **exclusive**: a copied URL is a link, not a narrower kind of text, so *Text
Only* means prose, and *Colors Only* takes `#FF5733` out of it.

`ClipboardItem.textForm` derives `plain`/`color`/`link`/`email` from the text on demand — nil for an
image.
The classifier is guarded cheapest-first, because `rows` is rebuilt every render: anything over
2048 UTF-8 bytes is plain by definition (`utf8.count` is O(1), `count` walks graphemes), then
a colour, then anything holding whitespace, then a `scheme://` or `mailto:` prefix, an address
shape, and finally a bare domain. Colour runs **before** the whitespace reject, because
`rgb(255, 87, 51)` is one value that happens to be written with spaces in it — every later branch
is a single token by definition. That last step is the only one needing judgement — `report.pdf`
and `index.html` are
domain-shaped — so a bare domain must be lower case (which is what keeps `Safari.app` out) and end
in one of a compact set of TLDs people actually copy. It is a heuristic whose worst case files a row
under the wrong type, and `clipboard-test` pins the cases that matter.

`search(_:filter:)` filters **after** the pinned/rest split, so a matching pin still leads its block
in pin order, and the filter joins the search memo's key — keying on the query alone would serve
stale rows for a render or more, since the filter changes without the query moving. One consequence
of filtering after the fact: the FTS statement knows a row's `kind` but not its text form, so its
`LIMIT 200` covers links, colours, emails and prose together. A narrow filter over a broad query can
show fewer rows than the history holds, though never because files crowded them out.

## Search operators

A query can narrow itself, in any order and beside ordinary words. `ClipboardQuery` in
`ClipboardQuery.swift` splits it, and every operator must hold, along with the type menu:

| Typed | Keeps |
| --- | --- |
| `from:safari` | clips whose source app's bundle ID or listed name contains it, in any case |
| `from:"google chrome"` | the same, for a name with a space |
| `type:image` | one type: `text`, `image`, `file`, `link`, `color` or `email` |
| `today`, `yesterday` | clips copied on that calendar day, as the section headers count it |
| `"from:safari"`, `"today"` | the words themselves, searched for as text |

**Anything that is not an operator is searched as typed.** `from:` without a value and `type:string`
stay text, so searching for code still works. Quotes come off only where they shield an operator;
`say "yes"` still looks for the quotes. A query without an operator takes the path it always did.

**Type operators become the filter; the rest becomes a `Narrowing`**, a set of bundle IDs and a date
range that SQLite and Swift both compare against. It sits inside the search limit, for ordinary and
recognized text alike, so 200 newer matches from other apps cannot hide the one asked for. An operator
with no words, or fewer than three characters of them, filters the resident window, as the type menu
does. The memo carries the day it was made on, so `today` empties at midnight.

`Model/` cannot ask what an app is called, so `AppCore` hands the store a lookup into
`AppIndex`. It is a property of the store and not an argument, because the coordinator resolves rows
through the same search and must land on the same ones. An app no longer installed matches by bundle
ID alone.

## Colours

A copied colour is drawn as the colour and can be copied back out in another notation. Two
surfaces read one parser: the clipboard history, and the launcher, where pasting a colour answers
with a card the way the calculator does.

`ColorValue` (`Model/`, Foundation-only) is that parser. It takes the CSS spellings people copy —
the four hex lengths, plus `rgb()`/`hsl()`/`oklch()` and their alpha forms in both the comma and
CSS4 space-and-slash syntax — and stores **sRGB components**, so every notation derives from one
source rather than a second parser that can drift from it.

**A colour is rejected rather than approximated**, because a wrong swatch filed under Colors Only
is worse than none. An HSL channel must carry its `%`, or `hsl(120, 100, 50)` clamps to white.
Arguments are counted, so `rgb(255,,87,51)` is malformed rather than three good ones with a hole;
each side of a `/` is counted separately, or `rgb(0 255 / 0.5)` reads an alpha as its blue channel.
`Double` also parses `nan`, `inf` and Swift literals CSS never writes, and every notation ends in
an `Int(_:)` that traps on a non-finite value — so the reject sits at the parse boundary.

`ColorFormat` offers four notations: hex, `rgba()`, `hsl()` and `oklch()`, plus the two spellings
named for their alpha, which `offered(for:)` drops from an opaque colour — six rows at most, four
for an opaque one. The digits themselves are `ColorDigits`, private to that file: writing a colour
is the format's business, not the value's. The rest of CSS Color 4 — the space-separated forms,
`hwb()`, `lab()`, `lch()`, `oklab()` — and the `NSColor`/`UIColor`/SwiftUI spellings were all built
and then removed: they
restate the same four answers, and a row you scroll past to reach the one you wanted costs more
than it gives. `oklch()` stays as the one perceptual space people write, and `hsl()` keeps one
decimal because whole degrees cost up to 5/255 on the way back. `clipboard-test` sweeps every
offered notation and re-parses it, bar `oklch()`: it states fewer digits than the channel the
sweep compares to.

`ColorSpaces.swift` holds Oklab and its polar form, both ways — matrices and cube roots, no tables.
Oklab is private to it: `oklch()` is the one thing it exists for. A neutral is stated with no hue at
all, since `atan2` over two rounding errors still names a direction.

The notations are a menu of their own under the launcher card, and **nowhere else** — a history
entry's ⌘K stays the actions it always was, since converting a colour is not something you reach
for while browsing what you copied. **There is no submenu** either, the palette's menu being one
level deep, so each row states its value through `PopoverMenuItem.detail`, never `shortcut`, which
renders one keycap per character. The rows carry `PopoverMenuIcon.blank`, a run of rows under one
repeated eyedropper saying nothing, and the menu keeps the standard `actionMenuWidth`: every
notation fits it, and a menu that widened for its content would jump as rows changed.

`ColorSwatch` is the one place a colour is drawn — row thumbnail, preview and card alike — over a
checkerboard built only when there is alpha to show, so an opaque colour never pays for a `Canvas`
nothing can see. The preview shows the colour and the copied text and nothing else. Detection is
narrow by design: anything past 64 UTF-8 bytes is not a colour, and no named colour (`red`) is
recognised, since a bare English word is prose far more often than CSS — and **a colour is never
named**: `#D6D6D6` is a swatch and its digits, never *Silver*. `NSColorList` naming was built,
measured and removed; it knew only the 59 names macOS ships, so most colours read as nothing, and
CSS's own (`gainsboro`) are in no catalog at all. The card runs **after** the calculator, which
costs nothing — no colour notation is also an expression.

`ColorCard` is built from the calculator card's own parts — `LeadCardAnswer` and
`.leadCard(selected:)` — so a lead card can't change height or hover with its kind. Its swatch is
**stretched to the card's two lines rather than sized**, since no notation has a fixed height.

## Pinned entries

A row's ⌘K Actions menu carries **Pin Entry / Unpin Entry** (⌘., since ⌘P opens the type filter),
persisted as a `pinned_at` column on `items` —
a stamp rather than a flag, because the Pinned section is ordered by _when you pinned_, not by
recency.

Pins change five things:

- **Order.** `search` returns pinned rows first — for the empty query and for FTS hits alike — under
  one "Pinned" section above the date buckets, in pin order with the oldest pin at the top, so a new
  pin joins the end of the section instead of displacing the ones already there. `items` itself stays
  in pure recency order; the display split is memoized next to the search memo and invalidated with
  it. Original text on pinned rows is matched **in memory**
  rather than taken from the FTS result, since the statement's `LIMIT` could otherwise drop one out
  of a busy query's matches — which holds because every pinned row is resident in `items`, however
  old (`load` fetches them all, and neither the window trim nor pruning drops one). OCR metadata
  for matching pins is queried separately off-main without the unpinned result limit.
- **Unpinning re-recencies.** An unpinned row rejoins the history as its _newest_ entry (Raycast does
  the same) rather than dropping back into the date bucket it came from, which would scroll the list
  out from under the selection. It uses the same atomic timestamp and rowid update as `promote`. Its
  bytes count toward the storage cap from then on, so older clips can go in the same step.
- **Retention.** Pruning skips pinned rows (`AND pinned_at IS NULL`), so a pin outlives the retention
  window — and "Clear History" skips them on the same condition, so only `remove` drops a pin.
- **Selection.** Pinning lifts a row out of its date bucket, so `ClipboardCoordinator.togglePinnedClip` moves the
  palette selection to the row's new index in the _current_ results and bumps `palette.followToken`,
  which is what makes the list scroll the highlight back into view.
- **Landing.** A pin shapes the order, never the default selection. Every reset — opening the screen,
  clearing the query, changing the type filter — lands on the newest clip below the Pinned section
  (`ClipboardStore.landingIndex`), and the palette centres it so the pins stay in view above. A typed
  query lands on its first match instead, pinned or not: the pins are results then, not a shelf.

Pasting a pinned entry deliberately does **not** promote it: it holds its place in the Pinned
section, so `promote` skips pinned rows instead of rewriting the row and its FTS entry for no
visible change.

Paste and Keep Window Open (⌥↵) does not promote any entry. The rows hold still under the
selection, so ↓ then ⌥↵ pastes a run of entries in order. `Paster.write` therefore only writes the
pasteboard. Normal paste and copy promote the entry. Keeping the window open skips promotion.

`PinSlots` (`Clipboard/Model/PinSlots.swift`) gives the visible Pinned block ten palette slots:
**⌘1…⌘9 then ⌘0**. A slot uses the current query and type filter, so its first entry is the first
visible pin; a missing slot is a no-op, and an eleventh pin is listed but has no chord. They match
the physical number row, not the character the keyboard layout produces, so the same positions work
on QWERTY and AZERTY.

Holding ⌘ swaps each numbered pin's trailing label for its chord. `PalettePanel` publishes the
modifier into `PaletteState.commandHeld` from `.flagsChanged` and clears it in `resignKey` — not in
`prepare`, which a re-show that preserves state skips entirely. The flag flips **400 ms after** the
press, not on it: every ⌘ chord in the palette starts as a ⌘ press, so revealing on the down edge
flashed the numbering under ⌘↵ and ⌘K. `noteCommandHeld` schedules the reveal and any release
cancels it. **The row observes that flag itself**: reading it any higher would rebuild the whole
palette on every ⌘ press, where a row-level read re-runs only the rows the `LazyVStack` has realized.

`load` reads every pinned row plus the newest 1000 unpinned ones as two indexed branches over a
partial index on `pinned_at` (`Tests/clipboard-test.swift` covers the shape). The single
`pinned_at IS NOT NULL OR rowid >= ?` form reads better but cannot be driven from an index while
holding row order, so it scans the whole table — ~12ms against ~1ms at 200k rows, on the main actor
at launch.

## Referenced files

A file copied in Finder is recorded as a reference, never as a copy: Tinycast writes nothing to
disk for it, and the row's path points at the original wherever it lies. That is the whole reason
`imagePath` stays nil for a `.file` row — `owns()` is the one ownership rule, and a path it never
sees can never be deleted by `deleteBlob` or a retention cut. `clipboard-test`'s
`referencedFilesOutliveTheirRows` is the case that pins it, across `remove`, a retention cut and
Clear History alike.

**Pasting writes two flavours.** `public.file-url` so Finder, Mail and anything file-taking receive
the *file*, and `.string` carrying the **path** — deliberately not Finder's own choice of the name,
because a text field or Terminal almost always wants a path, a name is recoverable from a path and
a path is not recoverable from a name. "A name arrived where a file was meant" is the bug being
fixed, so it must not be reintroduced on the way out.

**A vanished file is reported, never silently swallowed and never auto-deleted.** `Paster.write`
returns false, the coordinator raises a HUD, and the row survives — history is a record of what
happened, and the recorded path is still the answer to "where was it?". The preview says so in
place, and the Path row keeps showing where the file used to be.

`FilePreviewThumbnailer` is the row tile and the preview still. `QLThumbnailGenerator` is the only
thing that renders a *content* thumbnail for any type — a video's poster frame, a PDF's first page
— and with `representationTypes: .all` it falls back to the type icon itself, so every file paints
something through one path. It copies `ImageThumbnail`'s shape exactly: two byte-bounded caches
split at 128px, cost measured as the real bitmap footprint, and `purgePreviews()` called from
`PaletteWindowController.hide()` beside the other two.

**The player's teardown is the part with a lifetime to get wrong.** `orderOut` leaves the SwiftUI
tree mounted, so `onDisappear` never fires on hide — which is exactly why `hide()` already has to
purge caches by hand. `PaletteState.isVisible` is therefore the second half of the player's
`.task(id:)` key, alongside the URL, so one mechanism covers both teardown triggers with no
`onChange` racing it. Teardown calls `replaceCurrentItem(with: nil)` and not merely `pause()`: a
paused `AVPlayer` still holds its asset reader and decoder open, which is how a 100 MB budget goes.
Nothing ever autoplays — arrow-keying a list of twenty videos must not start twenty decodes. The
player view is `KeyboardFocusRefusing`, so clicking its transport leaves the caret in the search
field; see [palette.md](palette.md#the-keyboard-belongs-to-the-search-field).

**`clipboardMediaHeight` is a cap, not a height.** As a fixed `frame(height:)` the player asked for
260 pt whatever the pane had: with the Information block's 175 pt beneath it the column wanted 435 pt
of a 359 pt content area, and the overflow pushed the bottom bar out and the panel taller. Every other
preview kind already shrinks — an image scales to fit, text scrolls — so the player does too, and only
its maximum is a token.

**A backup carries the path, never the bytes.** `BackupClipboardItem.file` exports `text` and no
blob, a file already gone at export time is counted missing, and a restore drops a row whose path
does not exist on this Mac.
Carrying file bytes would make a backup unbounded and defeat the point of referencing in place.

## Dragging out

Every row is a drag source, so reaching another app costs one gesture instead of Reveal in Finder and
a second drag. The press and the session belong to the list's one `listPressCatcher` in
`DesignSystem/Interaction/RowClick.swift`, which resolves the row under the pointer from the frames
`reportRowFrame` publishes, shared with the launcher's
[application rows](launcher.md#dragging-an-application-out); `ClipDrag.swift` is only
what a clip hands over. `ClipboardItem.dragPayload` says in what flavour: the file URL
for an image or a referenced file, a URL and its text for a link, plain text for the rest. It is
derived and never persisted, like `textForm` beside it, and `textForm` stays the one answer to
whether an entry is a link, so the drag and the type filter cannot disagree.
`LinkDestination.detect` builds the URL rather than a second parser.

**Copy, always. That is why the drag is AppKit and not `onDrag`.** `imagesDir` lives in Application
Support, on the boot volume, which is the same volume as almost every drop target. A file-URL drag
there defaults to a move, and a move carries the blob out of the history and strands its row. Only
an `NSDraggingSource` can answer `sourceOperationMaskFor`, and `RowPressView` answers `.copy` for
every context. SwiftUI's `onDrag` takes an `NSItemProvider` and nothing else. A `.file` row is
copy-only for the reverse reason: the path is the user's own file, and Tinycast must not move it.

**It claims mouse-down, like `WindowDragHandle` does, because the hosting view eats the click
first.** The overlay owns the whole press: select on the way down, activate on a double click, and
start the session once the pointer passes 4pt of slop. A press that stays inside the slop was a
click, which is why the press takes `select` and `activate` instead of sitting beside a tap gesture
that would never fire. A right click opens the row's Actions menu through the same catcher, and a
point on no row, such as a section header, is declined in `hitTest` and falls through.

**The payload resolves on mouse-down, not on every row render.**
`ClipboardCoordinator.dragPayload` stats the file first, so a vanished one raises the HUD rather
than handing another app a dead path, the same answer Reveal and Open give. That is one stat per
drag instead of one per row per frame.

**Previews are drawn, never snapshotted.** SwiftUI renders into layers, so `cacheDisplay` on the row
returns a transparent bitmap and the drag carries nothing the eye can follow. A file uses the row
tile, `cached` only and never `load`, because a decode on mouse-down stalls the frame the drag
begins on. A link or a copy gets a drawn text tile. The dragging frame is sized to that image and
centred on the cursor, since the row's own shape would stretch a thumbnail.

**A landed drop hides the palette**, the ending a paste has, through `PaletteCoordinator.dragLanded()`
— the one ending every draggable row shares. A cancelled
drag leaves it up and animates back to the row it came from, so a drag that achieved nothing says
so. The session outliving the panel is safe for the reason the player teardown above is delicate:
`orderOut` leaves the SwiftUI tree mounted, and the pasteboard holds the payload from the moment the
session begins.

## Paste Sequentially

A command, so it is bound in Settings ▸ Clipboard like any other. Each press pastes the next older
entry — text, image or file — into `PaletteCoordinator.targetApp` through `Paster.pasteContents` with `.inPlace`.
⌘V goes to that app's pid, and nothing is activated or promoted. An image or file gone from disk
writes nothing, so the same press moves on to the next entry.

**A press drains the poller before it writes**, through `prepareForTinycastPasteboardMutation`. A
copy made inside the 0.5s poll interval would otherwise be overwritten unrecorded, and the walk
would start one entry too old.

**What keeps a walk going is the pasteboard count its own write left.** Any other count means the
user copied since, and a pause of `PasteSequence.idleTimeout` (60s) since the last paste does the
same; either starts the walk over from the newest entry. Past the oldest entry a press shows
**Nothing left to paste** rather than wrapping. The pasteboard keeps the last entry pasted, as after
any other Tinycast paste.

A blocked delivery leaves the entry on the clipboard and retries the same position on the next
press if the clipboard is unchanged. A posted keystroke cannot confirm insertion in the target app.

**A press within `PasteSequence.settleInterval` (0.25s) of the last paste is dropped, not queued.**
The command writes the pasteboard and waits 50 ms before sending ⌘V. The target reads the
pasteboard only when it handles that ⌘V. A press inside that gap would swap the pasteboard first:
one entry pasted twice, another skipped. A queue would replay a held shortcut as a burst.
