# Microscopiq
Camera app

## Development note
`CameraService` is `@MainActor`, but AVFoundation session configuration and capture work still run on its private `sessionQueue` through `SessionCoordinator`. Keep UI-observable state on the main actor, and keep `AVCaptureSession`, photo delegates, and notification-driven session mutations inside the queue-owned coordinator. Avoid reintroducing `@unchecked Sendable` on the whole service, because that would suppress compiler checks for future cross-thread mistakes.
