// Standalone test for the clipboard store, compiling the real source rather than a copy.
import Foundation
import SQLite3

@main
@MainActor
struct ClipboardTests {
    static var failures = 0
    static var passes = 0

    static func main() async throws {
        pinOrder()
        unpinRejoinsAsNewest()
        pasteLeavesPinsAlone()
        staleItemsFollowTheLiveRow()
        pinsSurvivePruningAndTheWindow()
        importedClipsExpireOutOfOrder()
        pinsLeadFilteredSearches()
        pinnedSlotResolutionUsesVisiblePins()
        landingSkipsThePins()
        textFormClassification()
        colorParsing()
        colorFormatting()
        colorSpaceConversions()
        colorFormatsRoundTrip()
        typeFilterSplitsTheHistory()
        typeFilterJoinsTheSearchMemo()
        persistence()
        exportSeesPastTheMemoryWindow()
        importedImagesArriveOnce()
        aRestoreReusesOnlyMatchingFiles()
        multiFileCopyMakesOneRowEach()
        batchTrimming()
        aFailedOpenKeepsTheHistory()
        aDamagedDatabaseIsSetAside()
        aRefusedWriteChangesNothing()
        aFailedImportLeavesNothingBehind()
        try await imageLifetimes()
        try textEdits()
        repeatedTextLeadsAgain()
        try richContentFollowsItsClip()
        try await repeatedImagesShareOneFile()
        try await theByteCapEvictsTheOldest()
        try await aRestoreNeverEvictsNewerCopies()
        unpinningMeetsTheCap()
        await sessionOnlyImagesLeaveNoFile()
        referencedFilesOutliveTheirRows()
        filePathsAreNeverATextForm()
        fileEntriesAreFoundByNameAndFolder()
        fileKindClassification()
        importedFilesArriveOncePerPath()
        defaultActionChords()
        plainTextSkipsTheFile()
        offersTextExtraction()

        print("\(passes)/\(passes + failures) passed")
        if failures > 0 { exit(1) }
    }

    // MARK: - Cases

    /// Pins stack in pin order, oldest pin first, regardless of how old the entries are.
    static func pinOrder() {
        withStore { store, _ in
            store.addText("oldest", sourceBundleID: nil)
            store.addText("middle", sourceBundleID: nil)
            store.addText("newest", sourceBundleID: nil)

            store.togglePinned(item(store, "oldest"))
            expect(texts(store) == ["oldest", "newest", "middle"], "first pin leads the list")

            store.togglePinned(item(store, "middle"))
            expect(
                texts(store) == ["oldest", "middle", "newest"],
                "second pin joins below the first, and does not sort by recency")

            store.togglePinned(item(store, "newest"))
            expect(
                texts(store) == ["oldest", "middle", "newest"],
                "pins hold pin order, not the recency order they had in the history")
        }
    }

    /// Unpinning drops the row in as today's newest entry rather than back where it came from.
    static func unpinRejoinsAsNewest() {
        withStore { store, _ in
            store.addText("a", sourceBundleID: nil)
            store.addText("b", sourceBundleID: nil)
            store.addText("c", sourceBundleID: nil)
            let before = item(store, "a").createdAt

            store.togglePinned(item(store, "a"))
            store.togglePinned(item(store, "a"))

            expect(texts(store) == ["a", "c", "b"], "unpinned row leads the history")
            expect(!item(store, "a").isPinned, "pin stamp cleared")
            expect(item(store, "a").createdAt > before, "unpin re-recencies the row")
        }
    }

    /// Pasting a pinned entry must not reshuffle the Pinned section.
    static func pasteLeavesPinsAlone() {
        withStore { store, _ in
            store.addText("one", sourceBundleID: nil)
            store.addText("two", sourceBundleID: nil)
            store.togglePinned(item(store, "one"))
            store.togglePinned(item(store, "two"))
            let stamp = item(store, "one").createdAt

            store.promote(item(store, "one"))

            expect(texts(store) == ["one", "two"], "promote leaves a pinned row in place")
            expect(item(store, "one").createdAt == stamp, "promote does not rewrite a pinned row")

            store.addText("three", sourceBundleID: nil)
            store.addText("four", sourceBundleID: nil)
            store.promote(item(store, "three"))
            expect(
                texts(store) == ["one", "two", "three", "four"],
                "an unpinned row still promotes to the head of the history")
        }
    }

    /// An open menu acts on the copy it was built with, whatever became of the clip since.
    static func staleItemsFollowTheLiveRow() {
        withStore { store, dir in
            for text in ["deleted", "draft", "newest"] { store.addText(text, sourceBundleID: nil) }
            let (deleted, draft) = (item(store, "deleted"), item(store, "draft"))
            var messages: [String] = []
            store.onPersistenceFailure = { messages.append($0) }

            store.remove(deleted)
            store.promote(deleted)
            store.togglePinned(deleted)
            store.togglePinned(deleted.with(pinnedAt: Date()))
            expect(texts(store) == ["newest", "draft"], "no stale action brings a deleted clip back")
            expect(messages.isEmpty, "nor calls its absence a failure")

            store.togglePinned(draft)
            store.promote(draft)
            expect(item(store, "draft").isPinned, "pasting a clip just pinned leaves it pinned")
            _ = try? store.updateText("final", of: draft)
            store.togglePinned(draft.with(pinnedAt: Date()))
            expect(texts(store) == ["final", "newest"], "and unpinning one just edited keeps the edit")

            let reopened = ClipboardStore(directory: dir)
            reopened.load()
            expect(reopened.items.map(\.id) == store.items.map(\.id), "SQLite agrees")
        }
    }

    /// Retention sweeps everything around a pin but never the pin itself.
    static func pinsSurvivePruningAndTheWindow() {
        withStore { store, dir in
            // Older than the case's 1-day retention, inside the default the import prunes against.
            let old = Date().addingTimeInterval(-2 * 86_400)
            _ = store.importEntries([
                entry("ancient-pinned", at: old),
                entry("ancient-loose", at: old.addingTimeInterval(1)),
                entry("fresh", at: Date())
            ])
            store.togglePinned(item(store, "ancient-pinned"))

            store.maxAge = 86_400
            store.enforceLimits()
            expect(
                Set(texts(store)) == ["ancient-pinned", "fresh"],
                "pruning skips pinned rows and takes the rest")

            // Reopen: the pin must come back even though it is far outside the retention window.
            let reopened = ClipboardStore(directory: dir)
            reopened.maxAge = 86_400
            reopened.load()
            expect(
                Set(texts(reopened)) == ["ancient-pinned", "fresh"],
                "a pin outlives retention across a relaunch")
        }
    }

    /// A restore gives old clips the newest rowids, so they expire from the front of the list.
    static func importedClipsExpireOutOfOrder() {
        withStore { store, _ in
            store.maxAge = 86_400
            store.addText("recent", sourceBundleID: nil)
            store.importEntries([entry("expired", at: Date().addingTimeInterval(-2 * 86_400))])
            expect(count("items", in: store) == 1, "the expired row leaves the table")
            expect(texts(store) == ["recent"], "and the list with it")
        }
    }

    /// A pin must lead a filtered search even when the FTS statement's LIMIT cannot reach it.
    static func pinsLeadFilteredSearches() {
        withStore { store, _ in
            var seed: [ClipboardItem] = []
            let base = Date().addingTimeInterval(-10_000)
            // The pinned hit is the oldest of 260 matches; the FTS statement stops at 200.
            seed.append(entry("needle in the haystack", at: base))
            for i in 1...259 {
                seed.append(entry("haystack filler \(i)", at: base.addingTimeInterval(Double(i))))
            }
            _ = store.importEntries(seed)
            store.togglePinned(item(store, "needle in the haystack"))

            let results = store.search("haystack", filter: .all)
            expect(results.count > 200, "FTS results plus the pinned block")
            expect(
                results.first?.text == "needle in the haystack",
                "the pinned match leads the filtered results")
            expect(
                results.filter(\.isPinned).count == 1, "the pinned row is not duplicated")

            // Below the trigram threshold: the fallback path.
            let short = store.search("ne", filter: .all)
            expect(
                short.first?.text == "needle in the haystack",
                "the pinned match leads the fallback search too")
        }
    }

