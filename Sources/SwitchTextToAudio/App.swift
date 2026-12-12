import AppKit
import SwiftUI
@preconcurrency import AVFoundation
import Vision
#if SWIFT_PACKAGE
import SwitchTextToAudioCore
#endif

private final class PixelBufferBox: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer

    init(_ pixelBuffer: CVPixelBuffer) {
        self.pixelBuffer = pixelBuffer
    }
}

private enum OCRRegions {
    static let dialogue = CGRect(x: 0.16, y: 0.0, width: 0.80, height: 0.18)
    static let menu = CGRect(x: 0.72, y: 0.17, width: 0.26, height: 0.31)
}

private func yellowHighlightScore(
    for boundingBox: CGRect,
    pixelBuffer: CVPixelBuffer
) -> Double {
    guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
        return 0
    }
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

    guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
        return 0
    }

    let bytes = baseAddress.assumingMemoryBound(to: UInt8.self)
    let width = CVPixelBufferGetWidth(pixelBuffer)
    let height = CVPixelBufferGetHeight(pixelBuffer)
    let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
    let startX = Int(Double(width) * Double(OCRRegions.menu.minX))
    let endX = Int(Double(width) * Double(OCRRegions.menu.maxX))
    let fullCenterY = Double(OCRRegions.menu.minY)
        + Double(boundingBox.midY) * Double(OCRRegions.menu.height)
    let fullHeight = Double(boundingBox.height) * Double(OCRRegions.menu.height)
    let centerY = 1 - fullCenterY
    let halfBand = max(0.012, fullHeight)
    let startY = max(0, Int((centerY - halfBand) * Double(height)))
    let endY = min(height, Int((centerY + halfBand) * Double(height)))
    var yellowPixels = 0
    var sampledPixels = 0

    for y in stride(from: startY, to: endY, by: 3) {
        for x in stride(from: startX, to: endX, by: 3) {
            let offset = y * bytesPerRow + x * 4
            let blue = Int(bytes[offset])
            let green = Int(bytes[offset + 1])
            let red = Int(bytes[offset + 2])
            sampledPixels += 1
            if red > 130, green > 110, blue < 150, red - blue > 35, green - blue > 20 {
                yellowPixels += 1
            }
        }
    }

    guard sampledPixels > 0 else { return 0 }
    return Double(yellowPixels) / Double(sampledPixels)
}

private func cameraAuthorizationCompletion(for model: AppModel) -> (Bool) -> Void {
    { granted in
        Task { @MainActor in
            model.handleCameraAuthorization(granted)
        }
    }
}

@main
struct SwitchTextToAudioApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .frame(minWidth: 720, minHeight: 520)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("開始或停止監控") {
                    model.toggleMonitoring()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }
    }
}

