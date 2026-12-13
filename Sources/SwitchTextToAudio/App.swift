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

private enum FishAudioPlaybackError: LocalizedError {
    case couldNotStart

    var errorDescription: String? {
        "無法播放 Fish Audio 回傳的音訊"
    }
}

enum SpeechVoiceMode: String, CaseIterable, Identifiable {
    case system
    case fishAudio

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system:
            "系統預設"
        case .fishAudio:
            "我的聲音"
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
final class AppModel: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate,
    AVCaptureFileOutputRecordingDelegate {
    private static let legacyVoiceModelDefaultsKey = "fishAudio.voiceModelID"
    private static let speechVoiceModeDefaultsKey = "speech.voiceMode"

    @Published var status = "尚未開始"
    @Published var recognizedText = ""
    @Published var stableText = ""
    @Published var selectedMenuText = ""
    @Published var ocrMilliseconds = 0
    @Published var confidence = 0.0
    @Published var diagnosticLogStatus = "OCR 診斷記錄尚未啟用"
    @Published var isMonitoring = false
    @Published var isRecordingVideo = false
    @Published var isFinalizingRecording = false
    @Published var isStoppingAfterRecording = false
    @Published var recordingSecondsRemaining = 0
    @Published var recordingStatus = "錄影最長 30 秒，影片存至 Downloads"
    @Published var previewLayer = AVCaptureVideoPreviewLayer()
    @Published var speechRate = 1.0
    @Published var speechVolume = 1.0
    @Published var speechVoiceMode = SpeechVoiceMode.system
    @Published var fishAPIKeyInput = ""
    @Published var fishVoiceModelID = ""
    @Published var hasStoredAPIKey = false
    @Published var fishSettingsStatus = "尚未設定 Fish Audio"
    @Published var speechStatus = "請設定 Fish Audio API key 和 voice model ID"

    private let captureSession = AVCaptureSession()
    private let captureQueue = DispatchQueue(label: "SwitchTextToAudio.Camera")
    private let ocrQueue = DispatchQueue(label: "SwitchTextToAudio.OCR", qos: .userInitiated)
    private let diagnosticQueue = DispatchQueue(label: "SwitchTextToAudio.OCRDiagnostics")
    private let movieFileOutput = AVCaptureMovieFileOutput()
    private let fishAudioClient = FishAudioTTSClient()
    private let speechSynthesizer = AVSpeechSynthesizer()
    private var dialogueTracker = DialogueTracker()
    private var menuTracker = MenuSelectionTracker()
    private var storedAPIKey: String?
    private var diagnosticLogger: OCRDiagnosticLogger?
    private var recordingTask: Task<Void, Never>?
    private var shouldStopMonitoringAfterRecording = false
    private var pendingSpeech: [String] = []
    private var isGeneratingSpeech = false
    private var audioPlayer: AVAudioPlayer?
    private var generationTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    private var lastOCRTime = CFAbsoluteTimeGetCurrent()
    private var isProcessingOCR = false
    private var outputPixelFormat = kCVPixelFormatType_32BGRA

    override init() {
        super.init()
        previewLayer.session = captureSession
        previewLayer.videoGravity = .resizeAspect
        do {
            let fileURL = try OCRDiagnosticLogger.applicationSupportFileURL()
            diagnosticLogger = OCRDiagnosticLogger(fileURL: fileURL)
            diagnosticLogStatus = "OCR 記錄位置：\(fileURL.path)"
        } catch {
            diagnosticLogStatus = "無法啟用 OCR 記錄：\(error.localizedDescription)"
        }
        if let savedMode = UserDefaults.standard.string(forKey: Self.speechVoiceModeDefaultsKey) {
            speechVoiceMode = SpeechVoiceMode(rawValue: savedMode) ?? .system
        }
        do {
            storedAPIKey = try FishAudioCredentialStore.loadAPIKey()
            if let voiceModelID = try FishAudioCredentialStore.loadVoiceModelID() {
                fishVoiceModelID = voiceModelID
            } else if let legacyVoiceModelID = UserDefaults.standard.string(
                forKey: Self.legacyVoiceModelDefaultsKey
            ) {
                try FishAudioCredentialStore.saveVoiceModelID(legacyVoiceModelID)
                fishVoiceModelID = legacyVoiceModelID
            }
            UserDefaults.standard.removeObject(forKey: Self.legacyVoiceModelDefaultsKey)
            hasStoredAPIKey = storedAPIKey != nil
            fishSettingsStatus = hasStoredAPIKey ? "API key 已儲存在 macOS Keychain" : "請設定 Fish Audio API key"
        } catch {
            fishSettingsStatus = "讀取或遷移 Fish Audio 設定失敗：\(error.localizedDescription)"
        }
    }

    func toggleMonitoring() {
        guard !isStoppingAfterRecording else { return }
        if isMonitoring {
            stopMonitoring()
        } else {
            startMonitoring()
        }
    }

    func startMonitoring() {
        guard !isStoppingAfterRecording else { return }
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
        guard !isStoppingAfterRecording else { return }
        stopSpeech()
        if isRecordingVideo || isFinalizingRecording {
            shouldStopMonitoringAfterRecording = true
            isStoppingAfterRecording = true
            status = "錄影完成後停止監控…"
            if isRecordingVideo {
                stopVideoRecording()
            }
            return
        }
        finishStoppingMonitoring()
    }

    private func finishStoppingMonitoring() {
        captureSession.stopRunning()
        isMonitoring = false
        isStoppingAfterRecording = false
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
            if captureSession.canAddOutput(movieFileOutput) {
                captureSession.addOutput(movieFileOutput)
            } else {
                recordingStatus = "目前相機設定不支援錄影"
            }
            captureSession.commitConfiguration()
        }
    }

