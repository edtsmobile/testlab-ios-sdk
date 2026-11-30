#if canImport(UIKit)
import AVFoundation
import UIKit

/// Why the camera could not be used.
///
/// Every case is a message the pairing screen shows in the viewfinder: what is wrong and how to
/// fix it, never a dead screen (FR-050b). The QR is the only way to pair (ios-160), so each
/// message ends at the fix.
enum ScannerUnavailability: Equatable {

    /// The host app has no `NSCameraUsageDescription`. iOS **terminates** an app that asks for
    /// the camera without one, so this is checked *before* asking.
    case hostMissingUsageDescription
    case permissionDenied
    case noCamera
    case sessionFailed(String)

    var message: String {
        switch self {
        case .hostMissingUsageDescription:
            return "This app has no camera usage description, so QA Tools cannot open the "
                + "scanner. Add NSCameraUsageDescription to the app's Info.plist."
        case .permissionDenied:
            return "Camera access is off for this app. Turn it on in Settings to scan the "
                + "desktop's QR code."
        case .noCamera:
            return "This device has no usable camera, so it cannot scan the desktop's QR code."
        case .sessionFailed(let reason):
            return "The camera could not start (\(reason)). Close this and try again."
        }
    }
}

/// The QR scanner behind the pairing screen (FR-016a).
///
/// ## The check that must come first
///
/// iOS **terminates** an app that touches `AVCaptureDevice` authorisation without an
/// `NSCameraUsageDescription` in its Info.plist. That is a crash in the *host* app, caused by the
/// SDK — the exact thing FR-047 and FR-038b's spirit forbid — and a host integrating a QA SDK has
/// no particular reason to have declared camera use. So the plist is inspected before anything
/// else, and a host without the key gets an explanation instead of a crash.
final class QRScanner: NSObject {

    /// Called on the main queue with each decoded payload. The caller stops the session.
    var onCode: ((String) -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.testlabsdk.pairing.camera")
    private var device: AVCaptureDevice?
    private(set) var unavailability: ScannerUnavailability?

    /// The layer to put in the viewfinder, or `nil` when the camera is unusable.
    private(set) var previewLayer: AVCaptureVideoPreviewLayer?

    /// Whether the host declared camera use. Checked before authorisation, never after.
    static var hostDeclaresCameraUsage: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil
    }

    /// Asks for access if needed and starts the session.
    ///
    /// - Parameter completion: called on the main queue with `nil` on success, or why not.
    func start(completion: @escaping (ScannerUnavailability?) -> Void) {
        guard Self.hostDeclaresCameraUsage else {
            finish(.hostMissingUsageDescription, completion)
            return
        }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun(completion)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self = self else { return }
                granted ? self.configureAndRun(completion) : self.finish(.permissionDenied, completion)
            }
        case .denied, .restricted:
            finish(.permissionDenied, completion)
        @unknown default:
            // A status added in a future iOS is treated as "not available" rather than assumed
            // permissive — the conservative direction for a camera.
            finish(.permissionDenied, completion)
        }
    }

    func stop() {
        setTorch(on: false)
        sessionQueue.async { [weak self] in
            guard let self = self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    // MARK: - Torch (FR-016a)

    private(set) var isTorchOn = false

    /// Whether this device can light a torch at all. A device without one shows no toggle rather
    /// than an inert control (FR-050b).
    var hasTorch: Bool { device?.hasTorch ?? false }

    @discardableResult
    func setTorch(on: Bool) -> Bool {
        guard let device = device, device.hasTorch else { return false }
        do {
            try device.lockForConfiguration()
            device.torchMode = on ? .on : .off
            device.unlockForConfiguration()
            isTorchOn = on
            return true
        } catch {
            return false
        }
    }

    func toggleTorch() {
        setTorch(on: !isTorchOn)
    }

    // MARK: - Session

    private func configureAndRun(_ completion: @escaping (ScannerUnavailability?) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }

            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input)
            else {
                self.finish(.noCamera, completion)
                return
            }
            self.device = device

            let output = AVCaptureMetadataOutput()
            guard self.session.canAddOutput(output) else {
                self.finish(.sessionFailed("no metadata output"), completion)
                return
            }

            self.session.beginConfiguration()
            self.session.addInput(input)
            self.session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            // Set **after** the output is added — `metadataObjectTypes` is empty until then, and
            // assigning `.qr` before raises.
            output.metadataObjectTypes = output.availableMetadataObjectTypes.contains(.qr)
                ? [.qr]
                : []
            self.session.commitConfiguration()

            let layer = AVCaptureVideoPreviewLayer(session: self.session)
            layer.videoGravity = .resizeAspectFill

            self.session.startRunning()
            DispatchQueue.main.async {
                self.previewLayer = layer
                self.unavailability = nil
                completion(nil)
            }
        }
    }

    private func finish(
        _ reason: ScannerUnavailability, _ completion: @escaping (ScannerUnavailability?) -> Void
    ) {
        DispatchQueue.main.async {
            self.unavailability = reason
            completion(reason)
        }
    }
}

extension QRScanner: AVCaptureMetadataOutputObjectsDelegate {

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              object.type == .qr,
              let value = object.stringValue
        else { return }
        onCode?(value)
    }
}

#endif
