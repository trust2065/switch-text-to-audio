import Foundation
import XCTest
@testable import SwitchTextToAudioCore

final class OCRDiagnosticLoggerTests: XCTestCase {
    func testAppendWritesEachRecordAsJSONLine() throws {
        let directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = directoryURL.appendingPathComponent("ocr-diagnostics.jsonl")
        let logger = OCRDiagnosticLogger(fileURL: fileURL)
        let observation = OCRDiagnosticObservation(
            text: "測試文字",
            confidence: 0.9,
            boundingBox: OCRDiagnosticBounds(x: 0.1, y: 0.2, width: 0.3, height: 0.1),
            passedConfidenceThreshold: true
        )
        let record = OCRDiagnosticRecord(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            processingMilliseconds: 12,
            averageConfidence: 0.9,
            dialogueOutcome: "speech_triggered",
            menuOutcome: "no_text",
            dialogueObservations: [observation],
            menuObservations: []
        )
        defer { try? FileManager.default.removeItem(at: directoryURL) }

        try logger.append(record)
        try logger.append(record)

        let contents = try String(contentsOf: fileURL, encoding: .utf8)
        let lines = contents.split(whereSeparator: \.isNewline)
        XCTAssertEqual(lines.count, 2)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(
            OCRDiagnosticRecord.self,
            from: Data(lines[0].utf8)
        )
        XCTAssertEqual(decoded.dialogueObservations.first?.text, "測試文字")
        XCTAssertEqual(decoded.dialogueObservations.first?.boundingBox.x, 0.1)
        XCTAssertEqual(decoded.dialogueOutcome, "speech_triggered")
    }
}
