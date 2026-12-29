// Standalone test for clipboard capture and paste, compiling the real sources rather than copies.
// Every case drives `NSPasteboard.withUniqueName()`: writing to `.general` would land in the
// reader's own running Tinycast as a genuine copy.
import AppKit
import Carbon.HIToolbox
import ImageIO
import UniformTypeIdentifiers

@main
@MainActor
struct PasteboardTests {
    static var failures = 0
    static var passes = 0
    static let cap = ClipboardManager.maxCapturedFiles

    static func main() async throws {
        finderCopyReadsAsAFileNotItsName()
        everyFileFlavourIsRead()
        multipleFilesReadNewestLast()
        linksAndTextAreNotFiles()
        volatileAndMissingFilesFallThrough()
        theBatchIsCapped()
        rejectedFilesDoNotCountTowardTheCap()
        theBoundedReaderStopsAtItsLimit()
        aModernFileURLSuppressesTheLegacyFallback()
        aRepeatedRejectionIsTestedOnce()
        oversizedTextIsNeverDecoded()
        aCopyReplacedMidReadIsNotAdmitted()
        pasteFollowsTheKeyboardLayout()
        fileEntriesWriteBackAsFiles()
        aVanishedFileWritesNothing()
        await imagesWritePixelsAndPaths()
        imagesAreJudgedByTheirOwnHeader()
        richTextCapture()
        formattingSurvivesTheRoundTrip()
        formattingIsKeptWholeOrNotAtAll()
        try editEntry()
        await pasteDelivery()

        print("\(passes)/\(passes + failures) passed")
        if failures > 0 { exit(1) }
    }

    // MARK: - Reading
    /// One reader, every flavour: a board naming a file must never fall through to its name.
    static func everyFileFlavourIsRead() {
        withScratch { dir in
            let file = dir.appendingPathComponent("Tinycast-Settings-2026-08-20.json")
            try? Data("{}".utf8).write(to: file)

            // Finder's real shape: one item carrying the URL and the display name together.
            let item = NSPasteboardItem()
            item.setData(file.dataRepresentation, forType: .fileURL)
            item.setString(file.lastPathComponent, forType: .string)
            let single = board()
            single.writeObjects([item])
            expect(
                PasteboardFiles.urls(on: single) == [file],
                "a URL and a display name on one item reads as the file")

            // Some boards carry the URL as a string rather than as UTF-8 data.
            let asString = NSPasteboardItem()
            asString.setString(file.absoluteString, forType: .fileURL)
            let stringBoard = board()
            stringBoard.writeObjects([asString])
            expect(
                PasteboardFiles.urls(on: stringBoard) == [file],
                "and so does one carrying the URL as a string")

            // The pre-UTI flavour, still written by plenty of apps.
            let legacy = board()
            legacy.declareTypes([.init("NSFilenamesPboardType")], owner: nil)
            legacy.setPropertyList([file.path], forType: .init("NSFilenamesPboardType"))
            expect(
                PasteboardFiles.urls(on: legacy) == [file],
                "the legacy filenames flavour is read when no file URL is present")

            let text = board()
            text.declareTypes([.string], owner: nil)
            text.setString("Tinycast-Settings-2026-08-20.json", forType: .string)
            expect(
                PasteboardFiles.urls(on: text).isEmpty,
                "a bare file name is text, not a file")
        }
    }

    /// The reported bug: Finder puts the display name on `.string` beside `public.file-url`.
    static func finderCopyReadsAsAFileNotItsName() {
        withScratch { dir in
            let file = dir.appendingPathComponent("Screen Recording.mov")
            try? Data("movie".utf8).write(to: file)
            let pb = board()
            pb.declareTypes([.fileURL, .string], owner: nil)
            pb.setData(file.dataRepresentation, forType: .fileURL)
            pb.setString("Screen Recording.mov", forType: .string)

            expect(
                ClipboardManager.fileURLs(on: pb, volatileRoots: []) == [file.path],
                "a Finder copy reads as its path, never as its name")
        }
    }

