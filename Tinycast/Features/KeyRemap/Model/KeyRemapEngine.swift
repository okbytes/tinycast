import Foundation

/// Built-in keyboard input → virtual keyboard reports. See docs/features/key-remap.md#the-engine.
struct KeyRemapEngine {
    /// How long Caps Lock may be held alone and still be a tap.
    static let tapWindow: TimeInterval = 0.25
    /// H J K L, by position, as Caps Lock turns them into ← ↓ ↑ →.
    private static let arrows: [UInt16: HIDUsage] = [
        0x0B: .leftArrow, 0x0D: .downArrow, 0x0E: .upArrow, 0x0F: .rightArrow
    ]

    struct Input: Sendable {
        let usage: HIDUsage
        let isPressed: Bool
        /// Monotonic seconds; only differences are read.
        let time: TimeInterval
    }

    private enum CapsLock: Equatable {
        case up
        /// Down, alone so far, and nothing sent: it may still be a tap.
        case undecided(since: TimeInterval)
        case holdingModifier
        /// Its modifier is lifted, so an arrow goes out bare, until another key wants it back.
        case arrows
    }

    private(set) var configuration: KeyRemapConfiguration
    private let topRow: TopRowMap

    private var physicalModifiers: UInt8 = 0
    private var heldBindings: Set<UInt16> = []
    private var capsLock = CapsLock.up
    private var pressed: [VirtualHIDReport.Kind: [UInt16]] = [:]
    /// What each key went out as, so its release matches its press if fn or Caps Lock moves.
    private var sent: [UInt16: HIDUsage] = [:]
    private var globeHeld = false
    private var swallowedSpace = false
    private var lastSent: [VirtualHIDReport.Kind: VirtualHIDReport] = [:]

    init(configuration: KeyRemapConfiguration, topRow: TopRowMap) {
        self.configuration = configuration
        self.topRow = topRow
    }

    /// The reports to post, in order; empty when the input changes nothing the system can see.
    mutating func handle(_ input: Input, sendEmoji: () -> Bool = { false }) -> [VirtualHIDReport] {
        // A hold that outlived its window before this input was no tap, timer or not.
        var reports = settle(at: input.time)
        let usage = input.usage
        let isKey = usage.page == HIDUsage.keyboardPage
        guard let kind = Self.kind(forPage: usage.page), !isKey || usage.usage >= HIDUsage.firstKeyUsage
        else { return reports }
        if usage == .capsLock, configuration.capsLockModifiers != nil {
            return reports + handleCapsLock(isPressed: input.isPressed, at: input.time)
        }
        if input.isPressed { reports += endTap(for: usage) }
        if isKey, configuration.modifiers(for: usage.usage) != nil {
            if input.isPressed {
                heldBindings.insert(usage.usage)
            } else {
                heldBindings.remove(usage.usage)
            }
            return reports + changedReports()
        }
        if usage == .globe { globeHeld = input.isPressed }
        if usage == .space {
            if swallowedSpace {
                swallowedSpace = input.isPressed
                return reports
            }
            if input.isPressed, emojiModifiersHeld,
                pressed[.keyboard]?.contains(usage.usage) != true, sendEmoji()
            {
                swallowedSpace = true
                return reports
            }
        }
        if let bit = usage.modifierBit {
            physicalModifiers = input.isPressed ? physicalModifiers | bit : physicalModifiers & ~bit
        } else if isKey {
            handleKey(usage.usage, isPressed: input.isPressed)
        } else {
            update(kind, usage.usage, isPressed: input.isPressed)
        }
        return reports + changedReports()
    }

    private var emojiModifiersHeld: Bool {
        let sides = outputModifiers
        let modifiers = (sides | (sides >> 4)) & 0x0F
        typealias Bit = KeyRemapConfiguration.ModifierBit
        return !globeHeld && modifiers == (Bit.leftControl | Bit.leftCommand)
    }

    /// Lifts everything as a seize ends; keys still physically down are ignored on release.
    mutating func releaseAll() -> [VirtualHIDReport] {
        physicalModifiers = 0
        heldBindings = []
        capsLock = .up
        pressed = [:]
        sent = [:]
        globeHeld = false
        swallowedSpace = false
        return changedReports()
    }

    mutating func reconfigure(_ configuration: KeyRemapConfiguration) -> [VirtualHIDReport] {
        let reports = releaseAll()
        self.configuration = configuration
        return reports
    }

    // MARK: - Caps Lock

    /// When a lone Caps Lock stops being a tap; the worker calls `settle` then.
    var tapDeadline: TimeInterval? {
        guard case .undecided(let since) = capsLock else { return nil }
        return since + Self.tapWindow
    }