@MainActor
final class AppModel: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published var status = "尚未開始"
    @Published var recognizedText = ""
    @Published var stableText = ""
    @Published var selectedMenuText = ""
    @Published var ocrMilliseconds = 0
    @Published var confidence = 0.0
    @Published var isMonitoring = false
    @Published var previewLayer = AVCaptureVideoPreviewLayer()
    @Published var speechRate = Float(AVSpeechUtteranceDefaultSpeechRate)
    @Published var speechVolume = Float(1.0)
    @Published var taiwaneseVoices: [AVSpeechSynthesisVoice] = []
    @Published var selectedVoiceIdentifier = ""
    @Published var speechStatus = "尚未測試語音"

    private let captureSession = AVCaptureSession()
    private let captureQueue = DispatchQueue(label: "SwitchTextToAudio.Camera")
    private let ocrQueue = DispatchQueue(label: "SwitchTextToAudio.OCR", qos: .userInitiated)
    private let synth = AVSpeechSynthesizer()
    private var dialogueTracker = DialogueTracker()
    private var menuTracker = MenuSelectionTracker()
    private var lastOCRTime = CFAbsoluteTimeGetCurrent()
    private var isProcessingOCR = false
    private var outputPixelFormat = kCVPixelFormatType_32BGRA

    override init() {
        super.init()
        previewLayer.session = captureSession
        previewLayer.videoGravity = .resizeAspect
        taiwaneseVoices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == "zh-TW" }
            .sorted { $0.name < $1.name }
        selectedVoiceIdentifier = AVSpeechSynthesisVoice(language: "zh-TW")?.identifier
            ?? taiwaneseVoices.first?.identifier
            ?? ""
    }

    func toggleMonitoring() {
        if isMonitoring {
            stopMonitoring()
        } else {
            startMonitoring()
        }
    }

    func startMonitoring() {
        AVCaptureDevice.requestAccess(
            for: .video,
            completionHandler: cameraAuthorizationCompletion(for: self)
        )
    }

    func handleCameraAuthorization(_ granted: Bool) {
        guard granted else {
            status = "需要相機權限，請到「系統設定 > 隱私權與安全性 > 相機」開啟"
            return
        }

        setupSessionIfNeeded()
        captureSession.startRunning()
        guard captureSession.isRunning else {
            status = "相機無法啟動，請確認相機未被其他程式占用"
            return
        }
        isMonitoring = true
        status = "監控中"
    }

    func stopMonitoring() {
        captureSession.stopRunning()
        synth.stopSpeaking(at: .immediate)
        isMonitoring = false
        status = "已停止"
        dialogueTracker.reset()
        menuTracker.reset()
        recognizedText = ""
        stableText = ""
        selectedMenuText = ""
    }

    private func setupSessionIfNeeded() {
        if captureSession.inputs.isEmpty {
            captureSession.beginConfiguration()
            captureSession.sessionPreset = .high

            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  captureSession.canAddInput(input) else {
                status = "找不到可用相機"
                captureSession.commitConfiguration()
                return
            }
            captureSession.addInput(input)

            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: outputPixelFormat]
            output.setSampleBufferDelegate(self, queue: captureQueue)
            if captureSession.canAddOutput(output) {
                captureSession.addOutput(output)
            }
            captureSession.commitConfiguration()
        }
    }

    nonisolated func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }
        let box = PixelBufferBox(pixelBuffer)
        Task { @MainActor [weak self] in
            self?.handleCapturedFrame(box)
        }
    }

    private func handleCapturedFrame(_ box: PixelBufferBox) {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastOCRTime >= 0.5, !isProcessingOCR else {
            return
        }
        lastOCRTime = now
        isProcessingOCR = true
        recognize(pixelBufferBox: box)
    }

    private func recognize(pixelBufferBox: PixelBufferBox) {
        ocrQueue.async { [weak self] in
            guard let self else { return }
            let start = CFAbsoluteTimeGetCurrent()

            let dialogueRequest = VNRecognizeTextRequest()
            dialogueRequest.recognitionLevel = .accurate
            dialogueRequest.usesLanguageCorrection = true
            dialogueRequest.recognitionLanguages = ["zh-Hant", "zh-Hans", "en-US"]
            dialogueRequest.regionOfInterest = OCRRegions.dialogue

            let menuRequest = VNRecognizeTextRequest()
            menuRequest.recognitionLevel = .accurate
            menuRequest.usesLanguageCorrection = true
            menuRequest.recognitionLanguages = ["zh-Hant", "zh-Hans", "en-US"]
            menuRequest.regionOfInterest = OCRRegions.menu

            let handler = VNImageRequestHandler(
                cvPixelBuffer: pixelBufferBox.pixelBuffer,
                options: [:]
            )

            do {
                try handler.perform([dialogueRequest, menuRequest])
                let dialogueObservations = (dialogueRequest.results ?? [])
                    .filter { ($0.confidence) >= 0.25 }
                    .sorted {
                        let lhs = $0.boundingBox
                        let rhs = $1.boundingBox
                        if abs(lhs.maxY - rhs.maxY) > 0.02 {
                            return lhs.maxY > rhs.maxY
                        }
                        return lhs.minX < rhs.minX
                    }
                let menuObservations = (menuRequest.results ?? [])
                    .filter { ($0.confidence) >= 0.25 }
                    .sorted {
                        let lhs = $0.boundingBox
                        let rhs = $1.boundingBox
                        if abs(lhs.maxY - rhs.maxY) > 0.02 {
                            return lhs.maxY > rhs.maxY
                        }
                        return lhs.minX < rhs.minX
                    }

                let dialogueText = dialogueObservations.compactMap {
                    $0.topCandidates(1).first?.string
                }
                    .joined(separator: "\n")
                let menuOptions = menuObservations.compactMap {
                    $0.topCandidates(1).first?.string
                }
                let selectedMenuOption = menuObservations
                    .map { observation in
                        (
                            observation,
                            yellowHighlightScore(
                                for: observation.boundingBox,
                                pixelBuffer: pixelBufferBox.pixelBuffer
                            )
                        )
                    }
                    .max { $0.1 < $1.1 }
                    .flatMap { candidate in
                        candidate.1 >= 0.18
                            ? candidate.0.topCandidates(1).first?.string
                            : nil
                    }
                let observations = dialogueObservations + menuObservations
                let averageConfidence = observations.isEmpty
                    ? 0
                    : observations.reduce(0) { $0 + $1.confidence } / Float(observations.count)
                let elapsed = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)

                Task { @MainActor in
                    self.applyOCR(
                        dialogueText: dialogueText,
                        menuOptions: menuOptions,
                        selectedMenuOption: selectedMenuOption,
                        confidence: averageConfidence,
                        elapsed: elapsed
                    )
                }
            } catch {
                Task { @MainActor in
                    self.status = "OCR 錯誤：\(error.localizedDescription)"
                    self.isProcessingOCR = false
                }
            }
        }
    }

    private func applyOCR(
        dialogueText: String,
        menuOptions: [String],
        selectedMenuOption: String?,
        confidence: Float,
        elapsed: Int
    ) {
        isProcessingOCR = false
        ocrMilliseconds = elapsed
        self.confidence = Double(confidence)
        var recognizedSections: [String] = []
        if !dialogueText.isEmpty {
            recognizedSections.append("底部對話：\n\(dialogueText)")
        }
        if !menuOptions.isEmpty {
            recognizedSections.append("選單：\n\(menuOptions.joined(separator: "\n"))")
        }
        if let selectedMenuOption {
            recognizedSections.append("反白選項：\(selectedMenuOption)")
        }
        recognizedText = recognizedSections.isEmpty
            ? "對話區與選單區未辨識到文字"
            : recognizedSections.joined(separator: "\n\n")

        let now = CFAbsoluteTimeGetCurrent()
        if let spoken = dialogueTracker.update(rawText: dialogueText, now: now) {
            stableText = spoken
            speak(spoken)
        } else if let stable = dialogueTracker.lastStableText {
            stableText = stable
        } else {
            stableText = ""
        }

        selectedMenuText = selectedMenuOption ?? ""
        if let spoken = menuTracker.update(selectedText: selectedMenuOption, now: now) {
            speak(spoken)
        }
    }

    private func speak(_ text: String) {
        guard let voice = taiwaneseVoices.first(where: { $0.identifier == selectedVoiceIdentifier }) else {
            speechStatus = "找不到台灣中文語音，請到系統設定安裝繁體中文語音"
            return
        }
        guard speechVolume > 0 else {
            speechStatus = "音量為 0，請調高音量"
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = speechRate
        utterance.volume = speechVolume
        synth.speak(utterance)
        speechStatus = synth.isSpeaking
            ? "已排入朗讀：\(voice.name)（台灣中文）"
            : "開始朗讀：\(voice.name)（台灣中文）"
    }

    func testTaiwaneseSpeech() {
        speak("你好，這是台灣繁體中文語音測試。今天天氣很好，我們開始遊戲吧。")
    }
}