    /// Slot picks are taken from the visible pinned block after query/filter, not from all pins.
    static func pinnedSlotResolutionUsesVisiblePins() {
        withStore { store, _ in
            store.addText("alpha one", sourceBundleID: nil)
            store.addText("beta two", sourceBundleID: nil)
            store.addText("beta three", sourceBundleID: nil)
            store.addText("plain text", sourceBundleID: nil)

            store.togglePinned(item(store, "alpha one"))
            store.togglePinned(item(store, "beta two"))
            store.togglePinned(item(store, "beta three"))

            expect(
                store.pinnedItem(at: 0, in: "", filter: .all)?.text == "alpha one",
                "slot 1 maps to the first pinned row")
            expect(
                store.pinnedItem(at: 2, in: "", filter: .all)?.text == "beta three",
                "slot 3 maps to the third pinned row")
            expect(
                store.pinnedItem(at: 3, in: "", filter: .all) == nil,
                "missing pinned slot returns nil")

            expect(
                store.pinnedItem(at: 0, in: "beta", filter: .all)?.text == "beta two",
                "query narrows the pinned block before slot mapping")
            expect(
                store.pinnedItem(at: 1, in: "beta", filter: .all)?.text == "beta three",
                "slot mapping follows visible pinned order under query")
            expect(
                store.pinnedItem(at: 2, in: "beta", filter: .all) == nil,
                "query can remove pinned slots from reach")

            expect(
                store.pinnedItem(at: 0, in: "", filter: .link) == nil,
                "filter applies before pinned slot mapping")
        }
    }

    /// A reset passes the pins for the newest clip; a typed query lands on its first match.
    static func landingSkipsThePins() {
        withStore { store, _ in
            store.addText("alpha one", sourceBundleID: nil)
            store.addText("beta two", sourceBundleID: nil)
            store.addText("https://example.com", sourceBundleID: nil)
            store.addText("beta three", sourceBundleID: nil)
            expect(
                store.landingIndex(in: "", filter: .all) == 0, "no pins: the newest clip is row 0")

            store.togglePinned(item(store, "alpha one"))
            store.togglePinned(item(store, "beta two"))
            let landing = store.landingIndex(in: "", filter: .all)
            expect(landing == 2, "nothing typed: the landing passes both pins")
            expect(
                store.search("", filter: .all)[landing].text == "beta three",
                "and lands on the most recent copy")
            expect(store.landingIndex(in: "  ", filter: .all) == 2, "a blank query is no query")
            expect(
                store.landingIndex(in: "beta", filter: .all) == 0,
                "a typed query lands on its first match, even a pinned one")
            expect(
                store.landingIndex(in: "", filter: .text) == 2,
                "a filter still passes the pins it shows")
            expect(
                store.landingIndex(in: "", filter: .link) == 0,
                "and lands on its first row when it shows none")

            store.togglePinned(item(store, "https://example.com"))
            store.togglePinned(item(store, "beta three"))
            expect(
                store.landingIndex(in: "", filter: .all) == 0,
                "an all-pinned list has no clip to pass to, so it stays on row 0")
        }
    }

    /// The link/address classifier, including the filenames that must not read as links.
    static func textFormClassification() {
        let links = [
            "https://apple.com", "http://apple.com/path?q=1", "apple.com", "apple.com/store",
            "www.Apple.com", "vscode://file/tmp/x", "docs.google.com", "bit.ly/abc"
        ]
        for text in links {
            expect(form(text) == .link, "\(text) is a link")
        }

        let addresses = ["hi@apple.com", "mailto:hi@apple.com", "first.last@mail.example.co.uk"]
        for text in addresses {
            expect(form(text) == .email, "\(text) is an address")
        }

        let plain = [
            // Extensions that collide with a real TLD are the whole reason for the TLD set.
            "report.pdf", "index.html", "App.swift", "data.json", "Safari.app", "image.png",
            "hello world", "visit apple.com today", "3.14", "", "   ", "no-dot-at-all",
            "two@at@signs.com", "@apple.com", "hi@localhost", "line one\nline two"
        ]
        for text in plain {
            expect(form(text) == .plain, "\(String(text.prefix(20))) is plain text")
        }

        // A colour is its own form, and beats the prose branch even when written with spaces.
        for text in ["#FF5733", "#0f0", "rgb(255, 87, 51)", "hsl(11, 100%, 60%)"] {
            expect(form(text) == .color, "\(text) is a colour")
        }

        // Past the scan cap, so a multi-MB copy is never walked looking for a scheme.
        expect(
            form("https://apple.com/" + String(repeating: "a", count: 4096)) == .plain,
            "an over-long token is plain by definition")

        expect(
            ClipboardItem(imagePath: "/tmp/x.png", sourceBundleID: nil).textForm == nil,
            "an image has no text form")
    }

