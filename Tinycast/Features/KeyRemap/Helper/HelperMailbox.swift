import Foundation
import Synchronization

/// Where XPC sessions and the keyboard thread meet; nothing else crosses between them.
final class HelperMailbox: Sendable {
    private struct State {
        var nextSession: UInt64 = 1
        var owner: UInt64?
        var desired = KeyRemapConfiguration.off
        var generation: UInt64 = 0
        var status = KeyRemapHelperInterface.Status()
        var lastRestartID: UUID?
        var emojiHandlers: [UInt64: @Sendable (UUID) -> Bool] = [:]
    }

    private let state = Mutex(State())
    /// Uptime nanoseconds of the keyboard thread's last tick, read by `HelperWatchdog`.
    let lastTick = Atomic<UInt64>(0)
    let isSeized = Atomic<Bool>(false)

    var status: KeyRemapHelperInterface.Status { state.withLock { $0.status } }

    func openSession() -> UInt64 {
        state.withLock { state in
            defer { state.nextSession += 1 }
            return state.nextSession
        }
    }

    func setEmojiHandler(for session: UInt64, _ send: @escaping @Sendable (UUID) -> Bool) {
        state.withLock { $0.emojiHandlers[session] = send }
    }

    func sendEmojiShortcut() -> Bool {
        let recipient = state.withLock { state -> (@Sendable (UUID) -> Bool, UUID)? in
            guard let owner = state.owner, let send = state.emojiHandlers[owner],
                let id = state.desired.emojiShortcutID else { return nil }
            return (send, id)
        }
        guard let (send, id) = recipient else { return false }
        return send(id)
    }

    /// The newest session to send a configuration owns the keyboard.
    func apply(_ configuration: KeyRemapConfiguration, session: UInt64) {
        state.withLock { state in
            state.owner = session
            state.desired = configuration
            state.generation += 1
        }
    }

    /// A stale session closing after a newer one took over must not release the newer one's keys.
    func closeSession(_ session: UInt64) {
        state.withLock { state in
            state.emojiHandlers[session] = nil
            guard state.owner == session else { return }
            state.owner = nil
            state.desired = .off
            state.generation += 1
        }
    }

    struct Update {
        let configuration: KeyRemapConfiguration
        let generation: UInt64
        let restartID: UUID?
    }

    func desired(after generation: UInt64) -> Update? {
        state.withLock { state in
            guard state.generation != generation else { return nil }
            var configuration = state.desired
            // A recorder change must not reset held modifiers in the remapping engine.
            configuration.emojiShortcutID = nil
            let request = configuration.restartID
            configuration.restartID = nil
            // A heartbeat repeats the request until the worker acknowledges it.
            let restart = request != state.lastRestartID ? request : nil
            if let restart { state.lastRestartID = restart }
            return Update(configuration: configuration, generation: state.generation, restartID: restart)
        }
    }

    func publish(_ status: KeyRemapHelperInterface.Status) {
        state.withLock { $0.status = status }
        isSeized.store(status.seizedKeyboards > 0, ordering: .relaxed)
    }
}
