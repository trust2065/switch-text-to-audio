import XCTest
@testable import SwitchTextToAudioCore

final class FishAudioServiceTests: XCTestCase {
    func testRequestUsesFishAudioFieldsAndKeepsAPIKeyInAuthorizationHeader() throws {
        let request = try FishAudioTTSClient().makeRequest(
            text: "你好，世界",
            referenceID: "voice-model-123",
            apiKey: "test-secret",
            speed: 1.25
        )
        let body = try XCTUnwrap(request.httpBody)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let prosody = try XCTUnwrap(payload["prosody"] as? [String: Any])

        XCTAssertEqual(request.url?.absoluteString, "https://api.fish.audio/v1/tts")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-secret")
        XCTAssertEqual(request.value(forHTTPHeaderField: "model"), "s3-pro-free")
        XCTAssertEqual(payload["text"] as? String, "你好，世界")
        XCTAssertEqual(payload["reference_id"] as? String, "voice-model-123")
        XCTAssertEqual(payload["format"] as? String, "mp3")
        XCTAssertEqual(prosody["speed"] as? Double, 1.25)
        XCTAssertNil(payload["api_key"])
    }

    func testRequestClampsSpeechSpeedToSupportedRange() throws {
        let client = FishAudioTTSClient()
        let slowRequest = try client.makeRequest(
            text: "測試",
            referenceID: "voice-model-123",
            apiKey: "test-secret",
            speed: 0.1
        )
        let fastRequest = try client.makeRequest(
            text: "測試",
            referenceID: "voice-model-123",
            apiKey: "test-secret",
            speed: 2.5
        )
        let slowBody = try XCTUnwrap(slowRequest.httpBody)
        let fastBody = try XCTUnwrap(fastRequest.httpBody)
        let slowPayload = try XCTUnwrap(JSONSerialization.jsonObject(with: slowBody) as? [String: Any])
        let fastPayload = try XCTUnwrap(JSONSerialization.jsonObject(with: fastBody) as? [String: Any])
        let slowProsody = try XCTUnwrap(slowPayload["prosody"] as? [String: Any])
        let fastProsody = try XCTUnwrap(fastPayload["prosody"] as? [String: Any])

        XCTAssertEqual(slowProsody["speed"] as? Double, 0.5)
        XCTAssertEqual(fastProsody["speed"] as? Double, 2.0)
    }
}
