import AppKit
import Carbon.HIToolbox
import Synchronization

private final class OverrideKeyboard: Sendable {
    private struct State: @unchecked Sendable {
        var port: CFMachPort?
        var callback: CGEventTapCallBack?
        var context: UnsafeMutableRawPointer?
        var locations: [CGEventTapLocation] = []
        var enables = 0
    }

    private let state = Mutex(State())
    var ready: Bool { state.withLock { $0.port.map(CFMachPortIsValid) == true } }
    var enables: Int { state.withLock { $0.enables } }
    var locations: [CGEventTapLocation] { state.withLock { $0.locations } }

    var installer: KeyEventTap.Installer {
        .init(
            create: { [self] location, placement, options, mask, callback, context in
                precondition(placement == .headInsertEventTap && options == .defaultTap)
                for type in [CGEventType.keyDown, .keyUp, .flagsChanged] {
                    precondition(mask & (1 << type.rawValue) != 0)
                }
                return state.withLock {
                    $0.locations.append(location)
                    guard location == .cgSessionEventTap else { return nil }
                    var info = CFMachPortContext()
                    $0.port = CFMachPortCreate(nil, { _, _, _, _ in }, &info, nil)
                    $0.callback = callback
                    $0.context = context
                    return $0.port
                }
            },
            enable: { [self] _, enabled in
                if enabled { state.withLock { $0.enables += 1 } }
            })
    }

    func send(
        _ type: CGEventType, _ flags: CGEventFlags = [.maskControl, .maskCommand],
        repeatKey: Bool = false, code: Int = kVK_Space
    ) -> Bool {
        let record = state.withLock { $0 }
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: type == .keyDown)!
        event.flags = flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
        let proxy = OpaquePointer(Unmanaged.passUnretained(record.port!).toOpaque())
        return record.callback!(proxy, type, event, record.context) == nil
    }
}

@MainActor
@Observable
private final class Switches {
    var enabled = false
    var visible = true
}

@MainActor
private final class Keyboard {
    var occupied: Set<KeyShortcut> = []
    var symbolic: Set<KeyShortcut> = []
    var registrations: [EventHotKeyRef: KeyShortcut] = [:]
    var port: CFMachPort?
    var listening = false
    var refuse = false
    var installs = 0

    var center: HotKeyCenter {
        HotKeyCenter(backend: .init(
            symbolic: { self.symbolic },
            register: { shortcut, id in
                if self.occupied.contains(shortcut) { return (OSStatus(eventHotKeyExistsErr), nil) }
                let token = EventHotKeyRef(bitPattern: Int(id.id) + 1)!
                self.registrations[token] = shortcut
                return (noErr, token)
            },
            unregister: { self.registrations[$0] = nil }))
    }

    var monitor: ModifierTapMonitor {
        ModifierTapMonitor(installer: .init(
            create: { mask, _, _ in
                for button in [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
                    precondition(mask & (1 << button.rawValue) != 0)
                }
                var context = CFMachPortContext()
                self.port = CFMachPortCreate(nil, { _, _, _, _ in }, &context, nil)
                self.installs += 1
                return self.port
            },
            enable: { _, enabled in self.listening = enabled && !self.refuse },
            isEnabled: { _ in self.listening }))
    }
}

@main
@MainActor
struct HotKeyRegistrationTests {
    static func main() async throws {
        let suite = "com.tinycast.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let keyboard = Keyboard()
        let center = keyboard.center
        let monitor = keyboard.monitor
        let manager = HotKeyManager(defaults: defaults, center: center, monitor: monitor)
        let switches = Switches()
        let action = HotKeyAction.windowCommand(id: .maximize)
        let other = HotKeyAction.command(.clipboardHistory)
        let chord = KeyShortcut(carbonKeyCode: 12, carbonModifiers: cmdKey | controlKey)
        let binding = HotKeyBinding.combo(chord)
        let encoded = try JSONEncoder().encode(binding)
        defaults.set(String(data: encoded, encoding: .utf8), forKey: action.defaultsKey)
        manager.allowsAction = { _ in switches.enabled }
        manager.start()
        manager.setBinding(.doubleGlobe, for: other)
        precondition(keyboard.registrations.isEmpty && keyboard.installs == 0)
        switches.enabled = true
        await wait { keyboard.registrations.count == 1 && keyboard.listening }
        let registered = keyboard.registrations
        switches.visible = false
        await Task.yield()
        precondition(keyboard.registrations == registered && keyboard.listening)
        precondition(manager.recordingConflict(binding, for: action) == nil)
        precondition(manager.recordingConflict(binding, for: other) != nil)

        center.isPaused = true
        precondition(keyboard.registrations.isEmpty)
        keyboard.symbolic.insert(chord)
        precondition(manager.recordingConflict(binding, for: action) == .system(chord))
        center.isPaused = false
        precondition(manager.registrationFailure(for: action) == "Used by macOS")
        keyboard.symbolic = []
        keyboard.occupied.insert(chord)
        precondition(manager.recordingConflict(binding, for: action) == .blocked(binding, "Used by another app"))
        center.isPaused = true
        center.isPaused = false
        precondition(manager.registrationFailure(for: action) == "Used by another app")
        keyboard.occupied = []
        precondition(manager.recordingConflict(binding, for: action) == nil && keyboard.registrations.isEmpty)
        center.isPaused = true
        center.isPaused = false
        precondition(manager.registrationFailure(for: action) == nil && keyboard.registrations.count == 1)

        monitor.healthCheck()
        precondition(keyboard.installs == 1)
        CFMachPortInvalidate(keyboard.port!)
        monitor.healthCheck()
        precondition(keyboard.installs == 2 && keyboard.listening)
        keyboard.listening = false
        monitor.healthCheck()
        precondition(keyboard.installs == 2 && keyboard.listening)
        keyboard.refuse = true
        keyboard.listening = false
        monitor.healthCheck()
        precondition(manager.registrationFailure(for: other) != nil)
        keyboard.refuse = false
        monitor.healthCheck()
        precondition(keyboard.installs == 3 && manager.registrationFailure(for: other) == nil)

        switches.enabled = false
        await wait { keyboard.registrations.isEmpty && !keyboard.listening }
        precondition(manager.binding(for: action) == binding)
        precondition(manager.binding(for: other) == .doubleGlobe)
        switches.enabled = true
        await wait { keyboard.registrations.count == 1 && keyboard.listening }
        manager.setBinding(nil, for: action)
        manager.setBinding(.modifier(.leftControl), for: other)
        precondition(manager.remappedKeyConflict(.leftControl) != nil)
        precondition(manager.remappedKeyConflict(.rightControl) == nil)
        manager.setBinding(nil, for: other)
        precondition(keyboard.registrations.isEmpty && !keyboard.listening)
        await testOverride(defaults, keyboard)
    }

