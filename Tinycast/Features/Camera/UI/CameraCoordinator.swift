import AppKit
import SwiftUI

/// Owns the camera surface: one panel at a time, and the camera stops with it.
@MainActor
@Observable
final class CameraCoordinator {
    private(set) var feed: CameraSession.Feed = .noCamera
    private(set) var canSwitchCamera = false
    /// Remembered for the launch, so reopening the command keeps the framing you were happy with.
    var mirrored = true

    @ObservationIgnored private let session = CameraSession()
    @ObservationIgnored private unowned let core: AppCore
    @ObservationIgnored private var panel: CameraPanel?
    /// Held across the camera warm-up too, so a chord repeating into it cannot stack panels.
    @ObservationIgnored private var opening: UUID?
    @ObservationIgnored private var takingPhoto = false

    init(core: AppCore) {
        self.core = core
    }

    /// The camera settles first: a panel over a starting session shows a black stage.
    func show() async {
        // A panel system UI left without key takes it back, so ↵ and Esc reach it again.
        if let panel {
            panel.makeKey()
            return
        }
        guard opening == nil else { return }
        let request = UUID()
        opening = request
        let started = await session.start()
        guard opening == request else { return }
        opening = nil
        guard !Task.isCancelled else {
            session.stop()
            return
        }
        feed = started
        canSwitchCamera = session.hasMultipleDevices
        present()
    }

    func close() {
        if opening != nil {
            opening = nil
            session.stop()
            return
        }
        guard let closing = panel else { return }
        panel = nil
        takingPhoto = false
        closing.onAction = nil
        // The camera goes with the panel, not before it: tearing it down mid-fade blanks the feed.
        closing.fadeOut(duration: Theme.Duration.exit) { [weak self] in
            // Unless a panel raised inside the fade already owns the camera.
            guard let self, opening == nil, panel == nil else { return }
            session.stop()
            feed = .noCamera
        }
    }

    func switchCamera() {
        guard panel != nil, !takingPhoto else { return }
        session.switchToNextDevice()
    }

    /// The panel goes with the shot: the command is done, and the camera light goes out with it.
    func takePhoto() {
        guard case .live = feed, let shooting = panel, !takingPhoto else { return }
        takingPhoto = true
        let mirrored = mirrored
        Task {
            guard panel === shooting else { return }
            let png = await session.capturePhoto(mirrored: mirrored)
            guard panel === shooting else { return }
            close()
            guard let png else {
                core.showMessage("Couldn't take the photo", tone: .danger)
                return
            }
            Paster.copyPNG(png)
            core.showMessage("Photo copied")
        }
    }

    private func present() {
        let hosting = NSHostingView(rootView: CameraView(coordinator: self))
        hosting.setFrameSize(hosting.fittingSize)
        let panel = CameraPanel(content: hosting)
        panel.onAction = { [weak self] action in
            guard let self else { return }
            if action == .primary { takePhoto() } else { close() }
        }
        self.panel = panel
        panel.centerOnCursorScreen()
        // Non-activating like the palette: key focus without pulling the user out of their app.
        panel.fadeIn(duration: Theme.Duration.enter) {
            panel.makeKeyAndOrderFront(nil)
            panel.orderFrontRegardless()
        }
    }
}