    mutating func settle(at time: TimeInterval) -> [VirtualHIDReport] {
        guard let tapDeadline, time >= tapDeadline else { return [] }
        capsLock = .holdingModifier
        return changedReports()
    }

    private mutating func handleCapsLock(isPressed: Bool, at time: TimeInterval) -> [VirtualHIDReport] {
        if isPressed {
            if capsLock == .up { capsLock = .undecided(since: time) }
            return []
        }
        let isTap = tapDeadline != nil
        capsLock = .up
        guard isTap else { return changedReports() }
        // A tap of an Escape the user is holding would release it out from under them.
        guard pressed[.keyboard]?.contains(HIDUsage.escape.usage) != true else { return [] }
        update(.escape, isPressed: true)
        let down = changedReports()
        update(.escape, isPressed: false)
        return down + changedReports()
    }

    /// Another key going down settles what Caps Lock holds, in reports of its own before the key.
    private mutating func endTap(for usage: HIDUsage) -> [VirtualHIDReport] {
        guard capsLock != .up else { return [] }
        if usage.page == HIDUsage.keyboardPage, Self.arrows[usage.usage] != nil {
            capsLock = .arrows
            return changedReports()
        }
        var reports: [VirtualHIDReport] = []
        if capsLock == .arrows {
            // ⇧ or ⌥ joins the arrows; only a key ends them.
            guard !isModifier(usage) else { return [] }
            for (key, arrow) in Self.arrows where sent[key] == arrow { update(arrow, isPressed: false) }
            reports = changedReports()
        }
        capsLock = .holdingModifier
        return reports + changedReports()
    }

    private func isModifier(_ usage: HIDUsage) -> Bool {
        usage.modifierBit != nil || usage == .globe
    }

    // MARK: - Keys

    private mutating func handleKey(_ key: UInt16, isPressed: Bool) {
        guard isPressed else {
            update(sent.removeValue(forKey: key) ?? .key(key), isPressed: false)
            return
        }
        let output: HIDUsage
        if capsLock == .arrows, let arrow = Self.arrows[key] {
            output = arrow
        } else if let action = topRow.actions[key], globeHeld == configuration.functionKeysAreStandard {
            // Act where the built-in keyboard's driver would, so the virtual one's never does.
            output = action
        } else {
            output = .key(key)
        }
        sent[key] = output
        update(output, isPressed: true)
    }

    // MARK: - Reports

    private static func kind(forPage page: UInt16) -> VirtualHIDReport.Kind? {
        switch page {
        case HIDUsage.keyboardPage: .keyboard
        case HIDUsage.consumerPage: .consumer
        case HIDUsage.appleVendorTopCasePage: .appleVendorTopCase
        case HIDUsage.appleVendorKeyboardPage: .appleVendorKeyboard
        case HIDUsage.genericDesktopPage: .genericDesktop
        default: nil
        }
    }

    private mutating func update(_ usage: HIDUsage, isPressed: Bool) {
        guard let kind = Self.kind(forPage: usage.page) else { return }
        update(kind, usage.usage, isPressed: isPressed)
    }

    private mutating func update(_ kind: VirtualHIDReport.Kind, _ usage: UInt16, isPressed: Bool) {
        var usages = pressed[kind] ?? []
        if isPressed {
            guard !usages.contains(usage), usages.count < VirtualHIDReport.keyCapacity else { return }
            usages.append(usage)
        } else {
            usages.removeAll { $0 == usage }
        }
        pressed[kind] = usages
    }

    private var outputModifiers: UInt8 {
        let capsLockBits = capsLock == .holdingModifier ? configuration.capsLockModifiers ?? 0 : 0
        return heldBindings.reduce(physicalModifiers | capsLockBits) { bits, usage in
            bits | (configuration.modifiers(for: usage) ?? 0)
        }
    }

    private func report(_ kind: VirtualHIDReport.Kind) -> VirtualHIDReport {
        let usages = pressed[kind] ?? []
        switch kind {
        case .keyboard: return .keyboard(modifiers: outputModifiers, keys: usages)
        case .consumer: return .consumer(usages)
        case .appleVendorTopCase: return .appleVendorTopCase(usages)
        case .appleVendorKeyboard: return .appleVendorKeyboard(usages)
        case .genericDesktop: return .genericDesktop(usages)
        }
    }

    private mutating func changedReports() -> [VirtualHIDReport] {
        VirtualHIDReport.Kind.allCases.compactMap { kind in
            let current = report(kind)
            guard current != (lastSent[kind] ?? .empty(kind)) else { return nil }
            lastSent[kind] = current
            return current
        }
    }
}
