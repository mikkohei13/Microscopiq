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

    private enum CalibrationState {
        case inactive
        case enteringSize
        case adjusting
        case calibrated
    }

    struct MeasurementLine: Identifiable, Equatable {
        let id: UUID
        var startPoint: CGPoint
        var endPoint: CGPoint

        init(id: UUID = UUID(), startPoint: CGPoint, endPoint: CGPoint) {
            self.id = id
            self.startPoint = startPoint
            self.endPoint = endPoint
        }
    }

    private enum FocusedField: Hashable {
        case burstCount
        case burstInterval
        case calibrationMillimeters
    }

    @StateObject private var camera = CameraService()
    @State private var captureMode: CaptureMode = .normal
    @State private var burstCount = ContentView.defaultBurstCount
    @State private var burstInterval = ContentView.defaultBurstInterval
    @State private var burstCountText = "\(ContentView.defaultBurstCount)"
    @State private var burstIntervalText = String(format: "%.1f", ContentView.defaultBurstInterval)
    @State private var burstTask: Task<Void, Never>?
    @State private var burstProgress = 0
    @State private var flashOpacity = 0.0
    @State private var flashTask: Task<Void, Never>?
    @State private var calibrationState: CalibrationState = .inactive
    @State private var calibrationMillimetersText = ""
    @State private var calibrationMillimeters: Int?
    @State private var calibrationStartPoint = CGPoint(x: 0.25, y: 0.5)
    @State private var calibrationEndPoint = CGPoint(x: 0.75, y: 0.5)
    @State private var calibratedImageWidthMillimeters: Int?
    @State private var isMeasurementModeEnabled = false
    @State private var measurementLines: [MeasurementLine] = []
    @FocusState private var focusedField: FocusedField?

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                VideoPreviewView(session: camera.session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let message = camera.errorMessage {
                    Text(message)
                        .foregroundStyle(.black)
                        .padding()
                        .background(.white.opacity(0.72))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                GeometryReader { geometry in
                    calibrationOverlay(in: geometry.size)
                }
            }

            controlBar
        }
        .overlay {
            keyboardShortcuts
        }
        .sheet(isPresented: calibrationSheetPresented) {
            calibrationInputSheet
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
    private var keyboardShortcuts: some View {
        ZStack {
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
    }

    @MainActor
    private var controlBar: some View {
        HStack(alignment: .center, spacing: 20) {
            Picker("Mode", selection: $captureMode) {
                ForEach(CaptureMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(burstTask != nil)

            if captureMode == .burst {
                HStack(alignment: .center, spacing: 14) {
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
                }
            }

            Spacer(minLength: 0)

            if captureMode == .burst, burstTask != nil {
                Text("Burst in progress \(burstProgress)/\(burstCount)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.86))
            }

            calibrationControls
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
        .overlay {
            Color.red
                .opacity(flashOpacity)
                .allowsHitTesting(false)
        }
    }

    @MainActor
    private var calibrationControls: some View {
        HStack(alignment: .center, spacing: 12) {
            if let calibratedImageWidthMillimeters {
                Text("Calibrated image width \(calibratedImageWidthMillimeters) mm")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.86))
            } else if let calibrationMillimeters, calibrationState != .enteringSize {
                Text("Reference \(calibrationMillimeters) mm")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.8))
            }

            switch calibrationState {
            case .inactive, .calibrated:
                Button("Calibrate") {
                    beginCalibration()
                }
                .disabled(burstTask != nil || !camera.isSessionRunning)
            case .enteringSize:
                Button("Calibrate") {
                    beginCalibration()
                }
                .disabled(true)
            case .adjusting:
                Button("Ready") {
                    finalizeCalibration()
                }
                .disabled(calibrationScaleFactor == nil)
            }

            if calibrationState == .calibrated, calibrationScaleFactor != nil {
                if isMeasurementModeEnabled {
                    Text("Drag on image to add a measurement")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.8))

                    Button("Clear") {
                        measurementLines.removeAll()
                    }
                    .disabled(measurementLines.isEmpty)

                    Button("Done") {
                        isMeasurementModeEnabled = false
                    }
                } else {
                    Button("Measure") {
                        isMeasurementModeEnabled = true
                    }
                    .disabled(burstTask != nil)
                }
            }
        }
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
        HStack(alignment: .center, spacing: 8) {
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
    private func calibrationOverlay(in size: CGSize) -> some View {
        let imageRect = fittedImageRect(in: size, aspectRatio: camera.previewAspectRatio)
        let oneMillimeterLength = referenceLineLength(for: imageRect.width)

        return ZStack {
            if calibrationState == .adjusting, let calibrationMillimeters {
                Text("\(calibrationMillimeters) mm reference")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.65), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.leading, imageRect.minX + 16)
                    .padding(.top, imageRect.minY + 16)
                    .allowsHitTesting(false)
            }

            if calibrationState == .adjusting || calibrationState == .calibrated {
                CalibrationOverlayView(
                    imageRect: imageRect,
                    startPoint: $calibrationStartPoint,
                    endPoint: $calibrationEndPoint,
                    showsHandles: calibrationState == .adjusting,
                    referenceLineLength: oneMillimeterLength,
                    showsReferenceLine: calibrationState == .calibrated && oneMillimeterLength > 0
                )
            }

            if isMeasurementModeEnabled, let calibrationScaleFactor {
                MeasurementOverlayView(
                    imageRect: imageRect,
                    lines: $measurementLines,
                    millimetersPerNormalizedUnit: calibrationScaleFactor,
                    aspectRatio: camera.previewAspectRatio
                )
            }
        }
    }

    @MainActor
    private var calibrationInputSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Calibration")
                .font(.title2.weight(.semibold))

            Text("Enter the ruler distance in millimeters.")
                .foregroundStyle(.secondary)

            TextField("1-100", text: $calibrationMillimetersText)
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .calibrationMillimeters)
                .onSubmit {
                    proceedWithCalibrationInput()
                }

            HStack {
                Spacer()

                Button("Cancel") {
                    cancelCalibrationInput()
                }

                Button("Proceed") {
                    proceedWithCalibrationInput()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(parsedCalibrationMillimeters == nil)
            }
        }
        .padding(24)
        .frame(width: 320)
        .onAppear {
            focusedField = .calibrationMillimeters
        }
    }

    private var calibrationSheetPresented: Binding<Bool> {
        Binding(
            get: { calibrationState == .enteringSize },
            set: { isPresented in
                if !isPresented, calibrationState == .enteringSize {
                    cancelCalibrationInput()
                }
            }
        )
    }

    private var parsedCalibrationMillimeters: Int? {
        guard let value = Int(calibrationMillimetersText), (1...100).contains(value) else {
            return nil
        }
        return value
    }

    private var calibrationScaleFactor: Double? {
        guard let calibrationMillimeters else { return nil }

        let dx = Double(calibrationEndPoint.x - calibrationStartPoint.x)
        let dy = Double(calibrationEndPoint.y - calibrationStartPoint.y)
        let aspectRatio = Double(camera.previewAspectRatio)
        let normalizedLength = sqrt((dx * dx) + ((dy / aspectRatio) * (dy / aspectRatio)))

        guard normalizedLength > 0.0001 else { return nil }
        return Double(calibrationMillimeters) / normalizedLength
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
            triggerCaptureFlash()
            try ImageSaveService.savePNG(image, calibratedImageWidthMillimeters: calibratedImageWidthMillimeters)
        } catch {
            camera.setErrorMessage(error.localizedDescription)
        }
    }

    @MainActor
    private func triggerCaptureFlash() {
        flashTask?.cancel()
        flashTask = Task {
            withAnimation(.easeInOut(duration: 0.1)) {
                flashOpacity = 1
            }

            try? await Task.sleep(nanoseconds: 100_000_000)

            withAnimation(.easeInOut(duration: 0.1)) {
                flashOpacity = 0
            }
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
    private func beginCalibration() {
        calibrationMillimetersText = calibrationMillimeters.map(String.init) ?? ""
        calibrationMillimeters = nil
        calibratedImageWidthMillimeters = nil
        isMeasurementModeEnabled = false
        measurementLines.removeAll()
        calibrationStartPoint = CGPoint(x: 0.25, y: 0.5)
        calibrationEndPoint = CGPoint(x: 0.75, y: 0.5)
        calibrationState = .enteringSize
    }

    @MainActor
    private func cancelCalibrationInput() {
        calibrationMillimetersText = ""
        calibrationMillimeters = nil
        calibratedImageWidthMillimeters = nil
        isMeasurementModeEnabled = false
        measurementLines.removeAll()
        calibrationState = .inactive
        focusedField = nil
    }

    @MainActor
    private func proceedWithCalibrationInput() {
        guard let parsedCalibrationMillimeters else { return }

        calibrationMillimeters = parsedCalibrationMillimeters
        calibratedImageWidthMillimeters = nil
        isMeasurementModeEnabled = false
        measurementLines.removeAll()
        calibrationStartPoint = CGPoint(x: 0.25, y: 0.5)
        calibrationEndPoint = CGPoint(x: 0.75, y: 0.5)
        calibrationState = .adjusting
        focusedField = nil
    }

    @MainActor
    private func finalizeCalibration() {
        guard let calibrationScaleFactor else { return }

        calibratedImageWidthMillimeters = Int(calibrationScaleFactor.rounded())
        calibrationState = .calibrated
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

    private func referenceLineLength(for imageWidth: CGFloat) -> CGFloat {
        guard let calibratedImageWidthMillimeters, calibratedImageWidthMillimeters > 0 else {
            return 0
        }

        return imageWidth / CGFloat(calibratedImageWidthMillimeters)
    }

    private func fittedImageRect(in size: CGSize, aspectRatio: CGFloat) -> CGRect {
        guard size.width > 0, size.height > 0, aspectRatio > 0 else {
            return .zero
        }

        let containerAspectRatio = size.width / size.height
        if containerAspectRatio > aspectRatio {
            let height = size.height
            let width = height * aspectRatio
            return CGRect(x: (size.width - width) / 2, y: 0, width: width, height: height)
        } else {
            let width = size.width
            let height = width / aspectRatio
            return CGRect(x: 0, y: (size.height - height) / 2, width: width, height: height)
        }
    }
}

private struct CalibrationOverlayView: View {
    let imageRect: CGRect
    @Binding var startPoint: CGPoint
    @Binding var endPoint: CGPoint
    let showsHandles: Bool
    let referenceLineLength: CGFloat
    let showsReferenceLine: Bool

    private let handleDiameter: CGFloat = 18

    var body: some View {
        ZStack {
            if showsHandles {
                Path { path in
                    path.move(to: point(for: startPoint))
                    path.addLine(to: point(for: endPoint))
                }
                .stroke(.yellow, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .shadow(color: .black.opacity(0.5), radius: 4)
            }

            if showsHandles {
                handle(for: $startPoint)
                handle(for: $endPoint)
            }

            if showsReferenceLine {
                DualReferenceLine(length: referenceLineLength)
                    .frame(width: imageRect.width, height: imageRect.height, alignment: .topLeading)
                    .position(
                        x: imageRect.midX,
                        y: imageRect.midY
                    )
                    .padding(.top, 20)
                    .padding(.leading, 20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func handle(for binding: Binding<CGPoint>) -> some View {
        Circle()
            .fill(.white)
            .overlay {
                Circle()
                    .stroke(.yellow, lineWidth: 3)
            }
            .frame(width: handleDiameter, height: handleDiameter)
            .contentShape(Circle())
            .position(point(for: binding.wrappedValue))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        binding.wrappedValue = normalizedPoint(for: value.location)
                    }
            )
    }

    private func point(for normalizedPoint: CGPoint) -> CGPoint {
        CGPoint(
            x: imageRect.minX + (normalizedPoint.x * imageRect.width),
            y: imageRect.minY + (normalizedPoint.y * imageRect.height)
        )
    }

    private func normalizedPoint(for location: CGPoint) -> CGPoint {
        guard imageRect.width > 0, imageRect.height > 0 else { return .zero }

        let clampedX = min(max(location.x, imageRect.minX), imageRect.maxX)
        let clampedY = min(max(location.y, imageRect.minY), imageRect.maxY)

        return CGPoint(
            x: (clampedX - imageRect.minX) / imageRect.width,
            y: (clampedY - imageRect.minY) / imageRect.height
        )
    }
}

private struct DualReferenceLine: View {
    let length: CGFloat

    var body: some View {
        VStack(spacing: 6) {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(.white)
                    .frame(width: max(length, 1), height: 2)
                Rectangle()
                    .fill(.black)
                    .frame(width: max(length, 1), height: 2)
            }
            .shadow(color: .black.opacity(0.35), radius: 1)

            Text("~1 mm")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.black)
                .shadow(color: .white.opacity(0.95), radius: 2)
                .shadow(color: .white.opacity(0.95), radius: 4)
        }
    }
}

private struct MeasurementOverlayView: View {
    let imageRect: CGRect
    @Binding var lines: [ContentView.MeasurementLine]
    let millimetersPerNormalizedUnit: Double
    let aspectRatio: CGFloat

    @State private var draftLineID: UUID?

    private let handleDiameter: CGFloat = 16

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .gesture(drawingGesture)

            ForEach($lines) { $line in
                lineView(for: $line)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func lineView(for line: Binding<ContentView.MeasurementLine>) -> some View {
        let start = point(for: line.wrappedValue.startPoint)
        let end = point(for: line.wrappedValue.endPoint)
        let labelPoint = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)

        return ZStack {
            Path { path in
                path.move(to: start)
                path.addLine(to: end)
            }
            .stroke(.green, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            .shadow(color: .black.opacity(0.45), radius: 4)

            measurementLabel(for: line.wrappedValue)
                .position(labelPosition(for: labelPoint))

            handle(for: line.startPoint)
            handle(for: line.endPoint)
        }
    }

    private func measurementLabel(for line: ContentView.MeasurementLine) -> some View {
        Text(formattedMeasurement(for: line))
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.black.opacity(0.72), in: Capsule())
            .allowsHitTesting(false)
    }

    private func handle(for binding: Binding<CGPoint>) -> some View {
        Circle()
            .fill(.white)
            .overlay {
                Circle()
                    .stroke(.green, lineWidth: 3)
            }
            .frame(width: handleDiameter, height: handleDiameter)
            .contentShape(Circle())
            .position(point(for: binding.wrappedValue))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        binding.wrappedValue = normalizedPoint(for: value.location)
                    }
            )
    }

    private var drawingGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard imageRect.contains(value.startLocation) || draftLineID != nil else { return }

                let startPoint = normalizedPoint(for: value.startLocation)
                let endPoint = normalizedPoint(for: value.location)

                if let draftLineID,
                   let index = lines.firstIndex(where: { $0.id == draftLineID }) {
                    lines[index].endPoint = endPoint
                } else {
                    let line = ContentView.MeasurementLine(startPoint: startPoint, endPoint: endPoint)
                    lines.append(line)
                    draftLineID = line.id
                }
            }
            .onEnded { value in
                guard let draftLineID else { return }
                defer { self.draftLineID = nil }

                let endPoint = normalizedPoint(for: value.location)
                if let index = lines.firstIndex(where: { $0.id == draftLineID }) {
                    lines[index].endPoint = endPoint
                    let length = measurementLength(for: lines[index])
                    if length < 0.01 {
                        lines.remove(at: index)
                    }
                }
            }
    }

    private func measurementLength(for line: ContentView.MeasurementLine) -> Double {
        let dx = Double(line.endPoint.x - line.startPoint.x)
        let dy = Double(line.endPoint.y - line.startPoint.y)
        let adjustedDy = dy / Double(aspectRatio)
        let normalizedLength = sqrt((dx * dx) + (adjustedDy * adjustedDy))
        return normalizedLength * millimetersPerNormalizedUnit
    }

    private func formattedMeasurement(for line: ContentView.MeasurementLine) -> String {
        String(format: "%.2f mm", measurementLength(for: line))
    }

    private func labelPosition(for point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, imageRect.minX + 50), imageRect.maxX - 50),
            y: min(max(point.y - 18, imageRect.minY + 18), imageRect.maxY - 18)
        )
    }

    private func point(for normalizedPoint: CGPoint) -> CGPoint {
        CGPoint(
            x: imageRect.minX + (normalizedPoint.x * imageRect.width),
            y: imageRect.minY + (normalizedPoint.y * imageRect.height)
        )
    }

    private func normalizedPoint(for location: CGPoint) -> CGPoint {
        guard imageRect.width > 0, imageRect.height > 0 else { return .zero }

        let clampedX = min(max(location.x, imageRect.minX), imageRect.maxX)
        let clampedY = min(max(location.y, imageRect.minY), imageRect.maxY)

        return CGPoint(
            x: (clampedX - imageRect.minX) / imageRect.width,
            y: (clampedY - imageRect.minY) / imageRect.height
        )
    }
}