    /// Every notation the parser accepts, and the near-misses it must reject.
    static func colorParsing() {
        let cases: [(String, ColorValue)] = [
            ("#FF5733", ColorValue(red: 1, green: 87 / 255, blue: 51 / 255)),
            // Shorthand doubles each digit rather than padding it with a zero.
            ("#0f0", ColorValue(red: 0, green: 1, blue: 0)),
            ("#0f08", ColorValue(red: 0, green: 1, blue: 0, alpha: 136 / 255)),
            ("rgb(255, 87, 51)", ColorValue(red: 1, green: 87 / 255, blue: 51 / 255)),
            ("rgb(0 255 0 / 0.5)", ColorValue(red: 0, green: 1, blue: 0, alpha: 0.5)),
            ("rgba(255,87,51,0.5)", ColorValue(red: 1, green: 87 / 255, blue: 51 / 255, alpha: 0.5)),
            ("hsl(120, 100%, 50%)", ColorValue(red: 0, green: 1, blue: 0)),
            ("hsl(10.6deg 100% 60%)", ColorValue(red: 1, green: 87 / 255, blue: 51 / 255)),
            // The notation a colour picker hands an extension, and its percentage chroma.
            ("oklch(62.7955% 0.257683 29.2338)", ColorValue(red: 1, green: 0, blue: 0)),
            ("oklch(0.627955 64.42% 29.2338deg / 0.5)", ColorValue(red: 1, green: 0, blue: 0, alpha: 0.5))
        ]
        for (text, expected) in cases {
            guard let parsed = ColorValue.parse(text) else {
                expect(false, "\(text) parses")
                continue
            }
            expect(near(parsed, expected), "\(text) resolves to its components")
        }

        // The byte-level reject runs before any trimming, so its shapes are pinned here too.
        for text in ["#FF5733 and more", "rgb(255, 87, 51) plus", "(255, 87, 51)", "#", "rgb"] {
            expect(ColorValue.parse(text) == nil, "\(text) is not a colour")
        }

        // A hex-shaped word and a malformed digit count must never read as a colour.
        let rejected = [
            "#GGGGGG", "#12345", "#", "report.pdf", "rgb(1, 2)", "rgb(1, 2, 3", "hsl(1, 2, 3, 4, 5)",
            "cmyk(0, 1, 1, 0)", "255, 87, 51", "#" + String(repeating: "f", count: 96),
            // Non-finite literals parse as Doubles, and every notation ends in an `Int(_:)`.
            "rgb(nan, 0, 0)", "hsl(inf, 100%, 50%)", "rgb(1e400, 0, 0)", "rgba(0, 0, 0, nan)",
            // CSS writes an HSL channel as a percentage; `100` would otherwise clamp to white.
            "hsl(120, 100, 50)", "hsl(120 100 50)", "hsla(120, 100, 50, 1)",
            // An argument list is counted, so a hole in it is malformed rather than dropped.
            "rgb(255,,87,51)", "rgb(255,87,51,)", "rgb(255, 87)", "rgb()", "rgb(1,2,3,4,5)",
            // The spellings never mix, so a comma body may not also carry a slash.
            "rgb(1/2, 3, 4)", "rgb(255, 87, 51 / 0.5)", "rgb(0 255 0 / 0.5 / 1)", "rgb(/0.5)",
            // Each side of the slash is counted: flattening reads an alpha as a blue channel.
            "rgb(0 255 / 0.5)", "hsl(120 100% / 50%)", "rgb(0 / 255 0)", "rgb(0 255 0 0)",
            // `Double` reads Swift literals CSS never writes, and `isHexDigit` reads fullwidth.
            "rgb(0x10, 0, 0)", "rgb(1e2, 0, 0)", "rgb(+255, 0, 0)", "#\u{ff46}\u{ff46}\u{ff46}"
        ]
        for text in rejected {
            expect(ColorValue.parse(text) == nil, "\(String(text.prefix(20))) is not a colour")
        }

        // `rgba()` is an alias of `rgb()` under CSS Color 4, so alpha is optional in both.
        for text in [
            "rgba(255, 87, 51)", "rgb(255, 87, 51, 0.5)", "hsla(120, 100%, 50%)",
            "hsl(120, 100%, 50%, 0.5)", "hsl(120, 100%, 50%, 50%)", "rgb(0 255 0)",
            // CSS treats every whitespace alike, and a copied declaration spans lines.
            "rgb(255,\n87,\n51)", "rgb(0\n255\n0)"
        ] {
            expect(ColorValue.parse(text) != nil, "\(String(text.prefix(20))) is a colour")
        }

        // Rounding leaves a chroma of ~1e-16 at a lightness of 1, whose saturation divisor is 0.
        guard let almostWhite = ColorValue.parse("rgb(100%, 100%, 99.99999999999999%)") else {
            expect(false, "an almost-white colour parses")
            return
        }
        expect(
            ColorFormat.offered(for: almostWhite).allSatisfy { !$0.string(for: almostWhite).isEmpty },
            "every notation of an almost-white colour states a value rather than trapping")
        expect(
            almostWhite.hsl.saturation.isFinite, "a zero-span lightness reports no saturation")

        // Four-digit shorthand doubles its alpha digit like the three-digit form doubles the rest.
        expect(
            ColorValue.parse("#0f0f").map { ColorFormat.hexWithAlpha.string(for: $0) }
                == "#00FF00FF",
            "#0f0f is opaque green")
        expect(
            ColorValue.parse("#000000FF")?.hasAlpha == false,
            "an alpha that rounds back to opaque is opaque, so no alpha row is offered")

        // The two directions of the HSL conversion must agree, or a copied value drifts.
        let round = ColorValue(red: 0.2, green: 0.6, blue: 0.9)
        let hsl = round.hsl
        expect(
            near(
                ColorValue(hue: hsl.hue, saturation: hsl.saturation, lightness: hsl.lightness),
                round),
            "HSL round-trips back to the same sRGB components")
    }

    /// What each notation reads as, and which of them an opaque colour is offered.
    static func colorFormatting() {
        guard let color = ColorValue.parse("#FF5733") else {
            expect(false, "the fixture parses")
            return
        }
        expect(ColorFormat.hex.string(for: color) == "#FF5733", "hex is uppercase")
        expect(
            ColorFormat.rgba.string(for: color) == "rgba(255, 87, 51, 1)", "rgba states channels")
        // One decimal, since whole degrees cost up to 5/255 on the way back.
        expect(
            ColorFormat.hsl.string(for: color) == "hsl(10.6deg, 100%, 60%)",
            "hsl keeps the precision that survives a round trip")
        // An exact channel drops its trailing zeros rather than reading `0.210`.
        expect(
            ColorFormat.oklch.string(for: color) == "oklch(68% 0.21 33.7deg)",
            "oklch states three decimals of chroma")
        expect(
            !ColorFormat.offered(for: color).contains(.hslWithAlpha),
            "an opaque colour is offered no alpha-bearing duplicate")

        guard let translucent = ColorValue.parse("rgba(255, 87, 51, 0.5)") else {
            expect(false, "the translucent fixture parses")
            return
        }
        expect(
            ColorFormat.offered(for: translucent) == ColorFormat.allCases,
            "a colour with alpha is offered every notation")
        expect(
            ColorFormat.hexWithAlpha.string(for: translucent) == "#FF573380",
            "alpha is the fourth hex channel")
        expect(
            ColorFormat.primary(for: translucent) == .hexWithAlpha,
            "the notation ↵ copies keeps a translucent colour whole")
        expect(ColorFormat.primary(for: color) == .hex, "an opaque colour copies as plain hex")
    }

    /// The CSS Color 4 spaces, against values a neutral and a known colour must produce.
    static func colorSpaceConversions() {
        guard let grey = ColorValue.parse("#DDDDDD"), let orange = ColorValue.parse("#FF5733")
        else {
            expect(false, "the fixtures parse")
            return
        }
        // A neutral has no hue, and `atan2` over two rounding errors would still name one.
        expect(ColorFormat.oklch.string(for: grey) == "oklch(89.8% 0 0deg)", "nor an Oklch hue")
        // Oklab's axes run to about ±0.4, so a tenth would state most colours as zero.
        expect(
            ColorFormat.oklch.string(for: orange) == "oklch(68% 0.21 33.7deg)", "and Oklch with it")

        // The CSS4 spellings carry alpha behind a slash, and say nothing when there is none.
        guard let translucent = ColorValue.parse("rgba(0, 255, 0, 0.5)") else {
            expect(false, "the translucent fixture parses")
            return
        }
        expect(
            ColorFormat.oklch.string(for: translucent) == "oklch(86.6% 0.295 142.5deg / 0.5)",
            "a slash carries alpha")
        expect(
            ColorFormat.oklch.string(for: orange) == "oklch(68% 0.21 33.7deg)",
            "and an opaque colour states none")
        expect(
            ColorFormat.offered(for: orange).count == ColorFormat.allCases.count - 2,
            "only the two alpha-named spellings are dropped from an opaque colour")
    }

    /// Every offered notation must re-parse to its own colour: one sweep for loss and lost alpha.
    static func colorFormatsRoundTrip() {
        var checked = 0
        for red in stride(from: 0, through: 255, by: 17) {
            for green in stride(from: 0, through: 255, by: 29) {
                for blue in stride(from: 0, through: 255, by: 43) {
                    for alpha in [255, 128] {
                        let color = ColorValue(
                            red: Double(red) / 255, green: Double(green) / 255,
                            blue: Double(blue) / 255, alpha: Double(alpha) / 255)
                        for format in ColorFormat.offered(for: color) {
                            // `oklch()` re-parses, but states too few digits to land on a channel.
                            guard format != .oklch else { continue }
                            let text = format.string(for: color)
                            guard let back = ColorValue.parse(text) else {
                                expect(false, "\(text) re-parses")
                                return
                            }
                            // An alpha-free notation is an opaque spelling by design.
                            guard near(back, color, matchingAlpha: back.hasAlpha == color.hasAlpha)
                            else {
                                expect(false, "\(text) states the colour it came from")
                                return
                            }
                            checked += 1
                        }
                    }
                }
            }
        }
        expect(checked > 500, "the sweep actually covered the notations")
    }

    /// 8-bit channels are what every notation states, so agreement to a channel is agreement.
    static func near(_ lhs: ColorValue, _ rhs: ColorValue, matchingAlpha: Bool = true) -> Bool {
        var channels = [(lhs.red, rhs.red), (lhs.green, rhs.green), (lhs.blue, rhs.blue)]
        if matchingAlpha { channels.append((lhs.alpha, rhs.alpha)) }
        return channels.allSatisfy { abs($0 - $1) < 1.0 / 255 }
    }

