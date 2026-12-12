import XCTest

final class DialogueTrackerTests: XCTestCase {
    func testNewTextRequiresStableDuration() {
        var tracker = DialogueTracker(stableDuration: 0.8)
        XCTAssertNil(tracker.update(rawText: "你好世界", now: 10.0))
        XCTAssertNil(tracker.update(rawText: "你好世界", now: 10.7))
        XCTAssertEqual(tracker.update(rawText: "你好世界", now: 10.8), "你好世界")
    }

    func testSameTextIsNotSpokenTwice() {
        var tracker = DialogueTracker(stableDuration: 0.8)
        XCTAssertNil(tracker.update(rawText: "你好世界", now: 10.0))
        XCTAssertEqual(tracker.update(rawText: "你好世界", now: 10.8), "你好世界")
        XCTAssertNil(tracker.update(rawText: "你好世界", now: 11.6))
    }

    func testNoTextClearsCandidate() {
        var tracker = DialogueTracker(stableDuration: 0.8)
        XCTAssertNil(tracker.update(rawText: "你好", now: 10.0))
        XCTAssertNil(tracker.update(rawText: "", now: 10.4))
        XCTAssertNil(tracker.update(rawText: "再見", now: 11.0))
        XCTAssertEqual(tracker.update(rawText: "再見", now: 11.8), "再見")
    }
}