enum ImageSaveService {
    private static let filenameDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss_SSS"
        return formatter
    }()

    static func savePNG(_ image: NSImage, calibratedImageWidthMillimeters: Int?) throws {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Pictures/Microscopiq", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        filenameDateFormatter.timeZone = .current
        let name = "\(filenameDateFormatter.string(from: Date())).png"
        let url = base.appendingPathComponent(name)

        let exportedImage = drawReferenceLineIfNeeded(
            on: image,
            calibratedImageWidthMillimeters: calibratedImageWidthMillimeters
        )

        guard let tiff = exportedImage.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            throw CameraServiceError.noImageData
        }
        try png.write(to: url, options: .atomic)
    }

    private static func drawReferenceLineIfNeeded(
        on image: NSImage,
        calibratedImageWidthMillimeters: Int?
    ) -> NSImage {
        guard let calibratedImageWidthMillimeters, calibratedImageWidthMillimeters > 0 else {
            return image
        }

        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0 else {
            return image
        }

        let oneMillimeterLength = imageSize.width / CGFloat(calibratedImageWidthMillimeters)
        guard oneMillimeterLength > 0 else {
            return image
        }

        let annotatedImage = NSImage(size: imageSize)
        annotatedImage.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: imageSize))

        let topMargin: CGFloat = 20
        let leftMargin: CGFloat = 20
        let lineHeight: CGFloat = 2
        let totalLineHeight = lineHeight * 2
        let yPosition = imageSize.height - topMargin - totalLineHeight
        let textYPosition = yPosition - 20

        NSColor.white.setFill()
        NSBezierPath(rect: NSRect(
            x: leftMargin,
            y: yPosition,
            width: max(oneMillimeterLength, 1),
            height: lineHeight
        )).fill()

        NSColor.black.setFill()
        NSBezierPath(rect: NSRect(
            x: leftMargin,
            y: yPosition + lineHeight,
            width: max(oneMillimeterLength, 1),
            height: lineHeight
        )).fill()

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center

        let textRect = NSRect(
            x: leftMargin - 20,
            y: textYPosition,
            width: max(oneMillimeterLength, 1) + 40,
            height: 16
        )
        let text = "~1 mm"

        let glowAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraphStyle
        ]
        let glowOffsets: [CGSize] = [
            CGSize(width: -1, height: 0),
            CGSize(width: 1, height: 0),
            CGSize(width: 0, height: -1),
            CGSize(width: 0, height: 1)
        ]

        for offset in glowOffsets {
            text.draw(
                in: textRect.offsetBy(dx: offset.width, dy: offset.height),
                withAttributes: glowAttributes
            )
        }

        let textAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.black,
            .paragraphStyle: paragraphStyle
        ]
        text.draw(in: textRect, withAttributes: textAttributes)

        annotatedImage.unlockFocus()
        return annotatedImage
    }
}

#Preview {
    ContentView()
}
