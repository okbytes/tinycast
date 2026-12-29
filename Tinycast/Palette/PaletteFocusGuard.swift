import Foundation

/// Pure state machine guarding palette summon focus checks and brief post-show blur blips.
struct PaletteFocusGuard: Sendable, Equatable {
    enum Action: Sendable, Equatable {
        case none
        case retryFocus
        case hideDeferred
    }

    static let blurGraceInterval: TimeInterval = 0.18

    private enum State: Sendable, Equatable {
        case idle
        case awaitingCheck(generation: Int, shownAt: TimeInterval, frontmostPID: Int32?)
        case settled(generation: Int, shownAt: TimeInterval, frontmostPID: Int32?)
    }

    private(set) var showGeneration = 0
    private var state: State = .idle
    private var pendingVerification = false

    @discardableResult
    mutating func noteShow(at now: TimeInterval, frontmostPID: Int32?) -> Int {
        showGeneration &+= 1
        state = .awaitingCheck(
            generation: showGeneration, shownAt: now, frontmostPID: frontmostPID)
        pendingVerification = false
        return showGeneration
    }

    @discardableResult
    mutating func noteHide() -> Int {
        showGeneration &+= 1
        state = .idle
        pendingVerification = false
        return showGeneration
    }

    mutating func noteBecameKey() {
        pendingVerification = false
        guard case .awaitingCheck(let generation, let shownAt, let pid) = state else { return }
        state = .settled(generation: generation, shownAt: shownAt, frontmostPID: pid)
    }

    /// Holds brief focus bounces after summon unless the user clicked or switched apps.
    mutating func shouldSuppressResignKey(
        at now: TimeInterval, mouseButtonsDown: Bool, frontmostPID: Int32?
    ) -> Bool {
        guard !mouseButtonsDown else { return false }
        switch state {
        case .idle:
            return false
        case .awaitingCheck(_, _, let expectedPID):
            guard !Self.switchedApps(from: expectedPID, to: frontmostPID) else { return false }
            pendingVerification = true
            return true
        case .settled(_, let shownAt, let expectedPID):
            guard now - shownAt < Self.blurGraceInterval,
                !Self.switchedApps(from: expectedPID, to: frontmostPID)
            else { return false }
            pendingVerification = true
            return true
        }
    }

    func graceRemaining(at now: TimeInterval) -> TimeInterval? {
        guard pendingVerification, case .settled(_, let shownAt, _) = state else { return nil }
        return max(0, shownAt + Self.blurGraceInterval - now)
    }

    /// A blur can precede the initial check, so only drain it once the grace window ends.
    mutating func evaluateFocusCheck(
        generation: Int, isVisible: Bool, isKey: Bool, frontmostPID: Int32?, at now: TimeInterval
    ) -> Action {
        guard generation == showGeneration, isVisible else { return .none }
        switch state {
        case .idle:
            return .none
        case .awaitingCheck(let gen, let shownAt, let expectedPID):
            if isKey {
                state = .settled(generation: gen, shownAt: shownAt, frontmostPID: expectedPID)
                pendingVerification = false
                return .none
            }
            if Self.switchedApps(from: expectedPID, to: frontmostPID) {
                state = .idle
                pendingVerification = false
                return .hideDeferred
            }
            state = .settled(generation: gen, shownAt: shownAt, frontmostPID: expectedPID)
            pendingVerification = true
            return .retryFocus
        case .settled:
            if isKey { pendingVerification = false }
            guard graceRemaining(at: now) == 0 else { return .none }
            pendingVerification = false
            return .hideDeferred
        }
    }

    private static func switchedApps(from expectedPID: Int32?, to currentPID: Int32?) -> Bool {
        guard let currentPID else { return false }
        return expectedPID != currentPID
    }
}