    /// Each filter returns only its own kind, and a pin still leads the block.
    static func typeFilterSplitsTheHistory() {
        withStore { store, _ in
            store.addText("just some prose", sourceBundleID: nil)
            store.addText("https://apple.com", sourceBundleID: nil)
            store.addText("hi@apple.com", sourceBundleID: nil)
            store.addText("second.link.dev", sourceBundleID: nil)
            store.addText("#FF5733", sourceBundleID: nil)
            store.addText("rgb(0 255 0 / 0.5)", sourceBundleID: nil)

            expect(texts(store).count == 6, "every entry under All Types")
            expect(texts(store, filter: .text) == ["just some prose"], "text excludes links")
            expect(
                texts(store, filter: .color) == ["rgb(0 255 0 / 0.5)", "#FF5733"],
                "a colour is its own type, in whichever notation it was written")
            expect(
                texts(store, filter: .link) == ["second.link.dev", "https://apple.com"],
                "links stay newest-first")
            expect(texts(store, filter: .email) == ["hi@apple.com"], "addresses on their own")
            expect(texts(store, filter: .image).isEmpty, "no images were captured")

            store.togglePinned(item(store, "https://apple.com"))
            expect(
                texts(store, filter: .link) == ["https://apple.com", "second.link.dev"],
                "a pinned link leads its filtered block")
        }
    }

    /// The memo keys on the filter too: same query, new filter, different rows.
    static func typeFilterJoinsTheSearchMemo() {
        withStore { store, _ in
            store.addText("shared token prose", sourceBundleID: nil)
            store.addText("shared-token.com", sourceBundleID: nil)

            expect(store.search("shared", filter: .all).count == 2, "both match the query")
            expect(
                store.search("shared", filter: .link).map(\.text) == ["shared-token.com"],
                "the same query under a link filter is not served from the wider memo")
            expect(
                store.search("shared", filter: .text).map(\.text) == ["shared token prose"],
                "and switching filters again re-runs rather than reusing")
            expect(store.search("shared", filter: .all).count == 2, "back to both")
        }
    }

    /// Pin stamps and their order survive a reopen.
    static func persistence() {
        withStore { store, dir in
            store.addText("first", sourceBundleID: nil)
            store.addText("second", sourceBundleID: nil)
            store.addText("third", sourceBundleID: nil)
            store.togglePinned(item(store, "third"))
            store.togglePinned(item(store, "first"))

            let reopened = ClipboardStore(directory: dir)
            reopened.load()
            expect(
                texts(reopened) == ["third", "first", "second"],
                "pin order is restored from disk, not recomputed from recency")

            reopened.togglePinned(item(reopened, "third"))
            expect(texts(reopened) == ["first", "third", "second"], "unpin after a reload")

            reopened.clearAll()
            expect(texts(reopened) == ["first"], "Clear History spares the pin")

            let afterClear = ClipboardStore(directory: dir)
            afterClear.load()
            expect(texts(afterClear) == ["first"], "and the unpinned rows are gone from disk")
        }
    }

    /// A backup reads the whole table, not `items` — which stops at the memory window.
    static func exportSeesPastTheMemoryWindow() {
        withStore { store, _ in
            let total = 1_200
            store.importEntries(
                (0..<total).map {
                    ClipboardItem(
                        id: UUID(), kind: .text, text: "entry \($0)", imagePath: nil,
                        createdAt: Date().addingTimeInterval(TimeInterval($0 - total)),
                        sourceBundleID: nil)
                })
            expect(store.items.count < total, "the resident window holds back some of the history")

            var streamed = 0
            var seen = Set<String>()
            ClipboardArchive.forEachItem(inDatabaseAt: store.dbURL) { item in
                streamed += 1
                if let text = item.text { seen.insert(text) }
            }
            expect(streamed == total, "the export streams every row, not just the window")
            expect(seen.count == total, "every row arrives exactly once")
        }
    }

    /// Importing one backup twice must not leave a second copy of every image.
    static func importedImagesArriveOnce() {
        withStore { store, dir in
            let staging = dir.appendingPathComponent("staged", isDirectory: true)
            try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            let blob = staging.appendingPathComponent("blob.png")
            let staged = ClipboardItem(imagePath: blob.path, sourceBundleID: nil)

            for pass in 1...2 {
                try? Data("png".utf8).write(to: blob)
                let inserted = ClipboardArchive.importItems(
                    inDatabaseAt: store.dbURL, adoptingImagesInto: store.imagesDir, [staged])
                expect(inserted == (pass == 1 ? 1 : 0), "pass \(pass) inserts \(2 - pass) row(s)")
            }
            store.load()
            expect(store.items.count == 1, "the second import adds no row")
            let images =
                (try? FileManager.default.contentsOfDirectory(atPath: store.imagesDir.path)) ?? []
            expect(images == ["blob.png"], "and no second copy of the blob")
        }
    }

    /// A file already under a restored image's name is reused only when it holds that image.
    static func aRestoreReusesOnlyMatchingFiles() {
        withStore { store, dir in
            let staging = dir.appendingPathComponent("staged", isDirectory: true)
            try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            @MainActor func restore(_ name: String, contents: String? = nil) -> Int {
                let blob = staging.appendingPathComponent(name)
                try? Data((contents ?? "staged \(name)").utf8).write(to: blob)
                chmod(blob.path, 0o644)
                let inserted = ClipboardArchive.importItems(
                    inDatabaseAt: store.dbURL, adoptingImagesInto: store.imagesDir,
                    [ClipboardItem(imagePath: blob.path, sourceBundleID: nil)])
                store.load()
                return inserted
            }
            func bytes(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
            @MainActor func files() -> Int {
                (try? FileManager.default.contentsOfDirectory(atPath: store.imagesDir.path))?.count ?? -1
            }

            let same = store.imagesDir.appendingPathComponent("same.png")
            try? Data("staged same.png".utf8).write(to: same)
            expect(restore("same.png") == 1 && files() == 1, "a matching file is reused")
            expect(store.items.first?.imagePath == same.path, "under its own name")

            expect(restore("same.png", contents: "different") == 1, "another image can share a backup name")
            let other = store.items.first.flatMap(store.imageURL)
            expect(other.flatMap(bytes) == "different", "the other image is accessible")
            expect(bytes(same) == "staged same.png", "the original is intact")
            expect(restore("same.png", contents: "different") == 0, "a repeated restore adds neither again")

            let outside = dir.appendingPathComponent("outside.png")
            try? Data("staged link.png".utf8).write(to: outside)
            let link = store.imagesDir.appendingPathComponent("link.png")
            try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            for (name, left) in [("stale.png", "stale"), ("empty.png", ""), ("link.png", "staged link.png")] {
                let taken = store.imagesDir.appendingPathComponent(name)
                if name != "link.png" { try? Data(left.utf8).write(to: taken) }
                let before = files()
                expect(restore(name) == 1 && files() == before + 1, "\(name): the image gets its own file")
                let restored = store.items.first.flatMap(store.imageURL) ?? taken
                expect(restored != taken && bytes(restored) == "staged \(name)", "\(name): holding the backup's")
                expect(store.items.first.map(store.ownsImage) == true, "\(name): which is ours to delete")
                let mode = try? FileManager.default.attributesOfItem(atPath: restored.path)[.posixPermissions]
                expect(mode as? Int == 0o600, "\(name): and only its owner can read")
                expect(bytes(taken) == left, "\(name): while the file in the way is left alone")
                expect(restore(name) == 0 && files() == before + 1, "\(name): a second restore adds nothing")
            }
            let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)
            expect(target == outside.path, "a link is neither followed nor replaced")

            try? FileManager.default.removeItem(at: same)
            expect(restore("same.png") == 0 && bytes(same) == "staged same.png", "a lost file comes back")
        }
    }

