import AppKit
import Synchronization

private func keyEventTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let session = Unmanaged<KeyEventTap>.fromOpaque(userInfo).takeUnretainedValue()
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        session.reenable()
        return Unmanaged.passUnretained(event)
    }
    return session.consume(type, event: event) ? nil : Unmanaged.passUnretained(event)
}

final class KeyEventTap: Sendable {
    enum Response {
        case pass, swallow
        case trigger(@MainActor @Sendable () -> Void)
    }

    struct Installer: Sendable {
        let create:
            @Sendable (
                CGEventTapLocation, CGEventTapPlacement, CGEventTapOptions, CGEventMask,
                CGEventTapCallBack, UnsafeMutableRawPointer?
            ) -> CFMachPort?
        let enable: @Sendable (CFMachPort, Bool) -> Void

        static let hid = Installer(
            create: {
                CGEvent.tapCreate(
                    tap: $0, place: $1, options: $2, eventsOfInterest: $3, callback: $4, userInfo: $5)
            },
            enable: { CGEvent.tapEnable(tap: $0, enable: $1) })
    }

    // Run loops allow cross-thread control. Only the worker uses the port.
    private struct Installation: @unchecked Sendable {
        let port: CFMachPort
        let runLoop: CFRunLoop
        let location: CGEventTapLocation
    }

    private struct State {
        var isActive = true
        var installation: Installation?
    }

    private let state = Mutex(State())
    private let installer: Installer
    private let mask: CGEventMask
    private let locations: [CGEventTapLocation]
    private let handle: @Sendable (CGEventType, CGEvent) -> Response

    init(
        installer: Installer, mask: CGEventMask, locations: [CGEventTapLocation],
        handle: @escaping @Sendable (CGEventType, CGEvent) -> Response
    ) {
        self.installer = installer
        self.mask = mask
        self.locations = locations
        self.handle = handle
    }

    func start(name: String) {
        let thread = Thread { self.run() }
        thread.name = name
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    fileprivate func consume(_ type: CGEventType, event: CGEvent) -> Bool {
        guard isActive else { return false }
        switch handle(type, event) {
        case .pass: return false
        case .swallow: return true
        case .trigger(let action):
            Task { @MainActor [weak self] in
                guard self?.isActive == true else { return }
                action()
            }
            return true
        }
    }

    var isActive: Bool { state.withLock { $0.isActive } }
    var location: CGEventTapLocation? { state.withLock { $0.installation?.location } }

    func stop() {
        state.withLock { state in
            state.isActive = false
            guard let runLoop = state.installation?.runLoop else { return }
            // A queued stop also covers closing before the worker enters its run loop.
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) {
                CFRunLoopStop(CFRunLoopGetCurrent())
            }
            CFRunLoopWakeUp(runLoop)
        }
    }

    private func install() -> (CFMachPort, CGEventTapLocation)? {
        for location in locations where isActive {
            if let port = installer.create(
                location, .headInsertEventTap, .defaultTap, mask, keyEventTapCallback,
                Unmanaged.passUnretained(self).toOpaque())
            {
                return (port, location)
            }
        }
        return nil
    }

    private func run() {
        autoreleasepool {
            defer {
                state.withLock {
                    $0.isActive = false
                    $0.installation = nil
                }
            }
            guard let (port, location) = install() else { return }
            defer {
                installer.enable(port, false)
                CFMachPortInvalidate(port)
            }
            guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0),
                let runLoop = CFRunLoopGetCurrent()
            else { return }
            CFRunLoopAddSource(runLoop, source, .defaultMode)
            defer { CFRunLoopRemoveSource(runLoop, source, .defaultMode) }
            let shouldRun = state.withLock { state in
                guard state.isActive else { return false }
                state.installation = Installation(port: port, runLoop: runLoop, location: location)
                return true
            }
            guard shouldRun else { return }
            CFRunLoopRun()
        }
    }

    func reenable() {
        state.withLock { state in
            guard state.isActive, let port = state.installation?.port else { return }
            installer.enable(port, true)
        }
    }
}
