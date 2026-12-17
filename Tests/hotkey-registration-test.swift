import AppKit
import Carbon.HIToolbox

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
        precondition(manager.recordingConflict(binding, for: action) == "Used by macOS")
        center.isPaused = false
        precondition(manager.registrationFailure(for: action) == "Used by macOS")
        keyboard.symbolic = []
        keyboard.occupied.insert(chord)
        precondition(manager.recordingConflict(binding, for: action) == "Used by another app")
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
    }

    static func wait(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(1)
        while !condition() && ContinuousClock.now < deadline { await Task.yield() }
        precondition(condition())
    }
}