    func toggleVideoRecording() {
        if isRecordingVideo {
            stopVideoRecording()
        } else {
            startVideoRecording()
        }
    }

    private func startVideoRecording() {
        guard isMonitoring, captureSession.isRunning else {
            recordingStatus = "請先開始監控，再開始錄影"
            return
        }
        guard !isFinalizingRecording else {
            recordingStatus = "上一段影片仍在儲存中"
            return
        }
        guard captureSession.outputs.contains(where: { $0 === movieFileOutput }) else {
            recordingStatus = "目前相機設定不支援錄影"
            return
        }

        do {
            let downloadsURL = try FileManager.default.url(
                for: .downloadsDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let filename = "SwitchTextToAudio-\(formatter.string(from: Date()))-\(UUID().uuidString).mov"
            let fileURL = downloadsURL.appendingPathComponent(filename)
            movieFileOutput.startRecording(to: fileURL, recordingDelegate: self)
            isRecordingVideo = true
            recordingSecondsRemaining = 30
            recordingStatus = "正在錄影，影片將儲存至：\(fileURL.path)"
            recordingTask = Task { @MainActor [weak self] in
                for remaining in stride(from: 30, through: 1, by: -1) {
                    guard let self, isRecordingVideo else { return }
                    recordingSecondsRemaining = remaining
                    do {
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                    } catch {
                        return
                    }
                }
                guard let self, isRecordingVideo else { return }
                stopVideoRecording()
            }
        } catch {
            recordingStatus = "無法開始錄影：\(error.localizedDescription)"
        }
    }

    private func stopVideoRecording() {
        guard isRecordingVideo else { return }
        recordingTask?.cancel()
        recordingTask = nil
        isRecordingVideo = false
        isFinalizingRecording = true
        recordingStatus = "正在完成影片檔案…"
        movieFileOutput.stopRecording()
    }

    nonisolated func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        let errorMessage = error?.localizedDescription
        Task { @MainActor [weak self] in
            self?.handleRecordingFinished(at: outputFileURL, errorMessage: errorMessage)
        }
    }

