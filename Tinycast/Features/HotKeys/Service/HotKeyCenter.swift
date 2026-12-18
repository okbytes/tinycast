import Carbon.HIToolbox
import Foundation

@MainActor
private func hotKeyCarbonEventHandler(
    _: EventHandlerCallRef?, event: EventRef?, userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let error = GetEventParameter(
        event,
        UInt32(kEventParamDirectObject),
        UInt32(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard error == noErr else { return error }
    let center = Unmanaged<HotKeyCenter>.fromOpaque(userData).takeUnretainedValue()
    return center.handle(hotKeyID)
}

/// The Carbon layer only; which shortcuts exist is `HotKeyManager`'s business.
@MainActor
@Observable
final class HotKeyCenter {
    @MainActor
    struct Backend {
        let symbolic: () -> Set<KeyShortcut>
        let register: (KeyShortcut, EventHotKeyID) -> (OSStatus, EventHotKeyRef?)
        let unregister: (EventHotKeyRef) -> Void

        static let carbon = Backend(
            symbolic: {
                var result: Unmanaged<CFArray>?
                guard CopySymbolicHotKeys(&result) == noErr,
                    let items = result?.takeRetainedValue() as? [[String: Any]]
                else { return [] }
                return Set(items.compactMap { item in
                    guard item[kHISymbolicHotKeyEnabled] as? Bool == true,
                        let key = item[kHISymbolicHotKeyCode] as? Int,
                        let modifiers = item[kHISymbolicHotKeyModifiers] as? Int
                    else { return nil }
                    return KeyShortcut(carbonKeyCode: key, carbonModifiers: modifiers)
                })
            },
            register: { shortcut, id in
                guard let code = UInt32(exactly: shortcut.carbonKeyCode) else {
                    return (OSStatus(paramErr), nil)
                }
                var ref: EventHotKeyRef?
                let status = RegisterEventHotKey(
                    code, UInt32(shortcut.carbonModifiers), id, GetEventDispatcherTarget(),
                    UInt32(kEventHotKeyExclusive), &ref)
                return (status, ref)
            },
            unregister: { UnregisterEventHotKey($0) })
    }

    private let backend: Backend
    private(set) var failures: [String: String] = [:]

    init(backend: Backend = .carbon) {
        self.backend = backend
    }

    isolated deinit {
        for entry in entries.values {
            if let ref = entry.ref { backend.unregister(ref) }
        }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    var reservedShortcuts: Set<KeyShortcut> {
        // AppKit also installs Emoji & Symbols directly in application menus.
        backend.symbolic().union([.emojiAndSymbols])
    }

    func carbonConflict(_ shortcut: KeyShortcut) -> String? {
        guard !entries.values.contains(where: { $0.shortcut == shortcut && $0.ref != nil }) else {
            return nil
        }
        let (status, ref) = backend.register(shortcut, EventHotKeyID(signature: signature, id: 0))
        if let ref { backend.unregister(ref) }
        guard status == noErr, ref != nil else { return Self.failure(for: status) }
        return nil
    }

    private static func failure(for status: OSStatus) -> String {
        status == eventHotKeyExistsErr ? "Used by another app" : "Unavailable (\(status))"
    }

    private struct Entry {
        let shortcut: KeyShortcut
        let onKeyDown: () -> Void
        let carbonID: UInt32
        var ref: EventHotKeyRef?
    }

    /// Live registrations by stable id, plus the reverse lookup the Carbon callback needs.
    @ObservationIgnored private var entries: [String: Entry] = [:]
    @ObservationIgnored private var idToKey: [UInt32: String] = [:]
    @ObservationIgnored private var nextCarbonID: UInt32 = 0
    @ObservationIgnored private var eventHandler: EventHandlerRef?
    private let signature: OSType = 0x5459_4354  // FourCC "TYCT"

    /// While true every hotkey is soft-unregistered, so a recorder can capture combos.
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            let reserved = isPaused ? [] : reservedShortcuts
            for key in entries.keys {
                if isPaused { deactivate(key) } else { activate(key, reserved: reserved) }
            }
        }
    }

    /// Registers `shortcut` under `id`, dropping any previous one so no combo leaks.
    func register(id: String, shortcut: KeyShortcut, onKeyDown: @escaping () -> Void) {
        unregister(id: id)
        nextCarbonID += 1
        entries[id] = Entry(
            shortcut: shortcut, onKeyDown: onKeyDown, carbonID: nextCarbonID, ref: nil)
        idToKey[nextCarbonID] = id
        if !isPaused { activate(id, reserved: reservedShortcuts) }
    }

    func unregister(id: String) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        if let ref = entry.ref { backend.unregister(ref) }
        failures[id] = nil
        idToKey.removeValue(forKey: entry.carbonID)
    }

    private func activate(_ id: String, reserved: Set<KeyShortcut>) {
        guard var entry = entries[id], entry.ref == nil else { return }
        if reserved.contains(entry.shortcut) {
            failures[id] = "Used by macOS"
            return
        }
        installEventHandlerIfNeeded()
        guard eventHandler != nil else {
            failures[id] = "Keyboard handler unavailable"
            return
        }
        let (error, ref) = backend.register(
            entry.shortcut, EventHotKeyID(signature: signature, id: entry.carbonID))
        guard error == noErr, let ref else {
            failures[id] = Self.failure(for: error)
            return
        }
        failures[id] = nil
        entry.ref = ref
        entries[id] = entry
    }

    private func deactivate(_ id: String) {
        guard var entry = entries[id], let ref = entry.ref else { return }
        backend.unregister(ref)
        entry.ref = nil
        entries[id] = entry
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandler == nil, let dispatcher = GetEventDispatcherTarget() else { return }
        var eventTypes = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        ]
        InstallEventHandler(
            dispatcher,
            { @MainActor call, event, userData in
                hotKeyCarbonEventHandler(call, event: event, userData: userData)
            },
            eventTypes.count,
            &eventTypes,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandler
        )
    }

    fileprivate func handle(_ hotKeyID: EventHotKeyID) -> OSStatus {
        guard
            !isPaused, hotKeyID.signature == signature,
            let key = idToKey[hotKeyID.id],
            let entry = entries[key], entry.ref != nil
        else { return OSStatus(eventNotHandledErr) }
        entry.onKeyDown()
        return noErr
    }
}
