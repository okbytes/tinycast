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
    private var pendingResign = false

    @discardableResult
    mutating func noteShow(at now: TimeInterval, frontmostPID: Int32?) -> Int {
        showGeneration &+= 1
        state = .awaitingCheck(
            generation: showGeneration, shownAt: now, frontmostPID: frontmostPID)
        pendingResign = false
        return showGeneration
    }

    @discardableResult
    mutating func noteHide() -> Int {
        showGeneration &+= 1
        state = .idle
        pendingResign = false
        return showGeneration
    }

    mutating func noteBecameKey() {
        pendingResign = false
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
            pendingResign = true
            return true
        case .settled(_, let shownAt, let expectedPID):
            guard now - shownAt < Self.blurGraceInterval,
                !Self.switchedApps(from: expectedPID, to: frontmostPID)
            else { return false }
            pendingResign = true
            return true
        }
    }

    /// Runs once on the turn after `show()`: retries focus at most once or drains a held blur.
    mutating func evaluateFocusCheck(
        generation: Int, isVisible: Bool, isKey: Bool, frontmostPID: Int32?
    ) -> Action {
        guard generation == showGeneration, isVisible else { return .none }
        switch state {
        case .idle:
            return .none
        case .awaitingCheck(let gen, let shownAt, let expectedPID):
            if isKey {
                state = .settled(generation: gen, shownAt: shownAt, frontmostPID: expectedPID)
                pendingResign = false
                return .none
            }
            if Self.switchedApps(from: expectedPID, to: frontmostPID) {
                let shouldHide = pendingResign
                state = .idle
                pendingResign = false
                return shouldHide ? .hideDeferred : .none
            }
            state = .settled(generation: gen, shownAt: shownAt, frontmostPID: expectedPID)
            pendingResign = false
            return .retryFocus
        case .settled:
            let shouldHide = pendingResign && !isKey
            pendingResign = false
            return shouldHide ? .hideDeferred : .none
        }
    }

    private static func switchedApps(from expectedPID: Int32?, to currentPID: Int32?) -> Bool {
        guard let currentPID else { return false }
        return expectedPID != currentPID
    }
}