    private func handleRecordingFinished(at fileURL: URL, errorMessage: String?) {
        recordingTask?.cancel()
        recordingTask = nil
        isRecordingVideo = false
        isFinalizingRecording = false
        recordingSecondsRemaining = 0
        if let errorMessage {
            recordingStatus = "錄影失敗：\(errorMessage)"
        } else {
            recordingStatus = "影片已儲存：\(fileURL.path)"
        }

        if shouldStopMonitoringAfterRecording {
            shouldStopMonitoringAfterRecording = false
            finishStoppingMonitoring()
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
                let rawDialogueObservations = (dialogueRequest.results ?? [])
                    .sorted {
                        let lhs = $0.boundingBox
                        let rhs = $1.boundingBox
                        if abs(lhs.maxY - rhs.maxY) > 0.02 {
                            return lhs.maxY > rhs.maxY
                        }
                        return lhs.minX < rhs.minX
                    }
                let rawMenuObservations = (menuRequest.results ?? [])
                    .sorted {
                        let lhs = $0.boundingBox
                        let rhs = $1.boundingBox
                        if abs(lhs.maxY - rhs.maxY) > 0.02 {
                            return lhs.maxY > rhs.maxY
                        }
                        return lhs.minX < rhs.minX
                    }
                let dialogueDetections = rawDialogueObservations.compactMap { observation in
                    observation.topCandidates(1).first.map {
                        Self.diagnosticObservation(for: observation, text: $0.string)
                    }
                }
                let menuDetections = rawMenuObservations.compactMap { observation in
                    observation.topCandidates(1).first.map {
                        Self.diagnosticObservation(for: observation, text: $0.string)
                    }
                }
                let dialogueObservations = rawDialogueObservations.filter { $0.confidence >= 0.25 }
                let menuObservations = rawMenuObservations.filter { $0.confidence >= 0.25 }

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
                        dialogueDetections: dialogueDetections,
                        menuDetections: menuDetections,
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
        dialogueDetections: [OCRDiagnosticObservation],
        menuDetections: [OCRDiagnosticObservation],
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
        let spokenDialogue = dialogueTracker.update(rawText: dialogueText, now: now)
        let dialogueOutcome: String
        if DialogueTracker.normalize(dialogueText).isEmpty {
            if dialogueDetections.isEmpty {
                dialogueOutcome = "no_text"
            } else if dialogueDetections.allSatisfy({ !$0.passedConfidenceThreshold }) {
                dialogueOutcome = "below_confidence_threshold"
            } else {
                dialogueOutcome = "no_usable_text"
            }
        } else if spokenDialogue != nil {
            dialogueOutcome = "speech_triggered"
        } else if dialogueTracker.lastStableText != nil {
            dialogueOutcome = "duplicate_suppressed"
        } else {
            dialogueOutcome = "waiting_for_stability"
        }
        if let spoken = spokenDialogue {
            stableText = spoken
            speak(spoken)
        } else if let stable = dialogueTracker.lastStableText {
            stableText = stable
        } else {
            stableText = ""
        }

        selectedMenuText = selectedMenuOption ?? ""
        let spokenMenuOption = menuTracker.update(selectedText: selectedMenuOption, now: now)
        let menuOutcome: String
        if DialogueTracker.normalize(selectedMenuOption ?? "").isEmpty {
            if menuDetections.isEmpty {
                menuOutcome = "no_text"
            } else if menuDetections.allSatisfy({ !$0.passedConfidenceThreshold }) {
                menuOutcome = "below_confidence_threshold"
            } else {
                menuOutcome = "no_highlighted_selection"
            }
        } else if spokenMenuOption != nil {
            menuOutcome = "speech_triggered"
        } else {
            menuOutcome = "selection_waiting_or_duplicate"
        }
        if let spoken = spokenMenuOption {
            speak(spoken)
        }

        let record = OCRDiagnosticRecord(
            processingMilliseconds: elapsed,
            averageConfidence: Double(confidence),
            dialogueOutcome: dialogueOutcome,
            menuOutcome: menuOutcome,
            dialogueObservations: dialogueDetections,
            menuObservations: menuDetections.map { observation in
                OCRDiagnosticObservation(
                    text: observation.text,
                    confidence: observation.confidence,
                    boundingBox: observation.boundingBox,
                    passedConfidenceThreshold: observation.passedConfidenceThreshold,
                    isHighlightedSelection: selectedMenuOption == observation.text
                )
            }
        )
        recordOCRDiagnostics(record)
    }

    nonisolated private static func diagnosticObservation(
        for observation: VNRecognizedTextObservation,
        text: String
    ) -> OCRDiagnosticObservation {
        let bounds = observation.boundingBox
        return OCRDiagnosticObservation(
            text: text,
            confidence: Double(observation.confidence),
            boundingBox: OCRDiagnosticBounds(
                x: bounds.minX,
                y: bounds.minY,
                width: bounds.width,
                height: bounds.height
            ),
            passedConfidenceThreshold: observation.confidence >= 0.25
        )
    }

    private func recordOCRDiagnostics(_ record: OCRDiagnosticRecord) {
        guard let diagnosticLogger else { return }
        diagnosticQueue.async { [weak self] in
            do {
                try diagnosticLogger.append(record)
            } catch {
                Task { @MainActor [weak self] in
                    self?.diagnosticLogStatus = "OCR 記錄失敗：\(error.localizedDescription)"
                }
            }
        }
    }

    func saveFishAudioSettings() {
        let voiceModelID = fishVoiceModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !voiceModelID.isEmpty else {
            fishSettingsStatus = "請輸入 Fish Audio voice model ID"
            return
        }

        let apiKey = fishAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if !apiKey.isEmpty {
                try FishAudioCredentialStore.saveAPIKey(apiKey)
                storedAPIKey = apiKey
                fishAPIKeyInput = ""
            }
            guard storedAPIKey != nil else {
                fishSettingsStatus = "請輸入 Fish Audio API key"
                return
            }

            try FishAudioCredentialStore.saveVoiceModelID(voiceModelID)
            fishVoiceModelID = voiceModelID
            hasStoredAPIKey = true
            fishSettingsStatus = "設定已儲存於 macOS Keychain"
            speechStatus = "可以測試你的個人聲線"
        } catch {
            fishSettingsStatus = "儲存 Fish Audio 設定失敗：\(error.localizedDescription)"
        }
    }

