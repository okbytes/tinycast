import Foundation

/// What the helper applies to the built-in keyboard. Crosses XPC, so it stays plain data.
struct KeyRemapConfiguration: Codable, Equatable, Sendable {
    /// One physical key that holds a set of modifiers down instead of acting as itself.
    struct Binding: Codable, Equatable, Sendable {
        /// The key's keyboard-page usage.
        var usage: UInt16
        /// HID modifier bits, Left Control at bit 0 through Right Command at bit 7.
        var modifiers: UInt8
    }

    var bindings: [Binding] = []
    /// What Caps Lock holds once it is no tap; nil leaves the key as macOS has it.
    var capsLockModifiers: UInt8?
    var emojiShortcutID: UUID?
    /// macOS's "Use F1, F2, etc. keys as standard function keys": flips the top row's fn layer.
    var functionKeysAreStandard = false

    static let off = KeyRemapConfiguration()

    var isOff: Bool { bindings.isEmpty && capsLockModifiers == nil }

    /// The left-side bits, which every consumer reads as fully pressed.
    enum ModifierBit {
        static let leftControl: UInt8 = 0x01
        static let leftShift: UInt8 = 0x02
        static let leftOption: UInt8 = 0x04
        static let leftCommand: UInt8 = 0x08
    }

    /// ⌃⌥⌘, plus ⇧ when asked.
    static func hyperModifiers(includesShift: Bool) -> UInt8 {
        ModifierBit.leftControl | ModifierBit.leftOption | ModifierBit.leftCommand
            | (includesShift ? ModifierBit.leftShift : 0)
    }

    static let mehModifiers = ModifierBit.leftControl | ModifierBit.leftOption | ModifierBit.leftShift

    func modifiers(for usage: UInt16) -> UInt8? {
        bindings.first { $0.usage == usage }?.modifiers
    }
}
