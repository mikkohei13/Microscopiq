import AppKit
import AVFoundation

enum CameraServiceError: LocalizedError {
    case noVideoDevice
    case cannotAddInput
    case cannotAddPhotoOutput
    case captureFailed(String)
    case noImageData
    case cameraAccessDenied

    var errorDescription: String? {
        switch self {
        case .noVideoDevice: return "No video camera found."
        case .cannotAddInput: return "Could not open the camera."
        case .cannotAddPhotoOutput: return "Could not configure photo capture."
        case .captureFailed(let message): return message
        case .noImageData: return "Could not decode captured image."
        case .cameraAccessDenied: return "Camera access is required. Allow Microscopiq to use the camera in System Settings."
        }
    }
}

@MainActor
final class CameraService: ObservableObject {
    let session: AVCaptureSession

    @Published private(set) var errorMessage: String?
    @Published private(set) var isSessionRunning = false
    @Published private(set) var previewAspectRatio: CGFloat = 4.0 / 3.0

    private let sessionQueue = DispatchQueue(label: "Microscopiq.CameraService.session")
    private let sessionCoordinator: SessionCoordinator

    init() {
        let session = AVCaptureSession()
        self.session = session
        let sessionCoordinator = SessionCoordinator(session: session)
        self.sessionCoordinator = sessionCoordinator
        sessionCoordinator.reportEvent = { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handle(event)
            }
        }
    }

    func setErrorMessage(_ text: String?) {
        errorMessage = text
    }

    func start() {
        errorMessage = nil

        Task {
            do {
                guard try await ensureCameraAccess() else {
                    errorMessage = CameraServiceError.cameraAccessDenied.localizedDescription
                    return
                }

                try await configureSessionIfNeeded()
                try await startSessionIfNeeded()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func stop() {
        let sessionCoordinator = sessionCoordinator
        sessionQueue.async {
            sessionCoordinator.stop()
        }
    }

    func capturePhoto() async throws -> NSImage {
        guard isSessionRunning else {
            throw CameraServiceError.captureFailed("Camera is not running.")
        }

        return try await withCheckedThrowingContinuation { continuation in
            let sessionCoordinator = sessionCoordinator
            sessionQueue.async {
                sessionCoordinator.capturePhoto(continuation: continuation)
            }
        }
    }

    private func ensureCameraAccess() async throws -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private func configureSessionIfNeeded() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let sessionCoordinator = sessionCoordinator
            sessionQueue.async {
                do {
                    try sessionCoordinator.configureSessionIfNeeded()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func startSessionIfNeeded() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let sessionCoordinator = sessionCoordinator
            sessionQueue.async {
                sessionCoordinator.startSessionIfNeeded()
                continuation.resume()
            }
        }
    }

    private func handle(_ event: SessionEvent) {
        switch event {
        case .errorMessage(let message):
            errorMessage = message
        case .sessionRunning(let isRunning):
            isSessionRunning = isRunning
        case .previewAspectRatio(let ratio):
            previewAspectRatio = ratio
        }
    }
}

private enum SessionEvent: Sendable {
    case errorMessage(String?)
    case sessionRunning(Bool)
    case previewAspectRatio(CGFloat)
}

private final class SessionCoordinator: @unchecked Sendable {
    private let session: AVCaptureSession
    private let photoOutput = AVCapturePhotoOutput()
    var reportEvent: @Sendable (SessionEvent) -> Void = { _ in }

    private var inFlightPhotoDelegates: [Int64: PhotoCaptureDelegate] = [:]
    private var isConfigured = false
    private var connectedDevice: AVCaptureDevice?
    private var sessionNotificationObservers: [NSObjectProtocol] = []
    private var sessionNotificationsRegistered = false

    init(session: AVCaptureSession) {
        self.session = session
    }

    func stop() {
        unregisterSessionNotificationsLocked()
        guard session.isRunning else { return }
        session.stopRunning()
        report(.sessionRunning(false))
    }

    func capturePhoto(continuation: CheckedContinuation<NSImage, Error>) {
        let settings = AVCapturePhotoSettings()
        if photoOutput.maxPhotoDimensions.width > 0,
           photoOutput.maxPhotoDimensions.height > 0 {
            settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
        }

        let delegate = PhotoCaptureDelegate(
            continuation: continuation,
            cleanup: { [weak self] uniqueID in
                self?.inFlightPhotoDelegates.removeValue(forKey: uniqueID)
            }
        )

        inFlightPhotoDelegates[settings.uniqueID] = delegate
        photoOutput.capturePhoto(with: settings, delegate: delegate)
    }

    func configureSessionIfNeeded() throws {
        guard !isConfigured else { return }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.sessionPreset = .photo

        guard let device = AVCaptureDevice.default(for: .video) else {
            throw CameraServiceError.noVideoDevice
        }

        let dimensions = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        if dimensions.width > 0, dimensions.height > 0 {
            report(.previewAspectRatio(CGFloat(dimensions.width) / CGFloat(dimensions.height)))
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                throw CameraServiceError.cannotAddInput
            }
            session.addInput(input)
            connectedDevice = device
        } catch {
            throw error
        }

        guard session.canAddOutput(photoOutput) else {
            throw CameraServiceError.cannotAddPhotoOutput
        }
        session.addOutput(photoOutput)
        photoOutput.maxPhotoQualityPrioritization = .quality
        isConfigured = true
    }

    func startSessionIfNeeded() {
        guard !session.isRunning else {
            report(.sessionRunning(true))
            registerSessionNotificationsLocked()
            return
        }

        session.startRunning()
        report(.sessionRunning(session.isRunning))
        registerSessionNotificationsLocked()
    }

    private func registerSessionNotificationsLocked() {
        guard !sessionNotificationsRegistered else { return }
        guard connectedDevice != nil else { return }

        let center = NotificationCenter.default
        let captureSession = session
        let device = connectedDevice

        let runtimeError = center.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: captureSession,
            queue: nil
        ) { [weak self] notification in
            self?.handleRuntimeErrorNotification(notification)
        }
        sessionNotificationObservers.append(runtimeError)

        if let device {
            let disconnected = center.addObserver(
                forName: AVCaptureDevice.wasDisconnectedNotification,
                object: device,
                queue: nil
            ) { [weak self] notification in
                self?.handleDeviceDisconnectedNotification(notification)
            }
            sessionNotificationObservers.append(disconnected)
        }

        let interrupted = center.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: captureSession,
            queue: nil
        ) { [weak self] notification in
            self?.handleSessionInterruptedNotification(notification)
        }
        sessionNotificationObservers.append(interrupted)

        let interruptionEnded = center.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: captureSession,
            queue: nil
        ) { [weak self] notification in
            self?.handleSessionInterruptionEndedNotification(notification)
        }
        sessionNotificationObservers.append(interruptionEnded)

        sessionNotificationsRegistered = true
    }

    private func unregisterSessionNotificationsLocked() {
        guard sessionNotificationsRegistered else { return }
        for observer in sessionNotificationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        sessionNotificationObservers.removeAll()
        sessionNotificationsRegistered = false
    }

    private func handleRuntimeErrorNotification(_ notification: Notification) {
        let message: String
        if let error = notification.userInfo?[AVCaptureSessionErrorKey] as? Error {
            message = "Camera error: \(error.localizedDescription)"
        } else {
            message = "Camera session error."
        }
        report(.errorMessage(message))
        report(.sessionRunning(session.isRunning))
    }

    private func handleDeviceDisconnectedNotification(_ notification: Notification) {
        guard let disconnected = notification.object as? AVCaptureDevice,
              let connected = connectedDevice,
              disconnected.uniqueID == connected.uniqueID else {
            return
        }
        report(.errorMessage("Camera disconnected. Reconnect the USB device, then close and reopen this window."))
        if session.isRunning {
            session.stopRunning()
        }
        report(.sessionRunning(false))
    }

    private func handleSessionInterruptedNotification(_: Notification) {
        report(.errorMessage("Camera session was interrupted."))
        report(.sessionRunning(session.isRunning))
    }

    private func handleSessionInterruptionEndedNotification(_ notification: Notification) {
        guard notification.object as? AVCaptureSession === session else { return }
        report(.errorMessage(nil))
        if !session.isRunning {
            session.startRunning()
        }
        report(.sessionRunning(session.isRunning))
    }

    private func report(_ event: SessionEvent) {
        reportEvent(event)
    }
}

private final class PhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    private let continuation: CheckedContinuation<NSImage, Error>
    private let cleanup: (Int64) -> Void
    private var capturedImage: NSImage?
    private var processingError: Error?
    private var completed = false

    init(
        continuation: CheckedContinuation<NSImage, Error>,
        cleanup: @escaping (Int64) -> Void
    ) {
        self.continuation = continuation
        self.cleanup = cleanup
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        if let error {
            processingError = error
            return
        }

        if let cgImage = photo.cgImageRepresentation() {
            capturedImage = NSImage(cgImage: cgImage, size: .zero)
            return
        }

        if let data = photo.fileDataRepresentation(),
           let image = NSImage(data: data) {
            capturedImage = image
            return
        }

        processingError = CameraServiceError.noImageData
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        guard !completed else { return }
        completed = true
        defer { cleanup(resolvedSettings.uniqueID) }

        if let error {
            continuation.resume(throwing: error)
            return
        }

        if let processingError {
            continuation.resume(throwing: processingError)
            return
        }

        guard let capturedImage else {
            continuation.resume(throwing: CameraServiceError.noImageData)
            return
        }

        continuation.resume(returning: capturedImage)
    }
}
