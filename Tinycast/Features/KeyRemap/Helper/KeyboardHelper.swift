import Foundation
import IOKit.hid
import XPC
import os

/// Tinycast's root LaunchDaemon. See docs/features/key-remap.md#the-helper.
@main
enum KeyboardHelper {
    static let subsystem = "com.tinycast.keyboard-helper"
    /// With this argument the helper only reports Input Monitoring, in its exit status.
    static let accessCheckArgument = "--check-input-monitoring"

    static func main() {
        if CommandLine.arguments.dropFirst().first == accessCheckArgument {
            exit(IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted ? 0 : 1)
        }
        let logger = Logger(subsystem: subsystem, category: "lifecycle")
        // Seizing and the driver's socket both need root; run as anyone else, it would only spin.
        guard geteuid() == 0 else {
            logger.fault("must run as root")
            exit(EX_NOPERM)
        }
        guard let appBundleIdentifier = appBundle()?.bundleIdentifier else {
            logger.fault("not inside an app bundle")
            exit(EX_CONFIG)
        }
        let label = KeyRemapHelperInterface.label(appBundleIdentifier: appBundleIdentifier)
        let mailbox = HelperMailbox()

        let worker = Thread { RemapWorker(mailbox: mailbox).run() }
        worker.name = "keyboard"
        worker.qualityOfService = .userInteractive
        worker.start()
        HelperWatchdog.start(mailbox: mailbox)

        let listener: XPCListener
        do {
            listener = try XPCListener(
                service: label,
                requirement: .isFromSameTeam(andMatchesSigningIdentifier: appBundleIdentifier)
            ) { request in
                let session = mailbox.openSession()
                let (decision, peer) = request.accept { (configuration: KeyRemapConfiguration) -> (any Encodable)? in
                    mailbox.apply(configuration, session: session)
                    return mailbox.status
                } cancellationHandler: { _ in
                    mailbox.closeSession(session)
                }
                mailbox.setEmojiHandler(for: session) { id in
                    (try? peer.send(KeyRemapHelperInterface.EmojiShortcut(id: id))) != nil
                }
                return decision
            }
        } catch {
            logger.fault("could not listen on \(label): \(error.localizedDescription)")
            exit(EX_UNAVAILABLE)
        }
        logger.info("listening on \(label)")
        withExtendedLifetime(listener) { dispatchMain() }
    }

    /// launchd passes a bundle-relative argv[0], so the real executable path is the one to walk up.
    private static func appBundle() -> Bundle? {
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let app = executable.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        return app.pathExtension == "app" ? Bundle(url: app) : nil
    }
}