    private static func testOverride(_ defaults: UserDefaults, _ keyboard: Keyboard) async {
        let source = OverrideKeyboard()
        let tap = SystemShortcutTap(installer: source.installer, trusted: { true })
        let manager = HotKeyManager(defaults: defaults, center: keyboard.center, systemTap: tap)
        let emoji = HotKeyAction.command(.searchEmoji)
        var commands: [CommandID] = []
        manager.onRunCommand = { commands.append($0) }
        manager.start()
        manager.recordingAction = emoji
        await wait { source.ready }
        precondition(source.locations == [.cghidEventTap, .cgSessionEventTap])
        precondition(source.send(.keyDown))
        await wait { manager.capture.conflict == .system(.emojiAndSymbols) }
        precondition(source.send(.keyDown, repeatKey: true))
        precondition(source.send(.keyUp, []))
        await Task.yield()
        precondition(manager.binding(for: emoji) == nil && manager.recordingAction == emoji)
        precondition(source.send(.keyDown))
        await wait { manager.recordingAction == nil }
        precondition(source.send(.keyUp))
        precondition(manager.binding(for: emoji) == .systemOverride(.emojiAndSymbols))
        precondition(commands.isEmpty && keyboard.registrations.isEmpty)
        precondition(manager.conflictOwner(of: .combo(.emojiAndSymbols), excluding: .togglePalette) != nil)
        await wait {
            tap.healthCheck()
            return tap.emojiFallbackID != nil && !tap.unavailable
        }
        precondition(!source.send(.keyDown, [.maskCommand, .maskControl, .maskShift]))
        precondition(!source.send(.keyDown, [.maskCommand, .maskControl, .maskSecondaryFn]))
        precondition(!source.send(.keyDown, [.maskCommand]))
        precondition(!source.send(.keyDown, code: kVK_ANSI_A))
        precondition(!source.send(.keyUp))
        precondition(!source.send(.tapDisabledByTimeout) && !source.send(.tapDisabledByUserInput))
        precondition(source.enables == 2)
        precondition(source.send(.keyDown, [.maskControl, .maskCommand, .maskAlphaShift]))
        precondition(source.send(.keyDown, [], repeatKey: true))
        precondition(source.send(.keyUp, []))
        await wait { commands == [.searchEmoji] }

        let fallback = SystemShortcutTap(trusted: { false })
        let restored = HotKeyManager(defaults: defaults, center: keyboard.center, systemTap: fallback)
        restored.onRunCommand = { commands.append($0) }
        restored.start()
        precondition(restored.binding(for: emoji) == .systemOverride(.emojiAndSymbols))
        precondition(restored.registrationFailure(for: emoji) != nil && keyboard.registrations.isEmpty)
        let id = fallback.emojiFallbackID!
        fallback.receiveEmojiShortcut(id)
        precondition(commands == [.searchEmoji, .searchEmoji])
        restored.setBinding(nil, for: emoji)
        fallback.receiveEmojiShortcut(id)
        precondition(fallback.emojiFallbackID == nil && commands.count == 2)
        let alternate = KeyShortcut(carbonKeyCode: kVK_ANSI_A, carbonModifiers: controlKey | cmdKey)
        keyboard.symbolic.insert(alternate)
        manager.recordingAction = .togglePalette
        precondition(source.send(.keyDown, code: kVK_ANSI_A))
        precondition(source.send(.keyUp, code: kVK_ANSI_A))
        await wait { manager.capture.conflict == .system(alternate) }
        manager.recordingAction = nil
        precondition(!source.send(.keyDown, code: kVK_ANSI_A) && manager.binding(for: .togglePalette) == nil)
        precondition(source.send(.keyDown))
        manager.setBinding(nil, for: emoji)
        await wait { !source.ready }
        precondition(commands.count == 2 && tap.targets.isEmpty && defaults.string(forKey: emoji.defaultsKey) == nil)
    }

    static func wait(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(1)
        while !condition() && ContinuousClock.now < deadline { await Task.yield() }
        precondition(condition())
    }
}
