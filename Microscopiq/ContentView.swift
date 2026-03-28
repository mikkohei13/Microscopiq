import AppKit
import SwiftUI

struct ContentView: View {
    @StateObject private var camera = CameraService()

    var body: some View {
        ZStack {
            Color.black
            VideoPreviewView(session: camera.session)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let message = camera.errorMessage {
                Text(message)
                    .foregroundStyle(.white)
                    .padding()
                    .background(.black.opacity(0.6))
            }

            Button("Capture") {
                Task { await captureAndSave() }
            }
            .keyboardShortcut(.defaultAction)
            .opacity(0.01)
            .frame(width: 1, height: 1)
            .accessibilityLabel("Capture")
        }
        .onAppear {
            camera.start()
        }
        .onDisappear {
            camera.stop()
        }
    }

    @MainActor
    private func captureAndSave() async {
        camera.setErrorMessage(nil)
        do {
            let image = try await camera.capturePhoto()
            try ImageSaveService.savePNG(image)
        } catch {
            camera.setErrorMessage(error.localizedDescription)
        }
    }
}

enum ImageSaveService {
    static func savePNG(_ image: NSImage) throws {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Pictures/Microscopiq", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let name = "Microscopiq_\(formatter.string(from: Date())).png"
        let url = base.appendingPathComponent(name)

        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            throw CameraServiceError.noImageData
        }
        try png.write(to: url, options: .atomic)
    }
}

#Preview {
    ContentView()
}
