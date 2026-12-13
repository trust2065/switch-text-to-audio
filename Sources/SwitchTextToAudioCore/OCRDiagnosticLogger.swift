import Foundation

public struct OCRDiagnosticBounds: Codable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct OCRDiagnosticObservation: Codable, Sendable {
    public let text: String
    public let confidence: Double
    public let boundingBox: OCRDiagnosticBounds
    public let passedConfidenceThreshold: Bool
    public let isHighlightedSelection: Bool

    public init(
        text: String,
        confidence: Double,
        boundingBox: OCRDiagnosticBounds,
        passedConfidenceThreshold: Bool,
        isHighlightedSelection: Bool = false
    ) {
        self.text = text
        self.confidence = confidence
        self.boundingBox = boundingBox
        self.passedConfidenceThreshold = passedConfidenceThreshold
        self.isHighlightedSelection = isHighlightedSelection
    }
}

public struct OCRDiagnosticRecord: Codable, Sendable {
    public let timestamp: Date
    public let processingMilliseconds: Int
    public let averageConfidence: Double
    public let dialogueOutcome: String
    public let menuOutcome: String
    public let dialogueObservations: [OCRDiagnosticObservation]
    public let menuObservations: [OCRDiagnosticObservation]

    public init(
        timestamp: Date = Date(),
        processingMilliseconds: Int,
        averageConfidence: Double,
        dialogueOutcome: String,
        menuOutcome: String,
        dialogueObservations: [OCRDiagnosticObservation],
        menuObservations: [OCRDiagnosticObservation]
    ) {
        self.timestamp = timestamp
        self.processingMilliseconds = processingMilliseconds
        self.averageConfidence = averageConfidence
        self.dialogueOutcome = dialogueOutcome
        self.menuOutcome = menuOutcome
        self.dialogueObservations = dialogueObservations
        self.menuObservations = menuObservations
    }
}

public final class OCRDiagnosticLogger: @unchecked Sendable {
    public let fileURL: URL

    private let lock = NSLock()

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func applicationSupportFileURL() throws -> URL {
        guard let applicationSupportURL = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw OCRDiagnosticLogError.applicationSupportUnavailable
        }

        return applicationSupportURL
            .appendingPathComponent("SwitchTextToAudio", isDirectory: true)
            .appendingPathComponent("ocr-diagnostics.jsonl")
    }

    public func append(_ record: OCRDiagnosticRecord) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var line = try encoder.encode(record)
        line.append(0x0A)

        lock.lock()
        defer { lock.unlock() }

        let directoryURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        if !FileManager.default.fileExists(atPath: fileURL.path),
           !FileManager.default.createFile(atPath: fileURL.path, contents: nil) {
            throw OCRDiagnosticLogError.fileCreationFailed(fileURL)
        }

        let handle = try FileHandle(forWritingTo: fileURL)
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } catch {
            try? handle.close()
            throw error
        }
        try handle.close()
    }
}

public enum OCRDiagnosticLogError: LocalizedError {
    case applicationSupportUnavailable
    case fileCreationFailed(URL)

    public var errorDescription: String? {
        switch self {
        case .applicationSupportUnavailable:
            "找不到 macOS Application Support 資料夾"
        case .fileCreationFailed(let url):
            "無法建立 OCR 診斷記錄：\(url.path)"
        }
    }
}
