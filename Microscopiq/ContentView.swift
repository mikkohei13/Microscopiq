import AppKit
import SwiftUI

struct ContentView: View {
    private static let defaultBurstCount = 3
    private static let defaultBurstInterval = 1.0

    private enum CaptureMode: String, CaseIterable, Identifiable {
        case normal
        case burst

        var id: String { rawValue }

        var title: String {
            switch self {
            case .normal: "Normal"
            case .burst: "Burst"
            }
        }
    }

    @StateObject private var camera = CameraService()
    @State private var captureMode: CaptureMode = .normal
    @State private var burstCount = ContentView.defaultBurstCount
    @State private var burstInterval = ContentView.defaultBurstInterval
    @State private var burstCountText = "\(ContentView.defaultBurstCount)"
    @State private var burstIntervalText = String(format: "%.1f", ContentView.defaultBurstInterval)
    @State private var burstTask: Task<Void, Never>?
    @State private var burstProgress = 0
    @State private var captureIndicatorVisible = false
    @FocusState private var focusedField: FocusedField?

    private enum FocusedField: Hashable {
        case burstCount
        case burstInterval
    }

    var body: some View {
        ZStack {
            Color.black
            VideoPreviewView(session: camera.session)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack {
                HStack(alignment: .top, spacing: 16) {
                    controlPanel
                    Spacer()
                    captureIndicator
                }
                .padding(20)

                Spacer()
            }

            if let message = camera.errorMessage {
                Text(message)
                    .foregroundStyle(.black)
                    .padding()
                    .background(.white.opacity(0.72))
            }

            Button("Handle Capture") {
                handlePrimaryAction()
            }
            .keyboardShortcut(.defaultAction)
            .opacity(0.01)
            .frame(width: 1, height: 1)
            .accessibilityLabel("Capture")

            Button("Cancel Burst") {
                cancelBurst(clearError: false)
            }
            .keyboardShortcut(.space, modifiers: [])
            .opacity(0.01)
            .frame(width: 1, height: 1)
            .accessibilityLabel("Cancel Burst")
        }
        .onAppear {
            camera.start()
        }
        .onDisappear {
            cancelBurst(clearError: false)
            camera.stop()
        }
        .onChange(of: captureMode) {
            focusedField = nil
        }
        .onChange(of: burstCountText) {
            validateBurstCountInput()
        }
    }

