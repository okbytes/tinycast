import AppKit

@MainActor
final class ClipboardManager {
    /// Marker we attach to the pasteboard when *we* write to it, so polling ignores our own pastes.
    static let internalType = NSPasteboard.PasteboardType("com.tinycast.internal")

    /// Markers put on secret copies by password managers, browsers and the OS.
    static let sensitiveTypes: Set<NSPasteboard.PasteboardType> = [
        .init("org.nspasteboard.ConcealedType"),
        .init("org.nspasteboard.TransientType"),
        .init("com.apple.is-sensitive")
    ]

    private let store: ClipboardStore
    private let settings: AppSettings
    private var timer: Timer?
    private var sessionTokens: [NotificationToken] = []
    private var lastChangeCount = 0
    private var isCapturing = false

    init(store: ClipboardStore, settings: AppSettings) {
        self.store = store
        self.settings = settings
    }

    // Isolated so teardown can touch the main-actor timer; the poll block is already weak.
    isolated deinit {
        timer?.invalidate()
    }

    func start() {
        guard !isCapturing else { return }
        isCapturing = true
        installSessionObservers()
        startPolling()
    }

    /// Turning the feature off: the poller, the observers and the drain all go with it.
    func stop() {
        isCapturing = false
        sessionTokens = []
        stopPolling()
    }

    // Fast user switching: another session's clipboard isn't ours, so stop waking up for it.
    private func installSessionObservers() {
        guard sessionTokens.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        sessionTokens = [
            NotificationToken(
                center.addObserver(
                    forName: NSWorkspace.sessionDidResignActiveNotification, object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.stopPolling() }
                }, center: center),
            NotificationToken(
                center.addObserver(
                    forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.startPolling() }
                }, center: center)
        ]
    }

    // Re-baselining first is what stops a clip made in another session reading as new on resume.
    private func startPolling() {
        guard isCapturing, timer == nil else { return }
        lastChangeCount = NSPasteboard.general.changeCount
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    // Drain first: the real copy must reach history before we overwrite the pasteboard.
    func prepareForTinycastPasteboardMutation() {
        guard isCapturing else { return }
        poll()
    }

    /// A Finder select-all must not insert ten thousand rows on one poll tick.
    nonisolated static let maxCapturedFiles = 32

    /// Reclaimable roots, without the `/private` that `resolvingSymlinksInPath` strips.
    nonisolated static let volatileRoots = [
        "/tmp/", "/var/tmp/", "/var/folders/", NSHomeDirectory() + "/Library/Caches/"
    ]

    /// Another app's container is closed to us, so a copy it stages there beside pixels is scratch.
    nonisolated static func volatileRoots(
        on pasteboard: NSPasteboard, copiedFrom bundleID: String?,
        containers: String = NSHomeDirectory() + "/Library/Containers/",
        roots: [String] = volatileRoots
    ) -> [String] {
        guard let bundleID, pasteboard.availableType(from: [.png, .tiff]) != nil else { return roots }
        return roots + [containers + bundleID + "/"]
    }

    /// Both parameters are injected environment facts, so a harness can drive its own scratch.
    nonisolated static func fileURLs(
        on pasteboard: NSPasteboard, volatileRoots roots: [String] = volatileRoots
    ) -> [String]? {
        let durable = PasteboardFiles.urls(on: pasteboard, limit: maxCapturedFiles) {
            isDurable($0, roots: roots)
        }
        // Nil rather than empty, so a copied `http` URL falls through and stays a link.
        guard !durable.isEmpty else { return nil }
        // Reversed on insert, so the first file copied ends up leading the history.
        return durable.map(\.standardizedFileURL.path).reversed()
    }

    /// An app that stages a temp file beside better inline content must keep the inline content.
    nonisolated private static func isDurable(_ url: URL, roots: [String]) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        var path = url.resolvingSymlinksInPath().path
        if path.hasPrefix("/private/") { path.removeFirst("/private".count) }
        return !roots.contains { path.hasPrefix($0) }
    }

    private func poll() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChangeCount else { return }
        lastChangeCount = pb.changeCount

        capture(pb, sourceBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    func capture(_ pb: NSPasteboard, sourceBundleID: String?) {
        if pb.types?.contains(Self.internalType) == true { return }

        // Never record secrets: skip copies tagged sensitive by any of the marker owners.
        if let types = pb.types, !Set(types).isDisjoint(with: Self.sensitiveTypes) { return }

        if let sourceBundleID, settings.clipboardDisabledApps.contains(sourceBundleID) { return }

        // Ahead of the text branch: Finder puts the file's *name* on `.string` beside its URL.
        let roots = Self.volatileRoots(on: pb, copiedFrom: sourceBundleID)
        if let paths = Self.fileURLs(on: pb, volatileRoots: roots) {
            store.addFiles(paths, sourceBundleID: sourceBundleID)
            return
        }

        if let text = pb.string(forType: .string),
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            guard text.count <= ClipboardStore.maxTextLength else { return }
            store.addText(text, sourceBundleID: sourceBundleID)
            return
        }

        if let type = pb.availableType(from: [.png, .tiff]), let data = pb.data(forType: type) {
            let isPNG = type == .png
            let store = store
            let capture = store.captureGeneration
            // A big TIFF→PNG re-encode can take 100ms+, so keep the poll off that path.
            Task.detached(priority: .utility) {
                let png =
                    isPNG
                    ? data
                    : NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
                guard let png else { return }
                _ = await store.addImage(png, sourceBundleID: sourceBundleID, capture: capture)
            }
            return
        }

        guard let text = Self.richText(on: pb), text.count <= ClipboardStore.maxTextLength,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        store.addText(text, sourceBundleID: sourceBundleID)
    }

    private static func richText(on board: NSPasteboard) -> String? {
        let limit = 256 * 1024
        if let data = board.data(forType: .rtf), data.count <= limit,
            let text = NSAttributedString(rtf: data, documentAttributes: nil)?.string, !text.isEmpty
        {
            return text
        }
        // WebKit's HTML importer can load remote resources from an untrusted copy.
        guard let data = board.data(forType: .html), data.count <= limit,
            let html = String(data: data, encoding: .utf8),
            html.range(of: "<!ENTITY", options: .caseInsensitive) == nil,
            let document = try? XMLDocument(
                xmlString: html, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]),
            let root = document.rootElement()
        else { return nil }
        var text = ""
        appendText(of: root, to: &text, depth: 0)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func appendText(of node: XMLNode, to text: inout String, depth: Int) {
        guard depth < 128 else { return }
        if node.kind == .text {
            text += node.stringValue ?? ""
            return
        }
        guard node.kind == .element, let tag = node.localName?.lowercased(),
            !["head", "script", "style", "template", "noscript"].contains(tag)
        else { return }
        if tag == "br" {
            text += "\n"
            return
        }
        let block = ["p", "div", "li", "tr", "pre", "blockquote", "h1", "h2", "h3"].contains(tag)
        if block && !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        for child in node.children ?? [] { appendText(of: child, to: &text, depth: depth + 1) }
        if block && !text.hasSuffix("\n") { text += "\n" }
    }
}