    static func multipleFilesReadNewestLast() {
        withScratch { dir in
            let urls = ["a.txt", "b.txt", "c.txt"].map { name -> URL in
                let url = dir.appendingPathComponent(name)
                try? Data(name.utf8).write(to: url)
                return url
            }
            let pb = board()
            pb.writeObjects(urls as [NSURL])
            // Reversed, so inserting in order leaves the first file copied leading the history.
            expect(
                ClipboardManager.fileURLs(on: pb, volatileRoots: []) == urls.map(\.path).reversed(),
                "three files read back reversed")
        }
    }

    /// Only a real file URL counts, so a copied link stays a link.
    static func linksAndTextAreNotFiles() {
        let pb = board()
        pb.declareTypes([.string], owner: nil)
        pb.setString("https://example.com/report.pdf", forType: .string)
        expect(ClipboardManager.fileURLs(on: pb) == nil, "an http URL is not a file")

        let plain = board()
        plain.declareTypes([.string], owner: nil)
        plain.setString("just some prose", forType: .string)
        expect(ClipboardManager.fileURLs(on: plain) == nil, "and neither is prose")

        expect(ClipboardManager.fileURLs(on: board()) == nil, "an empty pasteboard reads as nil")
    }

    /// An app that stages a temp file beside better inline content must keep the inline content.
    static func volatileAndMissingFilesFallThrough() {
        let temp = URL(fileURLWithPath: "/private/tmp/tinycast-volatile-\(UUID().uuidString).png")
        try? Data("x".utf8).write(to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        let pb = board()
        pb.writeObjects([temp as NSURL])
        expect(
            ClipboardManager.fileURLs(on: pb) == nil,
            "a file under /private/tmp is not durable, against the shipped roots")

        let gone = board()
        gone.writeObjects([URL(fileURLWithPath: "/nowhere/\(UUID().uuidString).txt") as NSURL])
        expect(ClipboardManager.fileURLs(on: gone) == nil, "and neither is one that is not there")
    }

    static func theBatchIsCapped() {
        withScratch { dir in
            let urls = (0..<40).map { index -> URL in
                let url = dir.appendingPathComponent("f\(index).txt")
                try? Data("x".utf8).write(to: url)
                return url
            }
            for legacy in [false, true] {
                for count in [1, cap - 1, cap, cap + 1, 40] {
                    let pb = fileBoard(Array(urls.prefix(count)), legacy: legacy)
                    defer { pb.releaseGlobally() }
                    expect(
                        ClipboardManager.fileURLs(on: pb, volatileRoots: [])
                            == Array(urls.prefix(min(count, cap)).map(\.path).reversed()),
                        "the first durable files stay reversed at the \(count)-file boundary (legacy: \(legacy))"
                    )
                }
            }
        }
    }

    static func rejectedFilesDoNotCountTowardTheCap() {
        withScratch { dir in
            let volatile = dir.appendingPathComponent("volatile", isDirectory: true)
            let staged = volatile.appendingPathComponent("staged.txt")
            let missing = dir.appendingPathComponent("missing.txt")
            let durableLink = dir.appendingPathComponent("durable-link")
            let volatileLink = dir.appendingPathComponent("volatile-link")
            let brokenLink = dir.appendingPathComponent("broken-link")
            let files = (0..<40).map { dir.appendingPathComponent("f\($0).txt") }
            do {
                try FileManager.default.createDirectory(at: volatile, withIntermediateDirectories: true)
                try Data("staged".utf8).write(to: staged)
                for file in files { try Data("file".utf8).write(to: file) }
                try FileManager.default.createSymbolicLink(at: durableLink, withDestinationURL: files[0])
                try FileManager.default.createSymbolicLink(at: volatileLink, withDestinationURL: staged)
                try FileManager.default.createSymbolicLink(at: brokenLink, withDestinationURL: missing)
            } catch {
                fail("cannot create file capture fixtures: \(error)")
                return
            }
            var root = volatile.resolvingSymlinksInPath().path
            if root.hasPrefix("/private/") { root.removeFirst("/private".count) }
            let rejected = [missing, staged, volatileLink, brokenLink]
            let accepted = [durableLink, files[0]] + files
            let mixed = Array(repeating: missing, count: 40) + rejected + accepted
            for legacy in [false, true] {
                let empty = fileBoard(rejected, legacy: legacy)
                defer { empty.releaseGlobally() }
                expect(
                    ClipboardManager.fileURLs(on: empty, volatileRoots: [root + "/"]) == nil,
                    "missing, volatile and broken targets fall through (legacy: \(legacy))")
                let pb = fileBoard(mixed, legacy: legacy)
                defer { pb.releaseGlobally() }
                expect(
                    ClipboardManager.fileURLs(on: pb, volatileRoots: [root + "/"])
                        == Array(accepted.prefix(cap).map(\.standardizedFileURL.path).reversed()),
                    "rejected files do not consume the cap; links and duplicates keep their order (legacy: \(legacy))"
                )
            }
        }
    }

    /// Bounding lives in the reader now, so both the limit and the predicate must stop exactly.
    static func theBoundedReaderStopsAtItsLimit() {
        let urls = (0..<100).map { URL(fileURLWithPath: "/fixture/\($0).txt") }
        let pb = fileBoard(urls, legacy: false)
        defer { pb.releaseGlobally() }
        expect(PasteboardFiles.urls(on: pb) == urls, "the attachment reader stays uncapped")
        for limit in [-1, 0, 1, cap - 1, cap, cap + 1, 100, Int.max] {
            var visited: [URL] = []
            let matched = PasteboardFiles.urls(on: pb, limit: limit) { url in
                visited.append(url)
                return true
            }
            let expected = Array(urls.prefix(max(0, limit)))
            expect(matched == expected, "a limit of \(limit) bounds the result in board order")
            expect(visited == expected, "and nothing is decoded past a limit of \(limit)")
        }
        var visited: [URL] = []
        let afterRejections = PasteboardFiles.urls(on: pb, limit: cap) { url in
            visited.append(url)
            return visited.count > 40
        }
        expect(
            afterRejections == Array(urls[40..<(40 + cap)]),
            "rejected URLs do not consume the limit")
        expect(
            visited == Array(urls.prefix(40 + cap)),
            "and every URL is tested once, with testing stopping at the limit")
    }

    /// A board naming a file in the modern flavour must never fall back, even when we reject it.
    static func aModernFileURLSuppressesTheLegacyFallback() {
        withScratch { dir in
            let legacy = dir.appendingPathComponent("legacy.txt")
            let modern = dir.appendingPathComponent("modern.txt")
            let missing = dir.appendingPathComponent("missing.txt")
            try? Data("legacy".utf8).write(to: legacy)
            try? Data("modern".utf8).write(to: modern)
            for url in [modern, missing, URL(string: "https://example.com/file")!] {
                let type = NSPasteboard.PasteboardType("NSFilenamesPboardType")
                let pb = board()
                defer { pb.releaseGlobally() }
                pb.declareTypes([type, .fileURL], owner: nil)
                pb.setPropertyList([legacy.path], forType: type)
                pb.setData(url.dataRepresentation, forType: .fileURL)

                let named = url.isFileURL ? [url] : [legacy]
                expect(
                    PasteboardFiles.urls(on: pb) == named,
                    "a modern file URL outranks the legacy paths beside it")
                var visited: [URL] = []
                let rejected = PasteboardFiles.urls(on: pb, limit: cap) { candidate in
                    visited.append(candidate)
                    return false
                }
                expect(rejected.isEmpty, "rejecting every candidate names no file")
                expect(visited == named, "and a rejected modern URL still suppresses the fallback")
                expect(
                    ClipboardManager.fileURLs(on: pb, volatileRoots: [])
                        == (url == missing ? nil : named.map(\.path)),
                    "so a missing modern file never captures the legacy path instead")
            }
        }
    }

    static func aRepeatedRejectionIsTestedOnce() {
        let missing = URL(fileURLWithPath: "/nowhere/missing.txt")
        let kept = ["a", "b"].map { URL(fileURLWithPath: "/fixture/\($0).txt") }
        let copied = Array(repeating: missing, count: 500) + [kept[0], missing, kept[1], kept[0]]
        for legacy in [false, true] {
            let pb = fileBoard(copied, legacy: legacy)
            defer { pb.releaseGlobally() }
            var visited: [URL] = []
            let matched = PasteboardFiles.urls(on: pb, limit: cap) { url in
                visited.append(url)
                return url != missing
            }
            expect(matched == [kept[0], kept[1], kept[0]], "accepted repeats keep their place")
            expect(visited == [missing] + matched, "one missing path costs one test (legacy: \(legacy))")
        }
    }

    /// 20 MB took seconds of main thread to decode, trim and count before it was turned away.
    static func oversizedTextIsNeverDecoded() {
        withScratch { dir in
            let store = ClipboardStore(directory: dir)
            let manager = ClipboardManager(store: store, settings: AppSettings())
            let pb = board()
            defer { pb.releaseGlobally() }
            pb.setString(String(repeating: "héllo wörld 日本 ", count: 1_000_000), forType: .string)
            let elapsed = ContinuousClock().measure { manager.capture(pb, sourceBundleID: nil) }
            expect(store.items.isEmpty, "a 20 MB copy is not recorded")
            expect(elapsed < .milliseconds(200), "and is refused on its size alone (\(elapsed))")

            let limit = ClipboardStore.maxTextLength
            for (text, fits) in [
                (String(repeating: "本", count: limit), true),
                (String(repeating: "😀", count: limit / 2), true),
                (String(repeating: "本", count: limit + 1), false),
                (String(repeating: "a", count: limit + 1), false),
                (String(repeating: " \n", count: 100), false)
            ] {
                let count = store.items.count
                pb.clearContents()
                pb.setString(text, forType: .string)
                manager.capture(pb, sourceBundleID: nil)
                expect(
                    store.items.count == count + (fits ? 1 : 0),
                    "\(text.utf16.count) units of \(text.prefix(1).debugDescription) fit: \(fits)")
            }
        }
    }

    /// The markers were read off one copy, so they say nothing about the one that replaced it.
    static func aCopyReplacedMidReadIsNotAdmitted() {
        final class Replacing: NSObject, NSPasteboardItemDataProvider {
            func pasteboard(
                _ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                provideDataForType type: NSPasteboard.PasteboardType
            ) {
                pasteboard?.clearContents()
                pasteboard?.setString("secret", forType: .string)
                pasteboard?.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
            }
        }
        withScratch { dir in
            let store = ClipboardStore(directory: dir)
            let manager = ClipboardManager(store: store, settings: AppSettings())
            let pb = board()
            defer { pb.releaseGlobally() }
            let provider = Replacing()
            let item = NSPasteboardItem()
            // Read ahead of the text, so the text that follows belongs to the newer copy.
            item.setDataProvider(provider, forTypes: [.fileURL])
            pb.clearContents()
            pb.writeObjects([item])
            let changeCount = pb.changeCount
            manager.capture(pb, changeCount: changeCount, sourceBundleID: nil)
            expect(pb.changeCount != changeCount, "the board really was replaced during the read")
            expect(store.items.isEmpty, "so the secret is not recorded under the first copy's markers")

            // Text already in hand, and the board changes while its formatting is fetched.
            let rich = NSPasteboardItem()
            rich.setString("first copy", forType: .string)
            rich.setDataProvider(provider, forTypes: [.html])
            pb.clearContents()
            pb.writeObjects([rich])
            manager.capture(pb, sourceBundleID: nil)
            expect(pb.string(forType: .string) == "secret", "replaced during the formatting read")
            expect(store.items.isEmpty, "so neither copy is recorded by this poll")
        }
    }

    static func pasteFollowsTheKeyboardLayout() {
        let base: UInt32 = 0
        let command = UInt32(cmdKey >> 8)
        defer { ASCIIKeyboardLayout.tables = [:] }
        for (name, tables, key) in [
            ("US", [command: [9: "v"], base: [9: "v"]], 9),
            ("Dvorak", [command: [9: "k", 47: "v"], base: [9: "k", 47: "v"]], 47),
            ("Dvorak – QWERTY ⌘", [command: [9: "v"], base: [9: "k", 47: "v"]], 9),
            ("a layout without a Command table", [base: [47: "v"]], 47),
            ("no layout at all", [:], 9)
        ] as [(String, [UInt32: [Int: String]], CGKeyCode)] {
            ASCIIKeyboardLayout.tables = tables
            expect(Paster.pasteKeyCode() == key, "\(name) types ⌘V with key \(key)")
        }
    }

    static func fileBoard(_ urls: [URL], legacy: Bool) -> NSPasteboard {
        let pb = board()
        if legacy {
            let type = NSPasteboard.PasteboardType("NSFilenamesPboardType")
            pb.declareTypes([type], owner: nil)
            expect(pb.setPropertyList(urls.map(\.path), forType: type), "legacy fixture is written")
        } else {
            expect(pb.writeObjects(urls as [NSURL]), "file URL fixture is written")
        }
        return pb
    }

    // MARK: - Writing

    /// The round trip: what Finder handed us goes back out as a file, plus the path as text.
    static func fileEntriesWriteBackAsFiles() {
        withScratch { dir in
            let file = dir.appendingPathComponent("report.pdf")
            try? Data("pdf".utf8).write(to: file)
            let store = ClipboardStore(directory: dir.appendingPathComponent("store"))
            store.addFiles([file.path], sourceBundleID: nil)
            let pb = board()

            expect(Paster.write(store.items[0], store: store, to: pb), "a present file writes")
            let read = pb.readObjects(forClasses: [NSURL.self]) as? [URL]
            expect(read?.first?.path == file.path, "and reads back as the same file URL")
            expect(pb.string(forType: .string) == file.path, "with the path as text, not the name")
            expect(
                pb.types?.contains(ClipboardManager.internalType) == true,
                "marked, so the poller skips our own write")
        }
    }

    static func aVanishedFileWritesNothing() {
        withScratch { dir in
            let store = ClipboardStore(directory: dir.appendingPathComponent("store"))
            store.addFiles(["/nowhere/\(UUID().uuidString).txt"], sourceBundleID: nil)
            let pb = board()
            pb.declareTypes([.string], owner: nil)
            pb.setString("untouched", forType: .string)

            expect(!Paster.write(store.items[0], store: store, to: pb), "a vanished file refuses")
            expect(pb.string(forType: .string) == "untouched", "and leaves the pasteboard alone")
        }
    }

    static func imagesWritePixelsAndPaths() async {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardStore(directory: directory)
        let png = Data([137, 80, 78, 71])
        await store.addImage(png, sourceBundleID: nil, capture: store.captureGeneration)?.value
        guard let item = store.items.first, let url = store.imageURL(for: item) else {
            return fail("saved image")
        }
        let pb = board()
        expect(Paster.write(item, store: store, to: pb), "image publishes")
        expect(pb.data(forType: .png) == png, "editors get pixels")
        let files = pb.readObjects(forClasses: [NSURL.self]) as? [URL]
        expect(files?.first?.path == url.path, "terminals get the image path")
        expect(pb.types?.contains(ClipboardManager.internalType) == true, "image is marked")
        let source = "test.app"
        let roots = ClipboardManager.volatileRoots(
            on: pb, copiedFrom: source, containers: "/containers/", roots: [])
        expect(roots == ["/containers/test.app/"], "the source's staging container is volatile")
        expect(Paster.copyString("internal", to: pb), "marked text publishes")
        expect(ClipboardManager.volatileRoots(on: pb, copiedFrom: source, roots: []).isEmpty,
            "a normal path is kept")
    }

    /// A board can call a JPEG a PNG, and a small file can hold a very large bitmap.
    static func imagesAreJudgedByTheirOwnHeader() {
        func type(of data: Data?) -> String? {
            data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
                .flatMap { CGImageSourceGetType($0) as String? }
        }
        let png = encoded(.png, edge: 8, depth: 8)
        expect(!png.isEmpty && ClipboardManager.storablePNG(from: png) == png, "a PNG is kept byte for byte")
        let jpeg = encoded(.jpeg, edge: 8, depth: 8)
        expect(type(of: jpeg) == UTType.jpeg.identifier, "a JPEG to offer as a PNG")
        expect(type(of: ClipboardManager.storablePNG(from: jpeg)) == UTType.png.identifier, "is re-encoded")
        expect(ClipboardManager.storablePNG(from: Data("not an image".utf8)) == nil, "anything else is refused")

        let deep = encoded(.tiff, edge: 4096, depth: 16)
        expect((1...ClipboardManager.maxImageBytes).contains(deep.count), "a 16-bit TIFF compresses well")
        expect(ClipboardManager.storablePNG(from: deep) == nil, "but is refused for its 128 MiB of pixels")
        let shallow = encoded(.tiff, edge: 4096, depth: 8)
        expect(type(of: ClipboardManager.storablePNG(from: shallow)) == UTType.png.identifier, "8-bit fits")
    }

    /// A blank square, LZW-compressed where the format allows it.
    static func encoded(_ type: UTType, edge: Int, depth: Int) -> Data {
        let data = NSMutableData()
        guard
            let context = CGContext(
                data: nil, width: edge, height: edge, bitsPerComponent: depth, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    | (depth == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)),
            let image = context.makeImage(),
            let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
        else { return Data() }
        let options = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : Data()
    }

    static func richTextCapture() {
        withScratch { dir in
            let store = ClipboardStore(directory: dir)
            let settings = AppSettings()
            let manager = ClipboardManager(store: store, settings: settings)
            let pb = board()
            let html = "<head><style>bad</style></head><p>Tea &amp; <b>milk</b></p>"
                + "<p>😀<script>bad</script><br>next</p>"
            pb.setData(Data(html.utf8), forType: .html)
            manager.capture(pb, sourceBundleID: "test.app")
            expect(store.items.first?.text == "Tea & milk\n😀\nnext", "HTML yields visible text")
            pb.clearContents()
            pb.setData(Data(#"{\rtf1\ansi This is \b bold\b0 .}"#.utf8), forType: .rtf)
            manager.capture(pb, sourceBundleID: nil)
            expect(store.items.first?.text == "This is bold.", "RTF yields text")
            pb.clearContents()
            pb.setData(Data("<b>hidden</b>".utf8), forType: .html)
            pb.setString("plain", forType: .string)
            manager.capture(pb, sourceBundleID: nil)
            expect(store.items.first?.text == "plain", "plain text wins")
            pb.clearContents()
            pb.setData(Data("<b>secret</b>".utf8), forType: .html)
            settings.clipboardDisabledApps = ["test.app"]
            manager.capture(pb, sourceBundleID: "test.app")
            pb.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
            manager.capture(pb, sourceBundleID: nil)
            pb.clearContents()
            pb.setData(Data(String(repeating: "<p> </p>", count: 50_000).utf8), forType: .html)
            manager.capture(pb, sourceBundleID: nil)
            _ = Paster.copyString("self", to: pb)
            manager.capture(pb, sourceBundleID: nil)
            expect(store.items.count == 3, "excluded, sensitive, huge and internal copies are skipped")
        }
    }

    static func formattingSurvivesTheRoundTrip() {
        withScratch { dir in
            let store = ClipboardStore(directory: dir)
            let manager = ClipboardManager(store: store, settings: AppSettings())
            let rtf = Data(#"{\rtf1\ansi \b bold\b0 }"#.utf8), html = Data("<b>bold</b>".utf8)
            let source = board(), target = board()
            defer { [source, target].forEach { $0.releaseGlobally() } }
            source.setString("bold", forType: .string)
            source.setData(rtf, forType: .rtf)
            source.setData(html, forType: .html)
            manager.capture(source, sourceBundleID: nil)
            guard let item = store.items.first else { return fail("captured") }

            expect(Paster.write(item, store: store, to: target), "a formatted clip publishes")
            expect(target.pasteboardItems?.count == 1, "as one item")
            let entry = target.pasteboardItems?.first
            expect(entry?.string(forType: .string) == "bold", "with its text")
            expect(entry?.data(forType: .rtf) == rtf && entry?.data(forType: .html) == html,
                "and both flavors byte for byte")
            expect(entry?.types.contains(ClipboardManager.internalType) == true, "still marked as ours")

            for plain in [Paster.copyString, Paster.copyPlainText] {
                expect(plain(item.plainText ?? "", target), "plain text publishes")
                expect(target.string(forType: .string) == "bold", "with the text")
                expect(target.availableType(from: [.rtf, .html]) == nil, "and no formatting")
            }
            guard let edited = try? store.updateText("bolder", of: item) else { return fail("edited") }
            expect(Paster.write(edited, store: store, to: target), "an edited clip publishes")
            expect(target.availableType(from: [.rtf, .html]) == nil, "without its old formatting")

            source.clearContents()
            source.setData(html, forType: .html)
            manager.capture(source, sourceBundleID: nil)
            expect(
                store.items.first.flatMap(store.richContent)?.html == html,
                "a copy with no plain text of its own keeps its formatting too")
        }
    }

    static func formattingIsKeptWholeOrNotAtAll() {
        withScratch { dir in
            let store = ClipboardStore(directory: dir)
            let manager = ClipboardManager(store: store, settings: AppSettings())
            let pb = board()
            defer { pb.releaseGlobally() }
            let limit = 262_144
            pb.setString("sized", forType: .string)
            pb.setData(Data(count: limit + 1), forType: .rtf)
            pb.setData(Data(count: limit), forType: .html)
            manager.capture(pb, sourceBundleID: nil)
            let rich = store.items.first.flatMap(store.richContent)
            expect(store.items.first?.text == "sized", "oversized formatting costs no text")
            expect(rich?.rtf == nil, "one byte over the cap drops the flavor whole")
            expect(rich?.html?.count == limit, "while the other keeps every byte it is allowed")

            let items = ["one", "two"].map { word in
                let item = NSPasteboardItem()
                item.setString(word, forType: .string)
                item.setData(Data("<b>\(word)</b>".utf8), forType: .html)
                return item
            }
            pb.clearContents()
            pb.writeObjects(items)
            manager.capture(pb, sourceBundleID: nil)
            expect(store.items.first?.text == "one\ntwo", "several items are one text")
            expect(
                store.items.first.flatMap(store.richContent) == nil,
                "which the first item's formatting would cut short")
        }
    }

    static func editEntry() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ClipboardStore(directory: dir)
        store.addText("old", sourceBundleID: "sample")
        let draft = ClipboardEditState("  ")
        expect(!draft.canSave, "cannot save an empty draft")
        draft.text = String(repeating: "a", count: ClipboardStore.maxTextLength + 1)
        expect(!draft.canSave, "no silent truncation")
        draft.text = "edited\ntext"
        expect(draft.canSave, "multiple lines allowed")
        guard let item = try store.updateText(draft.text, of: store.items[0]) else {
            return fail("edit saved")
        }
        let pb = board()
        expect(Paster.copy(item, store: store, to: pb), "edited clipboard publishes")
        let manager = ClipboardManager(store: store, settings: AppSettings())
        manager.capture(pb, sourceBundleID: nil)
        expect(pb.string(forType: .string) == draft.text && store.items.count == 1,
            "editing does not add another entry")
    }

    static func pasteDelivery() async {
        enum Scenario: CaseIterable {
            case ok, inPlace, activating, missing, denied, revoked, changed, replaced, unfocused
            case refused, timeout, failedPost, inPlaceNoTarget, inPlaceBlurred
        }
        for scenario in Scenario.allCases {
            let pb = board()
            Paster.copyString("original", to: pb)
            let original = pb.changeCount
            let app = NSRunningApplication.current
            var checks = 0
            var reads = 0
            var posts: [pid_t] = []
            var prompts: [Bool] = []
            let result: (Bool, Int) = await withCheckedContinuation { continuation in
                Paster.pasteContents(
                    into: scenario == .missing ? nil : app,
                    delivery: [.inPlace, .inPlaceNoTarget, .inPlaceBlurred].contains(scenario) ? .inPlace : .activate,
                    on: pb,
                    frontmost: {
                        reads += 1
                        if scenario == .timeout || scenario == .refused { return nil }
                        if scenario == .activating && reads < 3 { return nil }
                        if scenario == .inPlaceNoTarget { return nil }
                        if (scenario == .unfocused || scenario == .inPlaceBlurred) && reads > 1 { return nil }
                        return app
                    },
                    activate: { _ in scenario != .refused },
                    isCurrent: { _ in
                        checks += 1
                        return scenario != .replaced || checks == 1
                    },
                    canPost: { _, prompt in
                        prompts.append(prompt)
                        if scenario == .changed { Paster.copyString("changed", to: pb) }
                        return scenario != .denied && (scenario != .revoked || prompt)
                    },
                    post: { pid in
                        posts.append(pid)
                        return scenario != .failedPost
                    },
                    completion: { continuation.resume(returning: ($0, $1)) })
            }
            let success = [.ok, .inPlace, .activating].contains(scenario)
            expect(result.0 == success && result.1 == original, "\(scenario) reports original write")
            let expected = success || scenario == .failedPost ? [app.processIdentifier] : []
            expect(posts == expected, "\(scenario) posts only to intended process")
            if success { expect(prompts == [true, false], "recheck without prompting") }
        }
    }

    // MARK: - Harness

    static func board() -> NSPasteboard { NSPasteboard.withUniqueName() }

    static func withScratch(_ body: (URL) -> Void) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tinycast-pasteboard-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        body(dir)
    }

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passes += 1
        } else {
            fail(message)
        }
    }

    static func fail(_ message: String) {
        failures += 1
        print("FAIL: \(message)")
    }
}

// MARK: - Stubs for what the shipped sources reach that this harness does not exercise

@MainActor
final class AppSettings {
    var clipboardDisabledApps: Set<String> = []
}

enum Permissions {
    static func canControl(_ app: NSRunningApplication, prompt: Bool) -> Bool { false }
}

@MainActor
enum ASCIIKeyboardLayout {
    /// Characters by key code, one table per modifier state, standing in for the reader's layout.
    static var tables: [UInt32: [Int: String]] = [:]
    static func character(for keyCode: Int, modifiers: UInt32 = 0) -> String? {
        tables[modifiers]?[keyCode]
    }
}

final class NotificationToken {
    init(_ observer: Any, center: NotificationCenter) {}
}
