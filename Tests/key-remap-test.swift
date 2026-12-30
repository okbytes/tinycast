import Foundation

/// Expected bytes are written by hand from pqrs's packed structs, never produced by the encoder.
@main
struct KeyRemapTests {
    nonisolated(unsafe) static var failures = 0
    nonisolated(unsafe) static var passes = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func expect<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
        expect(actual == expected, "\(message) — got \(actual), want \(expected)")
    }

    static func main() throws {
        everyModifierKey()
        try mailboxSessions()
        wireFrames()
        frameDecoding()
        reportPacking()
        topRowParsing()
        engineChords()
        engineEmojiShortcut()
        engineCapsLockTap()
        engineCapsLockHold()
        engineCapsLockArrows()
        engineTopRow()
        engineRelease()
        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    // MARK: - Wire format

    static func everyModifierKey() {
        for usage in UInt16(0xE0)...0xE7 {
            for modifiers: UInt8 in [0x0F, 0x0D, 0x07] {
                var config = KeyRemapConfiguration.off
                config.bindings = [.init(usage: usage, modifiers: modifiers)]
                var engine = KeyRemapEngine(configuration: config, topRow: TopRowMap(actions: [:]))
                expect(engine.handle(key(usage, true)), [.keyboard(modifiers: modifiers, keys: [])], "chord")
                expect(engine.releaseAll(), [.keyboard(modifiers: 0, keys: [])], "restart lifts chord")
                expect(engine.handle(key(usage, false)), [], "late release is harmless")
            }
        }
    }

    static func mailboxSessions() throws {
        let mailbox = HelperMailbox()
        let session = mailbox.openSession()
        var config = KeyRemapConfiguration.off
        config.bindings = [.init(usage: 0xE0, modifiers: 7)]
        mailbox.apply(config, session: session)
        let start = mailbox.desired(after: 0)!
        expect(start.configuration.bindings, config.bindings, "a session's mapping reaches the worker")
        let later = mailbox.openSession()
        mailbox.apply(config, session: later)
        mailbox.closeSession(session)
        expect(mailbox.desired(after: 0)?.configuration.bindings, config.bindings,
            "closing a stale session preserves the active mapping")
        let report = KeyRemapHelperInterface.Status(seizedKeyboards: 1)
        let data = try JSONEncoder().encode(report)
        mailbox.publish(try JSONDecoder().decode(KeyRemapHelperInterface.Status.self, from: data))
        expect(mailbox.status, report, "XPC status round trip")
        mailbox.closeSession(later)
        expect(mailbox.desired(after: start.generation)?.configuration, .off, "owner closing releases")
    }

    static func wireFrames() {
        expect(VirtualHIDWireFormat.heartbeat, [0, 0, 0, 1, 0], "a heartbeat is a bare kind byte")
        expect(
            VirtualHIDWireFormat.response(id: 0x0102_0304_0506_0708),
            [0, 0, 0, 9, 5, 1, 2, 3, 4, 5, 6, 7, 8],
            "a response carries a big-endian request id and no body")

        let hyper = VirtualHIDReport.keyboard(modifiers: 0x0F, keys: [0x1A])
        let frame = VirtualHIDWireFormat.request(.postKeyboard, id: 1, payload: hyper.bytes)
        expect(frame.count, 4 + 1 + 8 + 2 + 1 + 67, "a keyboard post is header, id, version, kind, report")
        expect(
            Array(frame.prefix(17)), [0, 0, 0, 79, 4, 0, 0, 0, 0, 0, 0, 0, 1, 7, 0, 6, 1],
            "length and id are big-endian; protocol version 7 is little-endian")
        expect(Array(frame[17..<21]), [0x0F, 0, 0x1A, 0], "modifiers, reserved, then a 16-bit usage")

        expect(
            VirtualHIDWireFormat.keyboardParameters(vendorID: 0x05AC, productID: 0x024F, countryCode: 0),
            [0xAC, 0x05, 0, 0, 0, 0, 0, 0, 0x4F, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
            "keyboard parameters are three native 64-bit fields")
    }

    static func frameDecoding() {
        let push: [UInt8] = [0, 0, 0, 15, 4, 0, 0, 0, 0, 0, 0, 0, 7, 1, 1, 2, 0, 4, 1]
        var decoder = VirtualHIDWireFormat.FrameDecoder()
        let first = (try? decoder.append(push.prefix(6))) ?? []
        expect(first.isEmpty, "a split frame waits for the rest")
        let rest = (try? decoder.append(push.dropFirst(6) + VirtualHIDWireFormat.heartbeat)) ?? []
        expect(rest.map(\.kind), [.request, .heartbeat], "a joined frame and heartbeat both come out")
        expect(rest.first?.requestID, 7, "the status push keeps its request id for the reply")

        let statuses = VirtualHIDWireFormat.statuses(in: rest.first?.body ?? [])
        expect(statuses.map(\.0), [.driverActivated, .driverConnected, .keyboardReady], "status kinds")
        expect(statuses.map(\.1), [true, false, true], "status values")

        var broken = VirtualHIDWireFormat.FrameDecoder()
        expect(
            (try? broken.append([0, 0, 0, 0])) == nil,
            "a zero-length frame is a desync, not something to skip")
    }

    static func reportPacking() {
        let sizes = VirtualHIDReport.Kind.allCases.map { VirtualHIDReport.empty($0).bytes.count }
        expect(sizes, [67, 65, 65, 65, 65], "each report matches its packed struct's size")
        let ids = VirtualHIDReport.Kind.allCases.map { VirtualHIDReport.empty($0).bytes[0] }
        expect(ids, [1, 2, 3, 4, 7], "report ids match the driver's descriptor")
        expect(
            Array(VirtualHIDReport.consumer([0x221]).bytes.prefix(5)), [2, 0x21, 0x02, 0, 0],
            "consumer usages above 0xFF keep their high byte")
    }

    // MARK: - Top row

    static let builtInMap =
        "0x0007003a,0x00ff0005,0x0007003b,0x00ff0004,0x0007003c,0xff010010,0x0007003d,0x000c0221,"
        + "0x0007003e,0x000c00cf,0x0007003f,0x0001009b,0x00070040,0x000c00b4,0x00070041,0x000c00cd,"
        + "0x00070042,0x000c00b3,0x00070043,0x000c00e2,0x00070044,0x000c00ea,0x00070045,0x000c00e9"

    static func topRowParsing() {
        let map = TopRowMap(registryValue: builtInMap)
        expect(map.actions.count, 12, "all twelve F-keys parse")
        expect(map.actions[0x3A], HIDUsage(page: 0xFF, usage: 0x05), "F1 dims through the top case")
        expect(map.actions[0x3D], HIDUsage(page: 0x0C, usage: 0x221), "F4 is Spotlight")
        expect(map.actions[0x3F], HIDUsage(page: 0x01, usage: 0x9B), "F6 is Do Not Disturb")
        expect(TopRowMap(registryValue: "0x0007003a,garbage").actions.isEmpty, "a broken pair is skipped")
    }

    // MARK: - Engine

    static let rightCommand: UInt16 = 0xE7
    static let rightOption: UInt16 = 0xE6
    static let leftShift: UInt16 = 0xE1
    static let capsLock = HIDUsage.capsLock.usage
    static let w: UInt16 = 0x1A
    static let f12: UInt16 = 0x45

    static func engine(functionKeysAreStandard: Bool = false) -> KeyRemapEngine {
        let configuration = KeyRemapConfiguration(
            bindings: [
                .init(usage: rightCommand, modifiers: 0x0F),
                .init(usage: rightOption, modifiers: 0x07)
            ],
            capsLockModifiers: 0x01,
            functionKeysAreStandard: functionKeysAreStandard)
        return KeyRemapEngine(configuration: configuration, topRow: TopRowMap(registryValue: builtInMap))
    }

    static func key(_ usage: UInt16, _ isPressed: Bool, at time: TimeInterval = 0)
        -> KeyRemapEngine.Input
    {
        .init(usage: .key(usage), isPressed: isPressed, time: time)
    }

    static func engineChords() {
        var e = engine()
        expect(e.handle(key(rightCommand, true)), [.keyboard(modifiers: 0x0F, keys: [])], "Hyper holds ⌃⌥⇧⌘")
        expect(e.handle(key(w, true)), [.keyboard(modifiers: 0x0F, keys: [w])], "Hyper+W")
        expect(e.handle(key(w, false)), [.keyboard(modifiers: 0x0F, keys: [])], "W lifts alone")
        expect(e.handle(key(rightCommand, false)), [.keyboard(modifiers: 0, keys: [])], "Hyper lifts")

        expect(e.handle(key(rightOption, true)), [.keyboard(modifiers: 0x07, keys: [])], "Meh is ⌃⌥⇧")
        expect(e.handle(key(leftShift, true)), [], "a physical modifier already held changes nothing")
        expect(e.handle(key(rightOption, false)), [.keyboard(modifiers: 0x02, keys: [])], "Left ⇧ stays")
        expect(e.handle(key(leftShift, false)), [.keyboard(modifiers: 0, keys: [])], "and then lifts")

        expect(e.handle(key(0x01, true)), [], "rollover codes are not keys")
        expect(e.handle(.init(usage: .init(page: 0xFF00, usage: 3), isPressed: true, time: 0)), [], "unknown page")
    }

    static func engineEmojiShortcut() {
        let mailbox = HelperMailbox()
        let owner = mailbox.openSession()
        let id = UUID()
        var config = engine().configuration
        config.emojiShortcutID = id
        mailbox.apply(config, session: owner)
        mailbox.setEmojiHandler(for: owner) { $0 == id }
        expect(mailbox.desired(after: 0)?.configuration.emojiShortcutID == nil, "no remap reset")
        var engine = KeyRemapEngine(configuration: config, topRow: .init(registryValue: builtInMap))
        let space: UInt16 = 0x2C
        let control: UInt16 = 0xE4
        let command: UInt16 = 0xE3
        _ = engine.handle(key(control, true))
        _ = engine.handle(key(command, true))
        var presses = 0
        func deliver() -> Bool {
            presses += 1
            return mailbox.sendEmojiShortcut()
        }
        expect(engine.handle(key(space, true), sendEmoji: deliver), [], "swallow Ctrl Cmd Space")
        expect(engine.handle(key(space, true), sendEmoji: deliver), [], "no repeats")
        _ = engine.handle(key(control, false))
        expect(engine.handle(key(space, false), sendEmoji: deliver), [], "pair Space up after Control up")
        _ = engine.handle(key(control, true))
        _ = engine.handle(key(leftShift, true))
        expect(engine.handle(key(space, true), sendEmoji: deliver),
            [.keyboard(modifiers: 0x1A, keys: [space])], "Shift passes through")
        _ = engine.handle(key(space, false))
        _ = engine.handle(key(leftShift, false))
        expect(presses, 1, "one message for one exact chord")
        mailbox.closeSession(owner)
        expect(engine.handle(key(space, true), sendEmoji: deliver),
            [.keyboard(modifiers: 0x18, keys: [space])], "pass through when delivery fails")

        var caps = KeyRemapEngine(configuration: config, topRow: .init(registryValue: builtInMap))
        _ = caps.handle(key(capsLock, true))
        expect(caps.handle(key(command, true)),
            [.keyboard(modifiers: 0x01, keys: []), .keyboard(modifiers: 0x09, keys: [])],
            "⌘ settles Caps Lock as Control")
        expect(caps.handle(key(space, true), sendEmoji: { true }), [], "so Caps Lock ⌘ Space is Ctrl Cmd Space")
    }

    static let escape: [VirtualHIDReport] = [
        .keyboard(modifiers: 0, keys: [0x29]), .keyboard(modifiers: 0, keys: [])
    ]

    static func engineCapsLockTap() {
        var e = engine()
        expect(e.handle(key(capsLock, true, at: 0)), [], "nothing goes out while it may be a tap")
        expect(e.tapDeadline, 0.25, "the worker is told when to look again")
        expect(e.handle(key(capsLock, false, at: 0.1)), escape, "a tap is Escape, with no modifier")
        expect(e.tapDeadline == nil, "and leaves nothing to wait for")

        _ = e.handle(key(w, true, at: 1))
        _ = e.handle(key(capsLock, true, at: 1.05))
        expect(e.handle(key(w, false, at: 1.08)), [.keyboard(modifiers: 0, keys: [])], "a letter rolls off")
        expect(e.handle(key(capsLock, false, at: 1.1)), escape, "and Caps Lock is still a tap")

        _ = e.handle(key(leftShift, true, at: 2))
        _ = e.handle(key(capsLock, true, at: 2.05))
        expect(
            e.handle(key(capsLock, false, at: 2.1)),
            [.keyboard(modifiers: 0x02, keys: [0x29]), .keyboard(modifiers: 0x02, keys: [])],
            "a modifier already down joins the tap")
        _ = e.handle(key(leftShift, false, at: 2.2))

        _ = e.handle(key(0x29, true, at: 3))
        _ = e.handle(key(capsLock, true, at: 3.05))
        expect(e.handle(key(capsLock, false, at: 3.1)), [], "a tap while Escape is held leaves it held")

        var off = KeyRemapEngine(
            configuration: .init(bindings: [.init(usage: rightOption, modifiers: 0x07)]),
            topRow: TopRowMap(actions: [:]))
        expect(
            off.handle(key(capsLock, true)), [.keyboard(modifiers: 0, keys: [capsLock])],
            "with no override it stays Caps Lock")
    }

    static func engineCapsLockHold() {
        var e = engine()
        _ = e.handle(key(capsLock, true, at: 0))
        expect(e.settle(at: 0.2), [], "too early to be a hold")
        expect(e.settle(at: 0.25), [.keyboard(modifiers: 0x01, keys: [])], "held alone, it becomes Control")
        expect(e.settle(at: 0.5), [], "once")
        expect(e.handle(key(capsLock, false, at: 1)), [.keyboard(modifiers: 0, keys: [])], "no Escape follows")

        _ = e.handle(key(capsLock, true, at: 2))
        expect(
            e.handle(key(w, true, at: 2.05)),
            [.keyboard(modifiers: 0x01, keys: []), .keyboard(modifiers: 0x01, keys: [w])],
            "a key inside the window is a chord, its modifier first")
        _ = e.handle(key(w, false, at: 2.08))
        expect(e.handle(key(capsLock, false, at: 2.1)), [.keyboard(modifiers: 0, keys: [])], "and no tap")

        _ = e.handle(key(capsLock, true, at: 3))
        expect(
            e.handle(key(capsLock, false, at: 3.4)),
            [.keyboard(modifiers: 0x01, keys: []), .keyboard(modifiers: 0, keys: [])],
            "a long hold is no tap even if the timer never ran")

        _ = e.handle(key(capsLock, true, at: 4))
        expect(e.releaseAll(), [], "a restart mid-tap sends no Escape")
        expect(e.handle(key(capsLock, false, at: 4.1)), [], "nor does the release after it")
    }

    static func engineCapsLockArrows() {
        let arrows: [(key: UInt16, arrow: UInt16)] = [
            (0x0B, 0x50), (0x0D, 0x51), (0x0E, 0x52), (0x0F, 0x4F)
        ]
        for (letter, arrow) in arrows {
            var e = engine()
            _ = e.handle(key(capsLock, true))
            expect(
                e.handle(key(letter, true)), [.keyboard(modifiers: 0, keys: [arrow])],
                "a bare arrow, without Control")
            expect(e.handle(key(letter, false)), [.keyboard(modifiers: 0, keys: [])], "and it lifts")
            expect(e.handle(key(capsLock, false)), [], "Caps Lock leaves nothing behind")
        }

        let (j, down): (UInt16, UInt16) = (0x0D, 0x51)
        var held = engine()
        _ = held.handle(key(capsLock, true, at: 0))
        _ = held.settle(at: 0.3)
        expect(
            held.handle(key(j, true, at: 1)),
            [.keyboard(modifiers: 0, keys: []), .keyboard(modifiers: 0, keys: [down])],
            "Control lifts before the arrow goes out")
        expect(
            held.handle(key(leftShift, true, at: 1.1)), [.keyboard(modifiers: 0x02, keys: [down])],
            "⇧ extends the selection")
        _ = held.handle(key(leftShift, false, at: 1.2))
        expect(
            held.handle(key(w, true, at: 1.3)),
            [
                .keyboard(modifiers: 0, keys: []), .keyboard(modifiers: 0x01, keys: []),
                .keyboard(modifiers: 0x01, keys: [w])
            ],
            "another key ends the arrow, then is a chord")
        _ = held.handle(key(w, false, at: 1.4))
        expect(held.handle(key(j, false, at: 1.5)), [], "the ended arrow's key has nothing to lift")

        var latched = engine()
        _ = latched.handle(key(capsLock, true))
        _ = latched.handle(key(j, true))
        expect(latched.handle(key(capsLock, false)), [], "an arrow outlives Caps Lock")
        expect(latched.handle(key(j, false)), [.keyboard(modifiers: 0, keys: [])], "and lifts as an arrow")
        expect(latched.handle(key(j, true)), [.keyboard(modifiers: 0, keys: [j])], "then j is j")

        var typed = engine()
        _ = typed.handle(key(j, true))
        _ = typed.handle(key(capsLock, true))
        expect(typed.handle(key(j, false)), [.keyboard(modifiers: 0, keys: [])], "a j typed first lifts as j")
    }

    static func engineTopRow() {
        var media = engine()
        expect(media.handle(key(f12, true)), [.consumer([0xE9])], "F12 alone turns the volume up")
        expect(media.handle(key(f12, false)), [.consumer([])], "and releases as volume")

        let globe = KeyRemapEngine.Input(usage: .globe, isPressed: true, time: 0)
        let globeUp = KeyRemapEngine.Input(usage: .globe, isPressed: false, time: 0)
        expect(media.handle(globe), [.appleVendorTopCase([3])], "Globe passes through")
        expect(media.handle(key(f12, true)), [.keyboard(modifiers: 0, keys: [f12])], "fn+F12 is F12")
        _ = media.handle(globeUp)
        expect(media.handle(key(f12, false)), [.keyboard(modifiers: 0, keys: [])], "release matches the press")

        var standard = engine(functionKeysAreStandard: true)
        expect(standard.handle(key(f12, true)), [.keyboard(modifiers: 0, keys: [f12])], "standard F-keys")
        _ = standard.handle(key(f12, false))
        _ = standard.handle(globe)
        expect(standard.handle(key(f12, true)), [.consumer([0xE9])], "fn flips to volume")
    }

    static func engineRelease() {
        var e = engine()
        _ = e.handle(key(rightCommand, true))
        _ = e.handle(key(w, true))
        expect(e.releaseAll(), [.keyboard(modifiers: 0, keys: [])], "releasing lifts the chord and the key")
        expect(e.handle(key(w, false)), [], "a key lifted after the release is ignored")
        expect(e.handle(key(rightCommand, false)), [], "so is the bound key")
    }
}
