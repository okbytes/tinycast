import AppKit
import Carbon.HIToolbox
import Synchronization

@MainActor
@Observable
final class SystemShortcutTap: HealthCheckable {
    struct Target: Equatable, Sendable {
        let action: HotKeyAction
        let recording: Bool
    }

    private struct Matcher {
        var targets: [KeyShortcut: Target] = [:]
        var swallowed: Set<Int> = []
        var globe = false

        mutating func handle(
            _ type: CGEventType, event: CGEvent,
            trigger: @escaping @MainActor @Sendable (KeyShortcut, Target) -> Void
        ) -> KeyEventTap.Response {
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            if type == .flagsChanged {
                if code == kVK_Function { globe = event.flags.contains(.maskSecondaryFn) }
                return .pass
            }
            // Modifiers can lift before the main key. Pair the release by keycode alone.
            if type == .keyUp { return swallowed.remove(code) != nil ? .swallow : .pass }
            guard type == .keyDown else { return .pass }
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
                return swallowed.contains(code) ? .swallow : .pass
            }
            swallowed.remove(code)
            var flags = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))
            if !globe, KeyShortcut.isFunctionKey(code) || (kVK_Help...kVK_UpArrow).contains(code) {
                flags.remove(.function)
            }
            guard let chord = KeyShortcut(keyCode: code, modifierFlags: flags),
                let target = targets[chord]
            else { return .pass }
            swallowed.insert(code)
            return .trigger { trigger(chord, target) }
        }
    }

    @ObservationIgnored weak var healthTicker: HealthTicker?
    @ObservationIgnored var onTrigger: ((KeyShortcut, Target) -> Void)?
    @ObservationIgnored private var tap: KeyEventTap?
    private let matcher = Mutex(Matcher())
    private let installer: KeyEventTap.Installer
    private let trusted: () -> Bool
    private(set) var unavailable = false
    private(set) var targets: [KeyShortcut: Target] = [:]
    private(set) var emojiFallbackID: UUID?
    @ObservationIgnored var helperActive: () -> Bool = { false }

    init(installer: KeyEventTap.Installer = .hid, trusted: @escaping () -> Bool = AXIsProcessTrusted) {
        self.installer = installer
        self.trusted = trusted
    }

    isolated deinit { tap?.stop() }

    func update(_ targets: [KeyShortcut: Target]) {
        guard self.targets != targets else { return }
        if self.targets[.emojiAndSymbols] != targets[.emojiAndSymbols] { emojiFallbackID = nil }
        self.targets = targets
        matcher.withLock { $0.targets = targets }
        if targets.isEmpty {
            healthTicker?.unsubscribe(self)
            tap?.stop()
            tap = nil
            unavailable = false
        } else {
            healthTicker?.subscribe(self)
            healthCheck()
        }
    }

    func receiveEmojiShortcut(_ id: UUID) {
        guard id == emojiFallbackID, let target = targets[.emojiAndSymbols] else { return }
        onTrigger?(.emojiAndSymbols, target)
    }

    func healthCheck() {
        guard !targets.isEmpty else { return }
        if let tap, tap.isActive {
            guard let location = tap.location else { return }
            if unavailable { unavailable = false }
            // WindowServer can handle Emoji & Symbols before a session tap sees Space.
            if location == .cgSessionEventTap {
                enableEmojiFallback()
            } else if emojiFallbackID != nil {
                emojiFallbackID = nil
            }
            return
        }
        let canInstall = trusted()
        if tap != nil || !canInstall {
            if !unavailable { unavailable = true }
            enableEmojiFallback()
        }
        guard canInstall else { return }
        matcher.withLock {
            $0.swallowed = []
            $0.globe = false
        }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        let tap = KeyEventTap(
            installer: installer, mask: mask, locations: [.cghidEventTap, .cgSessionEventTap]
        ) { [weak self] type, event in
            guard let self else { return .pass }
            return matcher.withLock { state in
                state.handle(type, event: event) { [weak self] chord, target in
                    guard let self, targets[chord] == target else { return }
                    onTrigger?(chord, target)
                }
            }
        }
        self.tap = tap
        tap.start(name: "com.tinycast.system-shortcuts")
    }

    private func enableEmojiFallback() {
        if targets[.emojiAndSymbols] != nil, emojiFallbackID == nil { emojiFallbackID = UUID() }
    }
}