    @MainActor
    private var controlPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Mode", selection: $captureMode) {
                ForEach(CaptureMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(burstTask != nil)

            Text(captureMode == .normal ? "Press Return to capture one photo." : "Press Return to start burst. Press Space to cancel.")
                .font(.system(size: 12))
                .foregroundStyle(.black.opacity(0.72))

            if captureMode == .burst {
                VStack(alignment: .leading, spacing: 10) {
                    burstSettingField(
                        title: "Images",
                        text: $burstCountText,
                        prompt: "1-30",
                        field: .burstCount,
                        isDisabled: burstTask != nil,
                        onSubmit: sanitizeBurstCount
                    )

                    burstSettingField(
                        title: "Interval",
                        text: $burstIntervalText,
                        prompt: "0.1-1.0",
                        field: .burstInterval,
                        isDisabled: burstTask != nil,
                        onSubmit: sanitizeBurstInterval
                    )

                    if burstTask != nil {
                        Text("Burst in progress \(burstProgress)/\(burstCount)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.black.opacity(0.86))
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: 320, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @MainActor
    private var captureIndicator: some View {
        Circle()
            .fill(.black)
            .frame(width: 12, height: 12)
            .overlay {
                Circle()
                    .stroke(.black.opacity(0.25), lineWidth: 8)
                    .scaleEffect(captureIndicatorVisible ? 1.8 : 0.9)
                    .opacity(captureIndicatorVisible ? 0 : 0.45)
            }
            .opacity(captureIndicatorVisible ? 0.95 : 0.22)
            .animation(.easeOut(duration: 0.32), value: captureIndicatorVisible)
            .padding(12)
            .background(.white.opacity(0.34), in: Circle())
    }

    @MainActor
    private func burstSettingField(
        title: String,
        text: Binding<String>,
        prompt: String,
        field: FocusedField,
        isDisabled: Bool,
        onSubmit: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.black.opacity(0.8))

            TextField(prompt, text: text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 88)
                .focused($focusedField, equals: field)
                .disabled(isDisabled)
                .onSubmit {
                    onSubmit()
                    handleBurstFieldSubmit()
                }
                .onChange(of: focusedField) {
                    guard focusedField != field else { return }
                    onSubmit()
                }
        }
    }

    @MainActor
    private func handlePrimaryAction() {
        guard burstTask == nil else { return }
        focusedField = nil
        camera.setErrorMessage(nil)

        switch captureMode {
        case .normal:
            Task { await captureAndSave() }
        case .burst:
            sanitizeBurstCount()
            sanitizeBurstInterval()
            startBurstCapture()
        }
    }

    @MainActor
    private func handleBurstFieldSubmit() {
        guard captureMode == .burst, burstTask == nil else { return }
        focusedField = nil
        handlePrimaryAction()
    }

    @MainActor
    private func captureAndSave() async {
        camera.setErrorMessage(nil)
        do {
            let image = try await camera.capturePhoto()
            try ImageSaveService.savePNG(image)
            showCaptureIndicator()
        } catch {
            camera.setErrorMessage(error.localizedDescription)
        }
    }

    @MainActor
    private func startBurstCapture() {
        burstProgress = 0
        burstTask = Task {
            for index in 0..<burstCount {
                if Task.isCancelled { break }

                await captureAndSave()
                await MainActor.run {
                    burstProgress = index + 1
                }

                if index == burstCount - 1 { break }

                let interval = UInt64((burstInterval * 1_000_000_000).rounded())
                do {
                    try await Task.sleep(nanoseconds: interval)
                } catch {
                    break
                }
            }

            await MainActor.run {
                if Task.isCancelled {
                    burstProgress = 0
                }
                burstTask = nil
            }
        }
    }

    @MainActor
    private func cancelBurst(clearError: Bool) {
        burstTask?.cancel()
        burstTask = nil
        burstProgress = 0
        if clearError {
            camera.setErrorMessage(nil)
        }
    }

    @MainActor
    private func sanitizeBurstCount() {
        validateBurstCountInput()
    }

    @MainActor
    private func sanitizeBurstInterval() {
        validateBurstIntervalInput()
    }

    @MainActor
    private func validateBurstCountInput() {
        guard let parsedValue = Int(burstCountText), (1...30).contains(parsedValue), burstCountText == "\(parsedValue)" else {
            resetBurstCountToDefault()
            return
        }

        burstCount = parsedValue
    }

    @MainActor
    private func validateBurstIntervalInput() {
        guard focusedField != .burstInterval else { return }

        guard let parsedValue = Double(burstIntervalText),
              (0.1...1.0).contains(parsedValue),
              abs((parsedValue * 10).rounded() - parsedValue * 10) < 0.0001,
              burstIntervalText == formattedInterval(parsedValue) else {
            resetBurstIntervalToDefault()
            return
        }

        burstInterval = parsedValue
    }

    @MainActor
    private func resetBurstCountToDefault() {
        burstCount = ContentView.defaultBurstCount
        burstCountText = "\(ContentView.defaultBurstCount)"
    }

    @MainActor
    private func resetBurstIntervalToDefault() {
        burstInterval = ContentView.defaultBurstInterval
        burstIntervalText = formattedInterval(ContentView.defaultBurstInterval)
    }

    private func formattedInterval(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    @MainActor
    private func showCaptureIndicator() {
        captureIndicatorVisible = true

        Task {
            try? await Task.sleep(nanoseconds: 220_000_000)
            await MainActor.run {
                captureIndicatorVisible = false
            }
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
        formatter.dateFormat = "yyyyMMdd_HHmmss_SSS"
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
