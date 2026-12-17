import AppKit
import Carbon.HIToolbox

@MainActor
enum Paster {
    enum Delivery {
        case activate, inPlace
    }

    @discardableResult
    static func copy(
        _ item: ClipboardItem, store: ClipboardStore, to pb: NSPasteboard = .general
    ) -> Bool {
        guard write(item, store: store, to: pb) else { return false }
        store.promote(item)
        return true
    }

    @discardableResult
    static func copyPlainText(_ text: String, to pb: NSPasteboard = .general) -> Bool {
        pb.clearContents()
        return pb.setString(text, forType: .string)
    }

    @discardableResult
    static func copyString(_ text: String, to pb: NSPasteboard = .general) -> Bool {
        let entry = NSPasteboardItem()
        return entry.setString(text, forType: .string) && publish(entry, to: pb)
    }

    @discardableResult
    static func write(
        _ item: ClipboardItem, store: ClipboardStore, to pb: NSPasteboard = .general
    ) -> Bool {
        let entry = NSPasteboardItem()
        switch item.kind {
        case .text:
            guard let text = item.text else { return false }
            return copyString(text, to: pb)
        case .image:
            guard let url = store.imageURL(for: item),
                let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                entry.setData(data, forType: .png),
                entry.setData(url.dataRepresentation, forType: .fileURL)
            else { return false }
        case .file:
            guard let url = store.fileURL(for: item),
                FileManager.default.fileExists(atPath: url.path),
                entry.setData(url.dataRepresentation, forType: .fileURL),
                entry.setString(url.path, forType: .string)
            else { return false }
        }
        return publish(entry, to: pb)
    }

    private static func publish(_ entry: NSPasteboardItem, to pb: NSPasteboard) -> Bool {
        guard entry.setData(Data(), forType: ClipboardManager.internalType) else { return false }
        pb.clearContents()
        return pb.writeObjects([entry])
    }

    static func pasteContents(
        into target: NSRunningApplication?, delivery: Delivery,
        on board: NSPasteboard = .general,
        frontmost: @escaping @MainActor () -> NSRunningApplication? = {
            NSWorkspace.shared.frontmostApplication
        },
        activate: @MainActor (NSRunningApplication) -> Bool = { $0.activate() },
        isCurrent: @escaping @MainActor (NSRunningApplication) -> Bool = {
            !$0.isTerminated && $0 != .current
                && NSRunningApplication(processIdentifier: $0.processIdentifier) == $0
        },
        canPost: @escaping @MainActor (NSRunningApplication, Bool) -> Bool = {
            !IsSecureEventInputEnabled() && Permissions.canControl($0, prompt: $1)
        },
        post: @escaping @MainActor (pid_t) -> Bool = postCommandV,
        completion: @escaping @MainActor (Bool, Int) -> Void
    ) {
        let count = board.changeCount
        let initial = frontmost()
        let canActivate = delivery == .activate && (initial == nil || initial == .current)
        guard let app = target, isCurrent(app), initial == app || canActivate,
            canPost(app, true), board.changeCount == count
        else { return completion(false, count) }
        if initial != app {
            guard frontmost() == initial, activate(app) else { return completion(false, count) }
        }
        Task {
            let deadline = ContinuousClock.now + .milliseconds(350)
            var ready = initial == app
            repeat {
                // Let the palette relinquish key status before the receiving app handles ⌘V.
                try? await Task.sleep(for: .milliseconds(ready || delivery == .inPlace ? 50 : 15))
                guard board.changeCount == count, isCurrent(app) else {
                    return completion(false, count)
                }
                let front = frontmost()
                if delivery == .inPlace {
                    guard front == initial else { return completion(false, count) }
                    break
                }
                if front == app {
                    if ready { break }
                    ready = true
                } else if ready || (front != nil && front != initial) {
                    return completion(false, count)
                }
                guard ContinuousClock.now < deadline else { return completion(false, count) }
            } while true
            guard canPost(app, false), board.changeCount == count, isCurrent(app),
                frontmost() == (delivery == .activate ? app : initial)
            else { return completion(false, count) }
            completion(post(app.processIdentifier), count)
        }
    }

    private static func postCommandV(toPid pid: pid_t) -> Bool {
        guard !IsSecureEventInputEnabled() else { return false }
        let source = CGEventSource(stateID: .combinedSessionState)
        let key = CGKeyCode(kVK_ANSI_V)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }
}
