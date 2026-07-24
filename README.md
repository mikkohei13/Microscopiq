# Microscopiq

**Replaced by in-browser app https://github.com/mikkohei13/microscopiq-web**

macOS app for capturing still images from a microscope camera with a live preview.

**Capture:** Single shot or burst (number of frames and interval between frames are configurable). Primary capture is bound to Return; Space cancels an in-progress burst.

**Calibration:** You enter a known distance in millimeters and align a line on the preview to that distance. After calibration, each saved PNG includes a small **~1 mm** scale bar burned into the image so exported files carry a length reference.

**Measurement:** With calibration active, you can draw lines on the preview to read distances in millimeters. Measurements are for on-screen review.

**Output:** PNG files are written to `~/Pictures/Microscopiq/` with timestamped filenames.

## Development note

`CameraService` is `@MainActor`, but AVFoundation session configuration and capture work still run on its private `sessionQueue` through `SessionCoordinator`. Keep UI-observable state on the main actor, and keep `AVCaptureSession`, photo delegates, and notification-driven session mutations inside the queue-owned coordinator. Avoid reintroducing `@unchecked Sendable` on the whole service, because that would suppress compiler checks for future cross-thread mistakes.
