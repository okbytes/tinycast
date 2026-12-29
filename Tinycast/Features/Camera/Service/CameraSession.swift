import AVFoundation
import AppKit

/// `AVCaptureSession` is not `Sendable`, so the blocking calls go off main behind a box.
@MainActor
final class CameraSession {
    /// Settled before the panel opens, so it never swaps a stage out from under the user.
    enum Feed {
        case live(AVCaptureSession)
        case denied
        case noCamera
    }

    /// Every camera the Mac offers right now, in the order `switchToNextDevice` cycles them.
    static var devices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices
    }

    private let queue = DispatchQueue(label: "com.tinycast.camera-session", qos: .userInitiated)
    private var generation: UInt64 = 0
    private var capture: AVCaptureSession?
    private var photoOutput: AVCapturePhotoOutput?
    private var device: AVCaptureDevice?
    private var pendingPhoto: PhotoCapture?

    /// Blocking on `startRunning` is the point: the first frame is video, not black.
    func start() async -> Feed {
        generation &+= 1
        let startGeneration = generation
        var access = Permissions.cameraAccess()
        if access == .notDetermined {
            _ = await Permissions.requestCameraAccess()
            access = Permissions.cameraAccess()
        }
        guard generation == startGeneration else { return .noCamera }
        guard access == .granted else { return .denied }
        guard let capture = capture ?? configure() else { return .noCamera }
        self.capture = capture
        guard !capture.isRunning else { return .live(capture) }
        let box = CaptureBox(session: capture)
        await runOnQueue { box.session.startRunning() }
        guard generation == startGeneration else {
            // Only stop if `stop()` released this session, never if a newer `start()` adopted it.
            if self.capture !== capture {
                queue.async { if box.session.isRunning { box.session.stopRunning() } }
            }
            return .noCamera
        }
        return .live(capture)
    }

    func stop() {
        generation &+= 1
        guard let capture else { return }
        // Every open rebuilds through `configure`, which skips a camera unplugged since.
        self.capture = nil
        photoOutput = nil
        // Always enqueue stop: an in-flight `startRunning` may not have flipped `isRunning` yet.
        let box = CaptureBox(session: capture)
        queue.async {
            if box.session.isRunning { box.session.stopRunning() }
        }
    }

    var hasMultipleDevices: Bool { Self.devices.count > 1 }

    /// Only the input swaps: the session keeps running, so the stage never blanks to black.
    func switchToNextDevice() async {
        let devices = Self.devices
        guard devices.count > 1, let capture, let device else { return }
        let swapGeneration = generation
        // A device the discovery session does not list wraps to the first one rather than sticking.
        let index = devices.firstIndex(of: device) ?? devices.count - 1
        let next = devices[(index + 1) % devices.count]
        guard let input = try? AVCaptureDeviceInput(device: next) else { return }
        let box = CaptureBox(session: capture, input: input)
        let swapped = await runOnQueue { () -> Bool in
            box.session.beginConfiguration()
            defer { box.session.commitConfiguration() }
            let previousInputs = box.session.inputs
            for existing in previousInputs { box.session.removeInput(existing) }
            if let input = box.input, box.session.canAddInput(input) {
                box.session.addInput(input)
                return true
            }
            for previous in previousInputs where box.session.canAddInput(previous) {
                box.session.addInput(previous)
            }
            return false
        }
        guard swapped, generation == swapGeneration, self.capture === capture else { return }
        self.device = next
    }

    /// Serializes every `AVCaptureSession` mutation off-main on one FIFO queue.
    private func runOnQueue<Value: Sendable>(
        _ work: @escaping @Sendable () -> Value
    ) async -> Value {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    /// PNG rather than the camera's own encoding, so the clipboard history records it as an image.
    func capturePhoto(mirrored: Bool) async -> Data? {
        guard let photoOutput, capture?.isRunning == true else { return nil }
        if let connection = photoOutput.connection(with: .video),
            connection.isVideoMirroringSupported
        {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
        let capture = PhotoCapture()
        pendingPhoto = capture
        defer { pendingPhoto = nil }
        guard let encoded = await capture.take(from: photoOutput) else { return nil }
        return await Task.detached {
            NSBitmapImageRep(data: encoded)?.representation(using: .png, properties: [:])
        }.value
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

/// Confined to this file: those calls are all that touch capture objects off main.
private struct CaptureBox: @unchecked Sendable {
    let session: AVCaptureSession
    var input: AVCaptureDeviceInput?
}

/// Unchecked because the continuation is written on main and read once on AVFoundation's queue.
private final class PhotoCapture: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<Data?, Never>?

    @MainActor
    func take(from output: AVCapturePhotoOutput) async -> Data? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            output.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
        }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        continuation?.resume(returning: error == nil ? photo.fileDataRepresentation() : nil)
        continuation = nil
    }
}
