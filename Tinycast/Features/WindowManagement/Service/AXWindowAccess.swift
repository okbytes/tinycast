import AppKit
// `@preconcurrency` downgrades AX diagnostics: `kAX…` are mutable C globals, but constant.
@preconcurrency import ApplicationServices

/// Every `AXUIElement` call in the feature.
@MainActor
enum AXWindowAccess {
    /// A hung target must not stall main for the AX default. Per element, never inherited.
    static let messagingTimeout: Float = 1
    /// Slack when checking whether the app honoured the size we asked for.
    static let clampTolerance: CGFloat = 2

    static let fullScreenAttribute = "AXFullScreen" as CFString

    // MARK: - Finding windows

    static func application(for pid: pid_t) -> AXUIElement {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, messagingTimeout)
        return application
    }

    struct ReadFailure: Error {
        let attribute: String
        let status: AXError

        func retry(finalPass: Bool) -> Bool {
            !finalPass && (status == .cannotComplete || status == .failure)
        }
    }

    private static func read(
        _ element: AXUIElement, _ attribute: String
    ) throws(ReadFailure) -> CFTypeRef {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard status == .success, let value else {
            throw ReadFailure(attribute: attribute, status: status == .success ? .failure : status)
        }
        return value
    }

    static func targetWindow(in application: AXUIElement) throws(ReadFailure) -> AXUIElement? {
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let window = element(application, attribute), isEligible(window) { return window }
        }
        return try windows(in: application).first(where: isEligible)
    }

    static func windows(in application: AXUIElement) throws(ReadFailure) -> [AXUIElement] {
        let value = try read(application, kAXWindowsAttribute)
        guard let windows = value as? [AXUIElement] else {
            throw ReadFailure(attribute: kAXWindowsAttribute, status: .failure)
        }
        for window in windows { AXUIElementSetMessagingTimeout(window, messagingTimeout) }
        return windows
    }

    private typealias CopyWindowID =
        @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    // AX exposes no public mapping to a WindowServer number.
    private static let copyWindowID: CopyWindowID? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else {
            return nil
        }
        return unsafeBitCast(symbol, to: CopyWindowID.self)
    }()

    static func episodeWindow(
        pid: pid_t, id: Int, frame: CGRect
    ) throws(ReadFailure) -> AXUIElement? {
        let candidates = try windows(in: application(for: pid))
        func matches(_ window: AXUIElement, _ expectedID: Int?) throws(ReadFailure) -> Bool {
            if let expectedID, let copyWindowID {
                var number: CGWindowID = 0
                let result = copyWindowID(window, &number)
                if result == .cannotComplete || result == .apiDisabled || result == .failure {
                    throw ReadFailure(attribute: "window number", status: result)
                }
                guard result == .success, Int(number) == expectedID else { return false }
            }
            guard try read(window, kAXRoleAttribute) as? String == kAXWindowRole,
                try canRestore(window)
            else { return false }
            return try readFrame(of: window).approximatelyEquals(frame, tolerance: clampTolerance)
        }
        return try uniqueMatch(
            in: candidates, id: id, hasWindowNumbers: copyWindowID != nil, matches: matches)
    }

    static func canRestore(_ window: AXUIElement) throws(ReadFailure) -> Bool {
        for attribute in [kAXMinimizedAttribute, fullScreenAttribute as String] {
            do {
                guard try read(window, attribute) as? Bool == false else { return false }
            } catch {
                // Some windows do not implement full screen.
                guard error.status == .attributeUnsupported || error.status == .noValue else { throw error }
            }
        }
        return true
    }

    static func uniqueMatch<Window>(
        in windows: [Window], id: Int, hasWindowNumbers: Bool,
        matches: (Window, Int?) throws(ReadFailure) -> Bool
    ) throws(ReadFailure) -> Window? {
        var match: Window?
        for window in windows {
            guard try matches(window, hasWindowNumbers ? id : nil) else { continue }
            if hasWindowNumbers { return window }
            guard match == nil else { return nil }
            match = window
        }
        return match
    }

    /// A real, restorable window: not a sheet, popover or minimized one, and it reports geometry.
    static func isEligible(_ window: AXUIElement) -> Bool {
        guard string(window, kAXRoleAttribute) == (kAXWindowRole as String) else { return false }
        if isMinimized(window) { return false }
        return frame(of: window) != nil
    }

    static func isMinimized(_ window: AXUIElement) -> Bool {
        bool(window, kAXMinimizedAttribute) == true
    }

    static func isFullScreen(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(window, fullScreenAttribute, &value) == .success
        else { return false }
        return (value as? Bool) ?? false
    }

    // MARK: - Writing a frame

    /// The one write sequence, so a stubborn app lands the same way from any caller.
    /// See docs/features/window-management.md#applying-a-placement.
    static func write(
        _ target: CGRect, anchor: WindowPlacementEngine.Anchor, to window: AXUIElement,
        current: CGRect, canResize: Bool, canvas: CGRect?
    ) -> CGRect? {
        guard canResize else {
            // It refuses to resize, so place the size it has inside the slot and stop.
            var slot = anchor.place(current.size, in: target)
            if let canvas { slot = WindowPlacementEngine.clamped(slot, into: canvas) }
            guard setPosition(WindowPlacementEngine.rounded(slot).origin, on: window) else {
                return nil
            }
            return frame(of: window)
        }

        // size → position → size. See docs/features/window-management.md#applying-a-placement.
        _ = setSize(target.size, on: window)
        guard setPosition(target.origin, on: window) else {
            _ = setSize(current.size, on: window)  // Roll the shrink back; nothing visibly moved.
            return nil
        }
        _ = setSize(target.size, on: window)

        guard var actual = frame(of: window) else { return nil }

        // The second resize can shift the origin: some apps anchor on a different corner.
        if abs(actual.minX - target.minX) > clampTolerance
            || abs(actual.minY - target.minY) > clampTolerance
        {
            _ = setPosition(target.origin, on: window)
            guard let moved = frame(of: window) else { return nil }
            actual = moved
        }

        // The app overrode the width or raised the height: re-place once. Short means the Dock.
        if abs(actual.width - target.width) > clampTolerance
            || actual.height > target.height + clampTolerance
        {
            var slot = anchor.place(actual.size, in: target)
            if let canvas { slot = WindowPlacementEngine.clamped(slot, into: canvas) }
            _ = setPosition(WindowPlacementEngine.rounded(slot).origin, on: window)
            guard let moved = frame(of: window) else { return nil }
            actual = moved
        }
        return actual
    }

    /// Cleared for the writes, never while VoiceOver runs. See docs/features/window-management.md.
    static func suppressEnhancedUserInterface(on application: AXUIElement) -> () -> Void {
        let attribute = "AXEnhancedUserInterface" as CFString
        guard !NSWorkspace.shared.isVoiceOverEnabled else { return {} }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, attribute, &value) == .success,
            (value as? Bool) == true
        else { return {} }
        AXUIElementSetAttributeValue(application, attribute, kCFBooleanFalse)
        return { AXUIElementSetAttributeValue(application, attribute, kCFBooleanTrue) }
    }

    // MARK: - Observing

    private static let observedNotifications = [
        kAXResizedNotification, kAXMovedNotification, kAXWindowDeminiaturizedNotification,
        kAXUIElementDestroyedNotification,
    ]

    /// Delivers `window`'s resizes, moves and close to `callback` on the main run loop.
    static func observe(
        _ window: AXUIElement, pid: pid_t, callback: AXObserverCallback,
        refcon: UnsafeMutableRawPointer
    ) -> AXObserver? {
        var created: AXObserver?
        guard AXObserverCreate(pid, callback, &created) == .success, let observer = created
        else { return nil }
        for notification in observedNotifications {
            AXObserverAddNotification(observer, window, notification as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        return observer
    }

    /// Once this returns `callback` cannot fire again, so its refcon may be freed.
    static func stopObserving(_ window: AXUIElement, with observer: AXObserver) {
        for notification in observedNotifications {
            AXObserverRemoveNotification(observer, window, notification as CFString)
        }
        CFRunLoopRemoveSource(
            CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    // MARK: - Primitives

    static func frame(of window: AXUIElement) -> CGRect? {
        try? readFrame(of: window)
    }

    static func readFrame(of window: AXUIElement) throws(ReadFailure) -> CGRect {
        var origin = CGPoint.zero
        var size = CGSize.zero
        let position = try axValue(window, kAXPositionAttribute, type: .cgPoint)
        let dimensions = try axValue(window, kAXSizeAttribute, type: .cgSize)
        guard AXValueGetValue(position, .cgPoint, &origin),
            AXValueGetValue(dimensions, .cgSize, &size)
        else { throw ReadFailure(attribute: "frame", status: .failure) }
        return CGRect(origin: origin, size: size)
    }

    static func setPosition(_ origin: CGPoint, on window: AXUIElement) -> Bool {
        var origin = origin
        guard let value = AXValueCreate(.cgPoint, &origin) else { return false }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
            == .success
    }

    static func setSize(_ size: CGSize, on window: AXUIElement) -> Bool {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        return AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) == .success
    }

    private static func axValue(
        _ element: AXUIElement, _ attribute: String, type: AXValueType
    ) throws(ReadFailure) -> AXValue {
        let value = try read(element, attribute)
        guard CFGetTypeID(value) == AXValueGetTypeID() else {
            throw ReadFailure(attribute: attribute, status: .failure)
        }
        let axValue = value as! AXValue
        guard AXValueGetType(axValue) == type else {
            throw ReadFailure(attribute: attribute, status: .failure)
        }
        return axValue
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        // Type checked by CFGetTypeID above; `as?` on a CF type is a compile error.

        return (value as! AXUIElement)
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }

    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value as? Bool
    }

    static func isSettable(_ attribute: String, on element: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        guard
            AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success
        else { return false }
        return settable.boolValue
    }
}
