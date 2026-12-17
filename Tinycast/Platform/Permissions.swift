import AVFoundation
import AppKit
import EventKit
// `@preconcurrency` downgrades AX diagnostics: the option key is a constant C global.
@preconcurrency import ApplicationServices

enum Permissions {
    enum AppControlAccess: String {
        case notGranted = "Not granted"
        case limited = "Selected apps"
        case granted = "Granted"
    }

    static var appControlName: String {
        if #available(macOS 27.3, *) { return "System & App Protection Override" }
        return "Device Control and Data Access"
    }

    static func appControlAccess() -> AppControlAccess {
        guard isAccessibilityTrusted() else { return .notGranted }
        if #available(macOS 27.3, *) {
            let key = kAXTrustedCheckOptionTargetBundleIdentifier as String
            let all = kAXTrustedCheckTargetAllApplications as String
            if !AXIsProcessTrustedWithOptions([key: all] as CFDictionary) { return .limited }
        }
        return .granted
    }

    static func hasFullDiskAccess() -> Bool {
        let descriptor = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        close(descriptor)
        return true
    }

    @MainActor
    static func openFullDiskAccessSettings() {
        let section: String
        if #available(macOS 27.3, *) { section = "Privacy" } else { section = "Privacy_AllFiles" }
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(section)") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    static func canControl(_ app: NSRunningApplication, prompt: Bool = false) -> Bool {
        guard !app.isTerminated else { return false }
        if #available(macOS 27.3, *) {
            let id = app.bundleIdentifier ?? (kAXTrustedCheckTargetAllApplications as String)
            var options: [String: Any] = [kAXTrustedCheckOptionTargetBundleIdentifier as String: id]
            // A process with no bundle ID must never request access to all applications.
            if prompt, app.bundleIdentifier != nil {
                options[kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String] = true
            }
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        return prompt ? ensureAccessibility() : isAccessibilityTrusted()
    }

    static func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    /// Returns current trust state and prompts the user to grant it if needed.
    @discardableResult
    static func ensureAccessibility() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    @MainActor
    static func openAccessibilitySettings() {
        guard
            let url = URL(
                string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        else { return }
        NSWorkspace.shared.open(url)
    }

    @MainActor
    static func openInputMonitoringSettings() {
        guard
            let url = URL(
                string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
        else { return }
        NSWorkspace.shared.open(url)
    }

    static func calendarAccess() -> CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .granted
        case .notDetermined: return .notDetermined
        // Write-only is the same as nothing here: Tinycast only ever reads.
        default: return .denied
        }
    }

    /// The store is built and dropped here: a grant is process-wide, so nothing travels.
    nonisolated static func requestCalendarAccess() async -> Bool {
        (try? await EKEventStore().requestFullAccessToEvents()) ?? false
    }

    static func cameraAccess() -> CameraAccess {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        default: return .denied
        }
    }

    /// The one camera prompt, raised from the gesture that asked for it.
    nonisolated static func requestCameraAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }

    @MainActor
    static func openCalendarSettings() {
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
        else { return }
        NSWorkspace.shared.open(url)
    }
}