    func testFishAudioSpeech() {
        speakWithFishAudio("你好，這是我的台灣中文聲音測試。")
    }

    private func speak(_ text: String) {
        switch speechVoiceMode {
        case .system:
            speakWithSystemVoice(text)
        case .fishAudio:
            speakWithFishAudio(text)
        }
    }

    func setSpeechVoiceMode(_ mode: SpeechVoiceMode) {
        guard speechVoiceMode != mode else { return }
        stopSpeech()
        speechVoiceMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.speechVoiceModeDefaultsKey)
    }

    private func speakWithSystemVoice(_ text: String) {
        guard speechVolume > 0 else {
            speechStatus = "音量為 0，請調高音量"
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-TW")
        utterance.rate = min(
            max(Float(speechRate) * AVSpeechUtteranceDefaultSpeechRate, AVSpeechUtteranceMinimumSpeechRate),
            AVSpeechUtteranceMaximumSpeechRate
        )
        utterance.volume = Float(speechVolume)
        speechSynthesizer.speak(utterance)
        speechStatus = "正在使用系統預設聲音"
    }

    private func speakWithFishAudio(_ text: String) {
        guard storedAPIKey != nil, !fishVoiceModelID.isEmpty else {
            speechStatus = "請先設定 Fish Audio API key 和 voice model ID"
            return
        }
        guard speechVolume > 0 else {
            speechStatus = "音量為 0，請調高音量"
            return
        }
        pendingSpeech.append(text)
        speechStatus = pendingSpeech.count > 1 || isGeneratingSpeech || audioPlayer?.isPlaying == true
            ? "已加入個人聲線朗讀佇列（\(pendingSpeech.count)）"
            : "正在向 Fish Audio 產生語音"
        processNextSpeech()
    }

    private func processNextSpeech() {
        guard !isGeneratingSpeech, audioPlayer?.isPlaying != true,
              !pendingSpeech.isEmpty,
              let storedAPIKey,
              !fishVoiceModelID.isEmpty else {
            return
        }

        let text = pendingSpeech.removeFirst()
        isGeneratingSpeech = true
        speechStatus = "Fish Audio 正在產生個人聲音…"
        generationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let audioData = try await fishAudioClient.synthesize(
                    text: text,
                    referenceID: fishVoiceModelID,
                    apiKey: storedAPIKey,
                    speed: speechRate
                )
                try Task.checkCancellation()
                let player = try AVAudioPlayer(data: audioData)
                player.volume = Float(speechVolume)
                guard player.prepareToPlay(), player.play() else {
                    throw FishAudioPlaybackError.couldNotStart
                }

                generationTask = nil
                isGeneratingSpeech = false
                audioPlayer = player
                speechStatus = "正在播放你的個人聲線"
                scheduleNextSpeech(after: player.duration, player: player)
            } catch is CancellationError {
                generationTask = nil
                isGeneratingSpeech = false
            } catch {
                generationTask = nil
                isGeneratingSpeech = false
                guard !Task.isCancelled, (error as? URLError)?.code != .cancelled else {
                    return
                }
                pendingSpeech.removeAll()
                speechStatus = "Fish Audio 朗讀失敗：\(error.localizedDescription)"
            }
        }
    }

    private func scheduleNextSpeech(after duration: TimeInterval, player: AVAudioPlayer) {
        playbackTask = Task { @MainActor [weak self, weak player] in
            let nanoseconds = UInt64(max(0, duration + 0.1) * 1_000_000_000)
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            guard let self, let player, audioPlayer === player else { return }
            audioPlayer = nil
            playbackTask = nil
            processNextSpeech()
        }
    }

    private func stopSpeech() {
        generationTask?.cancel()
        generationTask = nil
        playbackTask?.cancel()
        playbackTask = nil
        audioPlayer?.stop()
        audioPlayer = nil
        pendingSpeech.removeAll()
        isGeneratingSpeech = false
        speechSynthesizer.stopSpeaking(at: .immediate)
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
    @State private var isFishAudioSettingsPresented = false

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
                VStack(alignment: .leading, spacing: 8) {
                    CameraPreview(previewLayer: model.previewLayer)
                        .frame(minWidth: 420, minHeight: 280)
                        .background(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 10))

                    HStack(spacing: 8) {
                        Button(
                            model.isRecordingVideo
                                ? "停止錄影（\(model.recordingSecondsRemaining) 秒）"
                                : "錄影 30 秒"
                        ) {
                            model.toggleVideoRecording()
                        }
                        .disabled(
                            !model.isMonitoring
                                || model.isFinalizingRecording
                                || model.isStoppingAfterRecording
                        )

                        Text(model.recordingStatus)
                            .font(.caption2)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                }

                ScrollView(.vertical) {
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

                        Text(model.diagnosticLogStatus)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)

                        HStack(spacing: 8) {
                            Picker("朗讀聲音", selection: Binding(
                                get: { model.speechVoiceMode },
                                set: { model.setSpeechVoiceMode($0) }
                            )) {
                                ForEach(SpeechVoiceMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)

                            Button {
                                isFishAudioSettingsPresented = true
                            } label: {
                                Image(systemName: "gearshape")
                            }
                            .buttonStyle(.borderless)
                            .help("Fish Audio 設定")
                            .accessibilityLabel("Fish Audio 設定")
                            .popover(isPresented: $isFishAudioSettingsPresented) {
                                fishAudioSettings
                            }
                        }

                        Text(model.speechStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        VStack(alignment: .leading) {
                            Text("朗讀速度")
                            Slider(value: $model.speechRate, in: 0.5...2.0)
                        }

                        VStack(alignment: .leading) {
                            Text("音量")
                            Slider(value: $model.speechVolume, in: 0...1)
                        }
                    }
                    .frame(width: 250, alignment: .leading)
                }
                .frame(width: 250)
                .frame(maxHeight: .infinity, alignment: .top)
                .scrollIndicators(.visible)
            }
        }
        .padding()
    }

    private var fishAudioSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Fish Audio 設定")
                .font(.headline)
            SecureField("Fish Audio API key", text: $model.fishAPIKeyInput)
            TextField("Voice model ID", text: $model.fishVoiceModelID)
            Button("儲存設定") {
                model.saveFishAudioSettings()
            }
            Button("測試個人聲音") {
                model.testFishAudioSpeech()
            }
            Text("API key 和 voice model ID 會儲存在 macOS Keychain。")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(model.fishSettingsStatus)
                .font(.caption)
            Text("朗讀文字會傳送至 Fish Audio；影像只在本機處理。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(width: 280)
        .padding()
    }
}