struct CameraPreview: NSViewRepresentable {
    let previewLayer: AVCaptureVideoPreviewLayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        view.wantsLayer = true
        previewLayer.frame = view.bounds
        previewLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer?.addSublayer(previewLayer)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        previewLayer.frame = nsView.bounds
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Button(model.isMonitoring ? "停止監控" : "開始監控") {
                    model.toggleMonitoring()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Text(model.status)
                    .foregroundStyle(model.isMonitoring ? .green : .secondary)
                Spacer()
                Text("OCR: \(model.ocrMilliseconds) ms")
                    .monospacedDigit()
            }

            HStack(alignment: .top, spacing: 16) {
                CameraPreview(previewLayer: model.previewLayer)
                    .frame(minWidth: 420, minHeight: 280)
                    .background(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 12) {
                    GroupBox("辨識文字") {
                        ScrollView {
                            Text(model.recognizedText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(height: 150)
                    }

                    GroupBox("穩定對話") {
                        Text(model.stableText.isEmpty ? "等待文字穩定約 0.8 秒" : model.stableText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }

                    GroupBox("反白選單選項") {
                        Text(model.selectedMenuText.isEmpty ? "未偵測到反白選項" : model.selectedMenuText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }

                    Text("平均信心值：\(model.confidence * 100, specifier: "%.0f%%")")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Picker("台灣中文語音", selection: $model.selectedVoiceIdentifier) {
                        ForEach(model.taiwaneseVoices, id: \.identifier) { voice in
                            Text(voice.name).tag(voice.identifier)
                        }
                    }
                    .disabled(model.taiwaneseVoices.isEmpty)

                    Button("測試台灣語音") {
                        model.testTaiwaneseSpeech()
                    }
                    .disabled(model.taiwaneseVoices.isEmpty)
                    Text(model.speechStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading) {
                        Text("朗讀速度")
                        Slider(value: $model.speechRate, in: 0.25...0.65)
                    }
                    VStack(alignment: .leading) {
                        Text("音量")
                        Slider(value: $model.speechVolume, in: 0...1)
                    }
                }
                .frame(width: 250)
            }
        }
        .padding()
    }
}
