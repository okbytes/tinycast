import AVFoundation
import AppKit

@MainActor
final class CameraSession {
    /// Settled before the panel opens, so it never swaps a stage out from under the user.
    enum Feed {
        case live(AVCaptureSession)
        case denied
        case noCamera
    }

    private let box = CaptureBox()
    private var generation: UInt64 = 0
    private(set) var hasMultipleDevices = false

    func start() async -> Feed {
        generation &+= 1
        let startGeneration = generation
        var access = Permissions.cameraAccess()
        if access == .notDetermined {
            _ = await Permissions.requestCameraAccess()
            access = Permissions.cameraAccess()
        }
        guard generation == startGeneration else { return .noCamera }
        guard access == .granted else {
            stop()
            return .denied
        }
        let preview = await withCheckedContinuation { continuation in
            box.queue.async { [box] in continuation.resume(returning: box.start()) }
        }
        guard generation == startGeneration else { return .noCamera }
        hasMultipleDevices = preview?.hasMultipleDevices ?? false
        guard let preview else { return .noCamera }
        return .live(preview.session)
    }

    func stop() {
        generation &+= 1
        hasMultipleDevices = false
        // Queue the stop even when startRunning has not yet made the session live.
        box.queue.async { [box] in box.stop() }
    }

    func switchToNextDevice() {
        box.queue.async { [box] in box.switchToNextDevice() }
    }

    /// The clipboard history recognizes PNG regardless of the camera's native encoding.
    func capturePhoto(mirrored: Bool) async -> Data? {
        let captureGeneration = generation
        let encoded: Data? = await withCheckedContinuation { continuation in
            box.queue.async { [box] in
                box.capturePhoto(mirrored: mirrored, continuation: continuation)
            }
        }
        guard generation == captureGeneration, let encoded else { return nil }
        return await Task.detached {
            NSBitmapImageRep(data: encoded)?.representation(using: .png, properties: [:])
        }.value
    }
}

/// All mutable AVFoundation state stays on this queue, including delegate completion.
private final class CaptureBox: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    /// The main actor only attaches this session to the preview layer.
    struct Preview: @unchecked Sendable {
        let session: AVCaptureSession
        let hasMultipleDevices: Bool
    }

    private struct PendingPhoto {
        let id: Int64
        let continuation: CheckedContinuation<Data?, Never>
        var data: Data?
    }

    let queue = DispatchQueue(label: "com.tinycast.camera-session", qos: .userInitiated)
    private var capture: AVCaptureSession?
    private var photoOutput: AVCapturePhotoOutput?
    private var device: AVCaptureDevice?
    private var pending: PendingPhoto?

    private var devices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices
    }

    func start() -> Preview? {
        if pending != nil { stop() }
        guard let capture = capture ?? configure() else { return nil }
        self.capture = capture
        if !capture.isRunning { capture.startRunning() }
        guard capture.isRunning else {
            stop()
            return nil
        }
        return Preview(session: capture, hasMultipleDevices: devices.count > 1)
    }

    func stop() {
        pending?.continuation.resume(returning: nil)
        pending = nil
        if let capture, capture.isRunning { capture.stopRunning() }
        capture = nil
        photoOutput = nil
    }

    /// Pick the next input only once the previous swap has committed.
    func switchToNextDevice() {
        guard let capture, let device, pending == nil else { return }
        let devices = devices
        guard devices.count > 1 else { return }
        let index = devices.firstIndex { $0.uniqueID == device.uniqueID } ?? devices.count - 1
        let next = devices[(index + 1) % devices.count]
        guard let input = try? AVCaptureDeviceInput(device: next) else { return }
        capture.beginConfiguration()
        defer { capture.commitConfiguration() }
        let previous = capture.inputs
        for existing in previous { capture.removeInput(existing) }
        if capture.canAddInput(input) {
            capture.addInput(input)
            self.device = next
        } else {
            for existing in previous where capture.canAddInput(existing) {
                capture.addInput(existing)
            }
        }
    }

    func capturePhoto(mirrored: Bool, continuation: CheckedContinuation<Data?, Never>) {
        guard pending == nil, capture?.isRunning == true, let photoOutput,
            let connection = photoOutput.connection(with: .video), connection.isActive
        else {
            continuation.resume(returning: nil)
            return
        }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
        let settings = AVCapturePhotoSettings()
        pending = PendingPhoto(id: settings.uniqueID, continuation: continuation)
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        let id = photo.resolvedSettings.uniqueID
        let data = error == nil ? photo.fileDataRepresentation() : nil
        queue.async { [self] in
            if pending?.id == id { pending?.data = data }
        }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        let id = resolvedSettings.uniqueID
        queue.async { [self] in
            guard let pending, pending.id == id else { return }
            self.pending = nil
            pending.continuation.resume(returning: error == nil ? pending.data : nil)
        }
    }

    /// Reopens on the camera last switched to, unless it has been unplugged since.
    private func configure() -> AVCaptureSession? {
        let preferred = device?.isConnected == true ? device : AVCaptureDevice.default(for: .video)
        guard let device = preferred, let input = try? AVCaptureDeviceInput(device: device)
        else { return nil }
        let capture = AVCaptureSession()
        capture.sessionPreset = .photo
        guard capture.canAddInput(input) else { return nil }
        capture.addInput(input)
        self.device = device
        let output = AVCapturePhotoOutput()
        guard capture.canAddOutput(output) else { return capture }
        capture.addOutput(output)
        photoOutput = output
        return capture
    }
}
