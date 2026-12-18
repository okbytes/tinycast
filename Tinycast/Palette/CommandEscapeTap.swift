import AppKit
import Carbon.HIToolbox

@MainActor
final class CommandEscapeTap {
    typealias Installer = KeyEventTap.Installer

    private let installer: Installer
    private let onChord: @MainActor @Sendable () -> Void
    private var session: KeyEventTap?

    init(installer: Installer = .hid, onChord: @escaping @MainActor @Sendable () -> Void) {
        self.installer = installer
        self.onChord = onChord
    }

    isolated deinit {
        session?.stop()
    }

    nonisolated static func isChord(keyCode: Int64, flags: CGEventFlags) -> Bool {
        keyCode == Int64(kVK_Escape)
            && flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
                == .maskCommand
    }

    func enable() {
        guard session?.isActive != true else { return }
        let tap = KeyEventTap(
            installer: installer, mask: 1 << CGEventType.keyDown.rawValue, locations: [.cghidEventTap]
        ) { [onChord] type, event in
            guard type == .keyDown,
                Self.isChord(keyCode: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags)
            else { return .pass }
            return .trigger(onChord)
        }
        session = tap
        tap.start(name: "com.tinycast.command-escape")
    }

    func disable() {
        session?.stop()
        session = nil
    }
}
