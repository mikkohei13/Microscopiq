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

final class CameraService: ObservableObject, @unchecked Sendable {
    let session = AVCaptureSession()

    @Published private(set) var errorMessage: String?
    @Published private(set) var isSessionRunning = false

    private let photoOutput = AVCapturePhotoOutput()
    private let sessionQueue = DispatchQueue(label: "Microscopiq.CameraService.session")
    private var inFlightPhotoDelegate: PhotoCaptureDelegate?
    private var isConfigured = false

    func setErrorMessage(_ text: String?) {
        updateErrorMessage(text)
    }

    func start() {
        updateErrorMessage(nil)

        Task {
            do {
                guard try await ensureCameraAccess() else {
                    updateErrorMessage(CameraServiceError.cameraAccessDenied.localizedDescription)
                    return
                }

                try await configureSessionIfNeeded()
                try await startSessionIfNeeded()
            } catch {
                updateErrorMessage(error.localizedDescription)
            }
        }
    }

    func stop() {
        sessionQueue.async { [service = self] in
            guard service.session.isRunning else { return }
            service.session.stopRunning()
            service.updateSessionRunning(false)
        }
    }

    func capturePhoto() async throws -> NSImage {
        guard session.isRunning else {
            throw CameraServiceError.captureFailed("Camera is not running.")
        }

        return try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async { [service = self] in
                let settings = AVCapturePhotoSettings()
                settings.maxPhotoDimensions = service.photoOutput.maxPhotoDimensions

                let delegate = PhotoCaptureDelegate { [weak service, continuation] result in
                    if let service {
                        service.sessionQueue.async { [service] in
                            service.inFlightPhotoDelegate = nil
                        }
                    }

                    switch result {
                    case .success(let image):
                        continuation.resume(returning: image)
                    case .failure(let error):
                        continuation.resume(throwing: error)
                    }
                }

                service.inFlightPhotoDelegate = delegate
                service.photoOutput.capturePhoto(with: settings, delegate: delegate)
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
            sessionQueue.async { [service = self] in
                guard !service.isConfigured else {
                    continuation.resume()
                    return
                }

                service.session.beginConfiguration()
                defer { service.session.commitConfiguration() }

                service.session.sessionPreset = .photo

                guard let device = AVCaptureDevice.default(for: .video) else {
                    continuation.resume(throwing: CameraServiceError.noVideoDevice)
                    return
                }

                do {
                    let input = try AVCaptureDeviceInput(device: device)
                    guard service.session.canAddInput(input) else {
                        continuation.resume(throwing: CameraServiceError.cannotAddInput)
                        return
                    }
                    service.session.addInput(input)
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                guard service.session.canAddOutput(service.photoOutput) else {
                    continuation.resume(throwing: CameraServiceError.cannotAddPhotoOutput)
                    return
                }
                service.session.addOutput(service.photoOutput)
                service.isConfigured = true
                continuation.resume()
            }
        }
    }

    private func startSessionIfNeeded() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async { [service = self] in
                guard !service.session.isRunning else {
                    service.updateSessionRunning(true)
                    continuation.resume()
                    return
                }

                service.session.startRunning()
                service.updateSessionRunning(service.session.isRunning)
                continuation.resume()
            }
        }
    }

    private func updateErrorMessage(_ text: String?) {
        DispatchQueue.main.async {
            self.errorMessage = text
        }
    }

    private func updateSessionRunning(_ running: Bool) {
        DispatchQueue.main.async {
            self.isSessionRunning = running
        }
    }
}

private final class PhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    private let completion: (Result<NSImage, Error>) -> Void

    init(completion: @escaping (Result<NSImage, Error>) -> Void) {
        self.completion = completion
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        if let error {
            completion(.failure(error))
            return
        }

        if let cgImage = photo.cgImageRepresentation() {
            let image = NSImage(cgImage: cgImage, size: .zero)
            completion(.success(image))
            return
        }

        if let data = photo.fileDataRepresentation(),
           let image = NSImage(data: data) {
            completion(.success(image))
            return
        }

        completion(.failure(CameraServiceError.noImageData))
    }
}