    /// One row per file, and the first file copied leads the history.
    static func multiFileCopyMakesOneRowEach() {
        withStore { store, _ in
            store.addFiles(["/tmp/a.png", "/tmp/b.mov", "/tmp/c.pdf"], sourceBundleID: nil)
            expect(store.items.count == 3, "three files make three rows")
            expect(
                store.items.map(\.filePath) == ["/tmp/c.pdf", "/tmp/b.mov", "/tmp/a.png"],
                "and the reader inserts them newest-last")
            store.addFiles(["/tmp/c.pdf"], sourceBundleID: nil)
            expect(store.items.count == 3, "re-copying the leading file adds no row")

            var publications = 0
            store.onItemsChanged = { publications += 1 }
            store.addFiles((0..<32).map { "/tmp/batch-\($0)" }, sourceBundleID: nil)
            expect(publications == 1, "a batch is published once, not once per file")
            let order = store.items.map(\.id)
            expect(store.items.first?.filePath == "/tmp/batch-31", "the last path handed in leads")
            store.load()
            expect(store.items.map(\.id) == order, "and SQLite holds the batch in the same order")
        }
    }

    /// The one that matters: a file we only referenced is never ours to delete.
    static func referencedFilesOutliveTheirRows() {
        withStore { store, dir in
            let outside = dir.appendingPathComponent("original.txt")
            try? Data("keep me".utf8).write(to: outside)
            store.addFiles([outside.path], sourceBundleID: nil)

            store.remove(store.items[0])
            expect(
                FileManager.default.fileExists(atPath: outside.path),
                "removing a row leaves the referenced file on disk")

            store.addFiles([outside.path], sourceBundleID: nil)
            store.maxAge = -1
            store.enforceLimits()
            expect(store.items.isEmpty, "a retention cut takes the row")
            expect(
                FileManager.default.fileExists(atPath: outside.path),
                "but never the referenced file")

            store.maxAge = 86_400
            store.addFiles([outside.path], sourceBundleID: nil)
            store.clearAll()
            expect(
                FileManager.default.fileExists(atPath: outside.path),
                "and Clear History leaves it too")
        }
    }

    /// A path is not prose: it must never be filed as a link, a colour or an address.
    static func filePathsAreNeverATextForm() {
        let item = ClipboardItem(filePath: "/Users/me/apple.com/#FF5733.txt", sourceBundleID: nil)
        expect(item.textForm == nil, "a file entry has no text form")
        expect(item.colorValue == nil, "and parses as no colour")
        expect(!ClipboardFilter.link.matches(item), "so Links Only never shows it")
        expect(!ClipboardFilter.text.matches(item), "nor does Text Only")
        expect(ClipboardFilter.file.matches(item), "only Files Only does")
    }

    /// The path lives in `text`, so the trigram index finds a file by name or by folder.
    static func fileEntriesAreFoundByNameAndFolder() {
        withStore { store, _ in
            store.addFiles(["/Users/me/Downloads/Quarterly Report.pdf"], sourceBundleID: nil)
            expect(store.search("report", filter: .all).count == 1, "FTS finds it by name")
            expect(store.search("downloads", filter: .all).count == 1, "and by folder")
            expect(store.search("re", filter: .all).count == 1, "the sub-trigram fallback too")
        }
    }

    static func fileKindClassification() {
        expect(ClipboardFileKind.of(path: "/a/b.mov") == .movie, "a .mov is a movie")
        expect(ClipboardFileKind.of(path: "/a/b.png") == .image, "a .png is an image")
        expect(ClipboardFileKind.of(path: "/a/b.pdf") == .pdf, "a .pdf is a PDF")
        expect(ClipboardFileKind.of(path: "/a/b.m4a") == .audio, "an .m4a is audio")
        expect(ClipboardFileKind.of(path: "/a/README") == .other, "a bare name is not a folder")
        expect(ClipboardFileKind.of(path: "/a/b", isDirectory: true) == .folder, "a folder is one")
    }

    /// `importKey` must key a file row off its path, or every file collides into one row.
    static func importedFilesArriveOncePerPath() {
        withStore { store, _ in
            let a = ClipboardItem(filePath: "/tmp/one.pdf", sourceBundleID: nil)
            let b = ClipboardItem(filePath: "/tmp/two.pdf", sourceBundleID: nil)
            expect(store.importEntries([a, b]) == 2, "two distinct paths import as two rows")
            expect(store.importEntries([a]) == 0, "and re-importing one adds nothing")
            expect(
                store.items.allSatisfy { $0.imagePath == nil },
                "an imported file row is never adopted into imagesDir")
        }
    }

    /// The default takes ↵ and Paste its chord; the Paste and Copy defaults keep their old pair.
    static func defaultActionChords() {
        let text = ClipboardItem(text: "hello", sourceBundleID: nil)
        let file = ClipboardItem(filePath: "/Users/me/report.pdf", sourceBundleID: nil)
        let image = ClipboardItem(imagePath: "/tmp/shot.png", sourceBundleID: nil)
        let expected: [ClipboardDefaultAction: [ClipboardDefaultAction]] = [
            .paste: [.paste, .copy, .pastePlainText],
            .copy: [.copy, .paste, .pastePlainText],
            .pastePlainText: [.pastePlainText, .copy, .paste]
        ]
        for (defaultAction, actions) in expected {
            for item in [text, file] {
                expect(
                    ClipboardChord.allCases.map { defaultAction.action(for: $0, on: item) } == actions,
                    "\(defaultAction) orders ↵, ⌘↵, ⌃⌘↵ as \(actions) on a \(item.kind) entry")
            }
            let imageActions = ClipboardChord.allCases.map { defaultAction.action(for: $0, on: image) }
            let paste: ClipboardDefaultAction = defaultAction == .copy ? .copy : .paste
            expect(imageActions.first == paste, "\(defaultAction) on an image never pastes plain")
            expect(imageActions.last == .some(nil), "and ⌃⌘↵ has nothing to run on it")
        }
    }

    static func plainTextSkipsTheFile() {
        expect(ClipboardItem(text: "hi", sourceBundleID: nil).plainText == "hi", "text is itself")
        expect(
            ClipboardItem(filePath: "/a/b.pdf", sourceBundleID: nil).plainText == "/a/b.pdf",
            "a file is its path")
        expect(
            ClipboardItem(imagePath: "/a/b.png", sourceBundleID: nil).plainText == nil,
            "an image has no plain text")
    }

    /// Copy Text is an image answer: a captured blob, or an image file — never text or a PDF.
    static func offersTextExtraction() {
        expect(
            ClipboardItem(imagePath: "/tmp/shot.png", sourceBundleID: nil).offersTextExtraction,
            "a captured image offers Copy Text")
        expect(
            !ClipboardItem(
                id: UUID(), kind: .image, text: nil, imagePath: nil, createdAt: Date(),
                sourceBundleID: nil
            ).offersTextExtraction,
            "an image entry without its blob does not")
        expect(
            !ClipboardItem(text: "hello", sourceBundleID: nil).offersTextExtraction,
            "a text entry does not")
        expect(
            ClipboardItem(filePath: "/Users/me/shot.png", sourceBundleID: nil)
                .offersTextExtraction,
            "an image file copied in Finder offers Copy Text")
        expect(
            !ClipboardItem(filePath: "/Users/me/notes.txt", sourceBundleID: nil)
                .offersTextExtraction,
            "a text file does not")
        expect(
            !ClipboardItem(filePath: "/Users/me/report.pdf", sourceBundleID: nil)
                .offersTextExtraction,
            "a PDF stays a background-indexing capability")
    }

    // MARK: - Harness

    /// Runs `body` against a store rooted in a fresh temp directory, torn down afterwards.
    static func batchTrimming() {
        withStore { store, _ in
            store.addText("keep me", sourceBundleID: nil)
            store.togglePinned(store.items[0])
            for index in 1...999 { store.addText("item \(index)", sourceBundleID: nil) }
            for batch in 1...3 {
                store.addFiles((0..<32).map { "/tmp/\(batch)-\($0)" }, sourceBundleID: nil)
                expect(store.items.count == 1000, "batch \(batch) respects the resident limit")
            }
            expect(store.items.last?.isPinned == true, "batch trim preserves an old pin")
            expect(!store.search("item 11", filter: .all).isEmpty, "trim preserves searchable history")
        }
    }

    /// A file that was only locked or unreadable for one launch must come back whole.
    static func aFailedOpenKeepsTheHistory() {
        for cause in ["locked", "unreadable"] {
            withStore { seeded, dir in
                seed(seeded)
                seeded.close()
                let path = seeded.dbURL.path
                let blocker = cause == "locked" ? connect(to: path, "PRAGMA locking_mode=EXCLUSIVE; BEGIN EXCLUSIVE") : nil
                if blocker == nil { chmod(path, 0) }

                let store = ClipboardStore(directory: dir)
                var messages: [String] = []
                store.onPersistenceFailure = { messages.append($0) }
                store.open()
                expect(messages.count == 1, "a \(cause) database is reported")
                store.addText("this session only", sourceBundleID: nil)
                expect(texts(store) == ["this session only"], "\(cause): copies still work in memory")

                sqlite3_close(blocker)
                chmod(path, 0o600)
                store.open()
                store.load()
                expect(store.items.count == 20, "\(cause): every clip is still on disk")
                expect(store.items.filter(\.isPinned).count == 5, "\(cause): and so is every pin")
                expect(!exists(path + ".damaged"), "\(cause): nothing was set aside")
            }
        }
    }

    static func aDamagedDatabaseIsSetAside() {
        withStore { seeded, dir in
            seed(seeded)
            seeded.close()
            let path = seeded.dbURL.path
            guard var bytes = try? Data(contentsOf: seeded.dbURL) else { return fail("seeded file") }
            bytes[0] ^= 0xFF
            try? bytes.write(to: seeded.dbURL)
            try? Data("older quarantine".utf8).write(to: URL(fileURLWithPath: path + ".damaged-wal"))

            let store = ClipboardStore(directory: dir)
            var messages: [String] = []
            store.onPersistenceFailure = { messages.append($0) }
            expect(messages.count == 1, "damage found in init is reported once someone listens")
            expect(
                (try? Data(contentsOf: URL(fileURLWithPath: path + ".damaged"))) == bytes,
                "the damaged file is kept byte for byte")
            let log = try? String(contentsOfFile: path + ".damaged-wal", encoding: .utf8)
            expect(log != "older quarantine", "without an older quarantine's log beside it")
            store.addText("fresh start", sourceBundleID: nil)
            store.load()
            expect(texts(store) == ["fresh start"], "and a new database takes over")
        }
    }

    /// `items` and the blobs follow what SQLite committed, never what was asked of it.
    static func aRefusedWriteChangesNothing() {
        withStore { store, _ in
            let blob = store.imagesDir.appendingPathComponent("kept.png")
            try? Data("pixels".utf8).write(to: blob)
            store.importEntries([
                ClipboardItem(
                    imagePath: blob.path, createdAt: Date().addingTimeInterval(-3_600), sourceBundleID: nil),
                entry("text", at: Date())
            ])
            guard let image = store.items.last, let text = store.items.first else { return fail("seeded") }
            var messages: [String] = []
            store.onPersistenceFailure = { messages.append($0) }
            let writer = connect(to: store.dbURL.path, "BEGIN IMMEDIATE")
            let before = store.items

            store.remove(image)
            store.togglePinned(text)
            store.clearAll()
            expect(messages.count == 3, "each action the reader took says it failed")
            store.addFiles(["/tmp/a", "/tmp/b"], sourceBundleID: nil)
            store.promote(image)
            store.maxAge = 60
            store.enforceLimits()
            expect(messages.count == 4, "while a run of failing captures speaks once")
            expect(store.items == before, "the list still shows what the database holds")
            expect(exists(blob.path), "and no image outlived its row, or the other way round")

            sqlite3_exec(writer, "ROLLBACK", nil, nil, nil)
            sqlite3_close(writer)
            store.enforceLimits()
            store.remove(text)
            expect(store.items.isEmpty, "the same requests succeed once the lock is gone")
        }
    }

    static func aFailedImportLeavesNothingBehind() {
        withStore { store, dir in
            store.addText("already here", sourceBundleID: nil)
            let existing = store.items[0]
            let duplicate = ClipboardItem(
                id: existing.id, kind: .text, text: "same id", imagePath: nil, createdAt: Date(),
                sourceBundleID: nil)
            expect(
                store.importEntries([duplicate, entry("new", at: Date())]) == 1,
                "a refused id is not counted, and costs only its own row")

            let staged = ["good.png", "bad.png"].map { name -> ClipboardItem in
                let url = dir.appendingPathComponent(name)
                try? Data(name.utf8).write(to: url)
                return ClipboardItem(imagePath: url.path, sourceBundleID: nil)
            }
            // Overflows at run time, so the first row is in before the second one fails.
            let saboteur = connect(
                to: store.dbURL.path,
                """
                CREATE TRIGGER sabotage AFTER INSERT ON items WHEN new.image_path LIKE '%bad.png'
                BEGIN SELECT abs(-9223372036854775807 - 1); END
                """)
            defer { sqlite3_close(saboteur) }
            let inserted = ClipboardArchive.importItems(
                inDatabaseAt: store.dbURL, adoptingImagesInto: store.imagesDir, staged)
            expect(inserted == 0, "a batch that fails part-way reports no rows")
            store.load()
            expect(store.items.count == 2, "because none were committed")
            let images = try? FileManager.default.contentsOfDirectory(atPath: store.imagesDir.path)
            expect(images == [], "and the images it had already moved in are gone")
        }
    }

    static func seed(_ store: ClipboardStore) {
        for index in 0..<20 { store.addText("clip \(index)", sourceBundleID: nil) }
        for index in 0..<5 { store.togglePinned(item(store, "clip \(index)")) }
    }

    static func connect(to path: String, _ sql: String) -> OpaquePointer? {
        var db: OpaquePointer?
        expect(sqlite3_open(path, &db) == SQLITE_OK, "second connection opens")
        expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "second connection runs \(sql)")
        return db
    }

    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    static func imageLifetimes() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardStore(directory: directory)
        let data = Data("synthetic pixels".utf8)
        for close in [false, true] {
            let generation = store.captureGeneration
            let write = store.addImage(data, sourceBundleID: nil, capture: generation)
            if close {
                store.close()
                store.open()
            } else {
                store.clearAll()
            }
            await write?.value
            expect(store.addImage(data, sourceBundleID: nil, capture: generation) == nil, "stale conversion")
            store.load()
            expect(store.items.isEmpty, "late write stays out of SQLite")
            let files = try FileManager.default.contentsOfDirectory(atPath: store.imagesDir.path)
            expect(files.isEmpty, "late write leaves no image")
        }
        await store.addImage(data, sourceBundleID: nil, capture: store.captureGeneration)?.value
        store.load()
        guard let item = store.items.first, let url = store.imageURL(for: item) else {
            return fail("a fresh image survives reopen")
        }
        expect(store.ownsImage(of: item), "captured image is owned")
        let foreign = ClipboardItem(imagePath: directory.appending(path: "external.png").path, sourceBundleID: nil)
        expect(!store.ownsImage(of: foreign), "no thumbnails beside external images")
        let copies = ImageDerivative.all(of: url)
        try FileManager.default.createDirectory(
            at: ImageDerivative.folder(beside: url), withIntermediateDirectories: true)
        for copy in copies { try data.write(to: copy.url) }
        store.remove(item)
        ImageDerivative.queue.sync {}
        expect(copies.allSatisfy { !FileManager.default.fileExists(atPath: $0.url.path) }, "copies retired")
        try data.write(to: copies[0].url)
        store.load()
        ImageDerivative.queue.sync {}
        expect(!FileManager.default.fileExists(atPath: copies[0].url.path), "orphan removed on load")
    }

    static func textEdits() throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardStore(directory: directory)
        store.addText("first draft", sourceBundleID: "example.source")
        let original = store.items[0]
        store.togglePinned(original)
        let pin = store.items[0].pinnedAt
        let edited = try store.updateText("final\ncopy", of: original)
        expect(edited?.id == original.id && edited?.pinnedAt == pin, "edit retains identity and current pin")
        expect(edited?.sourceBundleID == original.sourceBundleID, "edit retains source")
        store.load()
        expect(store.search("draft", filter: .all).isEmpty, "edit removes old FTS match")
        expect(store.search("final", filter: .all).first?.id == original.id, "edit persists and reindexes")
        do {
            _ = try store.updateText(String(repeating: "x", count: ClipboardStore.maxTextLength + 1), of: original)
            fail("oversized edit succeeded")
        } catch ClipboardStore.UpdateError.tooLong {}
        store.remove(original)
        expect(try store.updateText("ghost", of: original) == nil, "edit cannot revive a deletion")
        store.addFiles(["/file"], sourceBundleID: nil)
        expect(try store.updateText("path", of: store.items[0]) == nil, "edit cannot redirect a file")
        store.addText("disappearing", sourceBundleID: nil)
        let old = store.items[0]
        for i in 1...1001 { store.addText("newer \(i)", sourceBundleID: nil) }
        expect(store.search("disappearing", filter: .all).first?.id == old.id, "old FTS hit")
        _ = try store.updateText("updated", of: old)
        expect(store.search("disappearing", filter: .all).isEmpty, "evicted FTS hit also invalidates")
    }

    /// A copy already in history moves to the top, wherever it was, and keeps what it was.
    static func repeatedTextLeadsAgain() {
        withStore { store, dir in
            store.addText("A", sourceBundleID: "app.one")
            store.addText("B", sourceBundleID: "app.one")
            let first = item(store, "A")
            store.addText("A", sourceBundleID: "app.two")
            expect(texts(store) == ["A", "B"], "A, B, A is two entries with A leading")
            let repeated = item(store, "A")
            expect(repeated.id == first.id && repeated.createdAt > first.createdAt, "same row, newer")
            expect(repeated.sourceBundleID == "app.two", "and copied from the later app")
            store.addText("A", sourceBundleID: nil)
            expect(item(store, "A").sourceBundleID == "app.two", "an unknown app erases no known one")
            store.addText("a", sourceBundleID: nil)
            expect(texts(store) == ["a", "A", "B"], "only identical text is the same copy")

            store.togglePinned(item(store, "B"))
            let pin = item(store, "B").pinnedAt ?? .distantPast
            store.addText("B", sourceBundleID: nil)
            // A stamp read back from SQLite may differ from the one in memory by its last bit.
            let drift = item(store, "B").pinnedAt.map { abs($0.timeIntervalSince(pin)) } ?? .infinity
            expect(drift < 0.001, "a repeated pin stays pinned where it was")
            expect(store.items.first?.text == "B", "and leads the walk Paste Sequentially takes")
            store.addText("B\0tail", sourceBundleID: nil)
            expect(store.items.count == 4, "text past a NUL is not the clip that ends there")

            let reopened = ClipboardStore(directory: dir)
            reopened.load()
            expect(reopened.items.map(\.id) == store.items.map(\.id), "SQLite holds the same order")
            reopened.addText("B\0tail", sourceBundleID: nil)
            expect(reopened.items.count == 4, "and text past a NUL whole, so its repeat is found")
            expect(reopened.items.first?.text == "B\0tail", "and leads")
        }
        withStore { store, _ in
            let start = Date().addingTimeInterval(-10_000)
            store.importEntries((0..<1_200).map { entry("clip \($0)", at: start.addingTimeInterval(Double($0))) })
            expect(!store.items.contains { $0.text == "clip 0" }, "the oldest is past the window")
            store.addText("clip 0", sourceBundleID: nil)
            expect(store.items.first?.text == "clip 0", "yet its repeat leads")
            expect(count("items", in: store) == 1_200, "without a second row")
        }
    }

    /// Markup lives and dies with the exact text it was copied with.
    static func richContentFollowsItsClip() throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardStore(directory: directory)
        let rtf = Data([0, 255, 1]), html = Data("<b>A</b>".utf8)
        store.addText("A", sourceBundleID: nil, rtf: rtf, html: html)
        store.addText("plain", sourceBundleID: nil)
        expect(store.richContent(for: item(store, "plain")) == nil, "a plain copy has no markup")
        expect(count("item_rich", in: store) == 1, "nor a row to say so")
        store.addText("A", sourceBundleID: nil)
        store.togglePinned(item(store, "A"))
        let kept = store.richContent(for: item(store, "A"))
        expect(kept?.rtf == rtf && kept?.html == html, "a plain repeat and a pin keep both, byte for byte")
        store.addText("A", sourceBundleID: nil, html: Data("<i>A</i>".utf8))
        let newer = store.richContent(for: item(store, "A"))
        expect(newer?.rtf == nil && newer?.html == Data("<i>A</i>".utf8), "newer markup replaces it whole")

        let edited = try store.updateText("A, edited", of: item(store, "A"))
        expect(edited.flatMap { store.richContent(for: $0) } == nil, "an edit drops the markup")
        expect(count("item_rich", in: store) == 0, "from disk too")

        for (index, text) in ["removed", "expired", "cleared"].enumerated() {
            store.addText(text, sourceBundleID: nil, html: html)
            expect(count("item_rich", in: store) == 1, "\(text): stored")
            switch index {
            case 0: store.remove(item(store, text))
            case 1:
                store.maxAge = -1
                store.enforceLimits()
                store.maxAge = 86_400
            default: store.clearAll()
            }
            expect(count("item_rich", in: store) == 0, "\(text): its markup went with it")
        }
    }

    /// The same pixels are one file, and the clip that holds them keeps its pin and its OCR text.
    static func repeatedImagesShareOneFile() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardStore(directory: directory)
        func copy(_ pixels: String, from app: String? = nil) async {
            await store.addImage(
                Data(pixels.utf8), sourceBundleID: app, capture: store.captureGeneration)?.value
        }
        func files() -> [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: store.imagesDir.path)) ?? []
        }
        expect(store.setTextSearchEnabled(true), "text search is on")
        await copy("one", from: "app.one")
        let first = store.items[0]
        store.setExtractedText("recognized", for: first, generation: store.extractionGeneration)
        await copy("two")
        await copy("one", from: "app.two")
        expect(store.items.count == 2 && files().count == 2, "a repeated image adds no row and no file")
        expect(store.items[0].id == first.id, "and leads the history again")
        expect(store.items[0].sourceBundleID == "app.two", "under the app it was last copied from")
        expect(count("item_text", in: store) == 1, "its recognized text survives")
        store.togglePinned(store.items[0])
        await copy("one")
        expect(store.items.filter(\.isPinned).map(\.id) == [first.id], "and so does its pin")

        guard let url = store.imageURL(for: first) else { return fail("the image has a file") }
        try FileManager.default.removeItem(at: url)
        await copy("one")
        expect(store.items.count == 3 && files().count == 2, "a clip whose file is gone takes no copy")
        for item in store.items { store.remove(item) }
        expect(count("item_hash", in: store) == 0, "a hash goes with its row")
        await copy("one")
        expect(store.items.count == 1 && files().count == 1, "so a deleted image can be copied again")

        let staged = directory.appendingPathComponent("restored.png")
        try Data("backed up".utf8).write(to: staged)
        _ = ClipboardArchive.importItems(
            inDatabaseAt: store.dbURL, adoptingImagesInto: store.imagesDir,
            [ClipboardItem(imagePath: staged.path, sourceBundleID: nil)])
        store.load()
        await copy("backed up")
        expect(store.items.count == 2 && files().count == 2, "a restored image is repeated, not stored twice")
    }

    /// Only bytes Tinycast wrote count toward the cap, and only what holds them is evicted.
    static func theByteCapEvictsTheOldest() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardStore(directory: directory)
        expect(store.maxStorageBytes == 512 * 1024 * 1024, "512 MiB unless told otherwise")
        func copy(_ name: Character, bytes: Int = 600) async -> URL? {
            let data = Data(String(repeating: name, count: bytes).utf8)
            await store.addImage(data, sourceBundleID: nil, capture: store.captureGeneration)?.value
            return store.items.first.flatMap(store.imageURL)
        }
        let referenced = directory.appendingPathComponent("original.png")
        try Data(count: 4_096).write(to: referenced)
        store.importEntries([
            ClipboardItem(imagePath: referenced.path, createdAt: Date(), sourceBundleID: nil),
            ClipboardItem(filePath: referenced.path, createdAt: Date(), sourceBundleID: nil)
        ])
        store.addText("prose", sourceBundleID: nil)
        guard let pinned = await copy("p", bytes: 4_096) else { return fail("the pin has a file") }
        store.togglePinned(store.items[0])
        store.addText("oldest rich", sourceBundleID: nil, html: Data(count: 600))
        guard let older = await copy("a"), let newer = await copy("b") else { return fail("two files") }
        expect(store.items.count == 7, "nothing goes while the cap is far off")

        store.maxStorageBytes = 2_048
        store.enforceLimits()
        expect(store.items.count == 7, "1,800 bytes fit, the pin and the references not counting")
        let newest = await copy("c")
        expect(!store.items.contains { $0.text == "oldest rich" }, "past the cap the oldest goes")
        expect(count("item_rich", in: store) == 0, "with its markup")
        expect(exists(older.path), "and only as much as it takes")

        var publications = 0
        store.onItemsChanged = { publications += 1 }
        store.addText("rich", sourceBundleID: nil, rtf: Data(count: 300), html: Data(count: 300))
        expect(publications == 2, "a copy and what it evicted are two writes, not one per clip")
        expect(!store.items.contains { $0.imagePath == older.path }, "markup counts beside images")
        store.maxStorageBytes = 700
        store.enforceLimits()
        for _ in 0..<500 where exists(newer.path) { try await Task.sleep(for: .milliseconds(2)) }
        expect(![older, newer].contains { exists($0.path) }, "evicted images leave the disk")
        expect(newest.map { exists($0.path) } == false, "however many it takes")
        expect(exists(pinned.path) && exists(referenced.path), "never a pin's file or the reader's own")
        expect(
            store.items.map(\.text) == ["rich", nil, "prose", referenced.path, nil],
            "prose, the pin and both references outlast the cap")
        let ids = store.items.map(\.id)
        store.load()
        expect(store.items.map(\.id) == ids, "and SQLite agrees")

        store.togglePinned(store.items.first { $0.isPinned } ?? store.items[0])
        expect(!store.items.contains { $0.imagePath == pinned.path }, "an unpinned image counts again")
        expect(store.items.contains { $0.text == "rich" }, "and takes no older clip that still fits")
    }

    /// A restored clip has the newest rowid and an old date, and the date is what counts.
    static func aRestoreNeverEvictsNewerCopies() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardStore(directory: directory)
        store.maxStorageBytes = 10
        await store.addImage(
            Data("local 8b".utf8), sourceBundleID: nil, capture: store.captureGeneration)?.value
        guard let local = store.items.first, let url = store.imageURL(for: local) else {
            return fail("the local image is stored")
        }
        let staged = directory.appendingPathComponent("backup.png")
        try Data("older 8b".utf8).write(to: staged)
        let older = ClipboardItem(
            imagePath: staged.path, createdAt: Date().addingTimeInterval(-3 * 86_400), sourceBundleID: nil)
        let inserted = ClipboardArchive.importItems(
            inDatabaseAt: store.dbURL, adoptingImagesInto: store.imagesDir, [older])
        expect(inserted == 1, "the backup's image is restored")
        store.load()
        expect(store.items.map(\.id) == [local.id], "and is the one to go when both do not fit")
        let restored = store.imagesDir.appendingPathComponent("backup.png").path
        for _ in 0..<500 where exists(restored) { try await Task.sleep(for: .milliseconds(2)) }
        expect(exists(url.path) && !exists(restored), "its file with it, and not the newer copy's")
    }

    static func unpinningMeetsTheCap() {
        withStore { store, _ in
            store.addText("pinned", sourceBundleID: nil, rtf: Data(count: 8))
            store.togglePinned(item(store, "pinned"))
            store.addText("loose", sourceBundleID: nil, rtf: Data(count: 8))
            store.maxStorageBytes = 10
            store.enforceLimits()
            expect(texts(store) == ["pinned", "loose"], "a pin's bytes are exempt")
            store.togglePinned(item(store, "pinned"))
            expect(texts(store) == ["pinned"], "until it is unpinned, which evicts at once")
            expect(count("item_rich", in: store) == 1, "on disk too")
        }
    }

    /// Without a database nothing could name the file again, so it must never be written.
    static func sessionOnlyImagesLeaveNoFile() async {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardStore(directory: directory)
        var messages: [String] = []
        store.onPersistenceFailure = { messages.append($0) }
        store.close()
        for name in ["one", "two"] {
            await store.addImage(
                Data(name.utf8), sourceBundleID: nil, capture: store.captureGeneration)?.value
        }
        let files = try? FileManager.default.contentsOfDirectory(atPath: store.imagesDir.path)
        expect(files == [] && store.items.isEmpty, "an image copied without a database is not kept")
        expect(messages.count == 1, "which is said once")
        store.open()
        await store.addImage(
            Data("one".utf8), sourceBundleID: nil, capture: store.captureGeneration)?.value
        expect(store.items.count == 1, "and images are kept again once it opens")
    }

    static func count(_ table: String, in store: ClipboardStore) -> Int {
        let db = connect(to: store.dbURL.path, "PRAGMA query_only=1")
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM \(table)", -1, &stmt, nil) == SQLITE_OK,
            sqlite3_step(stmt) == SQLITE_ROW
        else { return -1 }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    static func withStore(_ body: (ClipboardStore, URL) -> Void) {
        let dir = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        body(ClipboardStore(directory: dir), dir)
    }

    static func scratchDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "tinycast-clipboard-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func form(_ text: String) -> ClipboardItem.TextForm? {
        ClipboardItem(text: text, sourceBundleID: nil).textForm
    }

    static func entry(_ text: String, at date: Date) -> ClipboardItem {
        ClipboardItem(
            id: UUID(), kind: .text, text: text, imagePath: nil, createdAt: date,
            sourceBundleID: nil)
    }

    static func texts(_ store: ClipboardStore, filter: ClipboardFilter = .all) -> [String] {
        store.search("", filter: filter).compactMap(\.text)
    }

    static func item(_ store: ClipboardStore, _ text: String) -> ClipboardItem {
        guard let match = store.items.first(where: { $0.text == text }) else {
            fail("no entry named \(text)")
            exit(1)
        }
        return match
    }

    static func expect(_ condition: Bool, _ label: String) {
        if condition {
            passes += 1
        } else {
            fail(label)
        }
    }

    static func fail(_ label: String) {
        print("FAIL: \(label)")
        failures += 1
    }
}
