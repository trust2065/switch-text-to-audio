import XCTest
@testable import SwitchTextToAudioCore

final class DialogueTrackerTests: XCTestCase {
    func testNewTextRequiresStableDuration() {
        var tracker = DialogueTracker(stableDuration: 0.8)

        XCTAssertNil(tracker.update(rawText: "你好世界", now: 10.0))
        XCTAssertNil(tracker.update(rawText: "你好世界", now: 10.7))
        XCTAssertEqual(tracker.update(rawText: "你好世界", now: 10.8), "你好世界")
    }

    func testSameTextIsNotSpokenTwice() {
        var tracker = DialogueTracker(stableDuration: 0.8)

        XCTAssertEqual(tracker.update(rawText: "你好世界", now: 10.0), nil)
        XCTAssertEqual(tracker.update(rawText: "你好世界", now: 10.8), "你好世界")
        XCTAssertNil(tracker.update(rawText: "你好世界", now: 11.6))
    }

    func testNewDialogueIsSpokenAfterStability() {
        var tracker = DialogueTracker(stableDuration: 0.8)

        _ = tracker.update(rawText: "第一句話", now: 10)
        XCTAssertEqual(tracker.update(rawText: "第一句話", now: 10.8), "第一句話")
        XCTAssertNil(tracker.update(rawText: "", now: 11.0))
        XCTAssertNil(tracker.update(rawText: "第二句話", now: 12.0))
        XCTAssertEqual(tracker.update(rawText: "第二句話", now: 12.8), "第二句話")
    }

    func testMinorOCRVariationDoesNotRestartStabilityTimer() {
        var tracker = DialogueTracker(stableDuration: 0.8)
        let first = "今天天氣晴朗適合全家一起出門散步"
        let variant = "今天天氣清朗適合全家一起出門散步"

        XCTAssertNil(tracker.update(rawText: first, now: 10.0))
        XCTAssertNil(tracker.update(rawText: variant, now: 10.4))
        XCTAssertEqual(tracker.update(rawText: variant, now: 10.8), variant)
    }

    func testProgressivelyRevealedTextRestartsStabilityTimer() {
        var tracker = DialogueTracker(stableDuration: 0.8)

        XCTAssertNil(tracker.update(rawText: "我們去", now: 10.0))
        XCTAssertNil(tracker.update(rawText: "我們去公園", now: 10.4))
        XCTAssertNil(tracker.update(rawText: "我們去公園玩", now: 10.8))
        XCTAssertEqual(tracker.update(rawText: "我們去公園玩", now: 11.6), "我們去公園玩")
    }

    func testMenuSelectionAnnouncesOnlyStableChanges() {
        var tracker = MenuSelectionTracker(stableDuration: 0.3)

        XCTAssertNil(tracker.update(selectedText: "選項一", now: 10.0))
        XCTAssertEqual(tracker.update(selectedText: "選項一", now: 10.3), "選項一")
        XCTAssertNil(tracker.update(selectedText: "選項一", now: 10.8))
        XCTAssertNil(tracker.update(selectedText: "選項二", now: 11.0))
        XCTAssertEqual(tracker.update(selectedText: "選項二", now: 11.3), "選項二")
    }

    func testMenuSelectionCanBeAnnouncedAgainAfterMenuCloses() {
        var tracker = MenuSelectionTracker(stableDuration: 0.3)

        XCTAssertNil(tracker.update(selectedText: "選項一", now: 10.0))
        XCTAssertEqual(tracker.update(selectedText: "選項一", now: 10.3), "選項一")
        XCTAssertNil(tracker.update(selectedText: nil, now: 10.4))
        XCTAssertNil(tracker.update(selectedText: nil, now: 11.5))
        XCTAssertNil(tracker.update(selectedText: "選項一", now: 12.0))
        XCTAssertEqual(tracker.update(selectedText: "選項一", now: 12.3), "選項一")
    }

    func testNormalizeRemovesWhitespaceAndNewlines() {
        XCTAssertEqual(DialogueTracker.normalize("  你好\n 世界  "), "你好世界")
    }

    func testSimilarityCanTreatMinorOCRChangesAsSameText() {
        XCTAssertGreaterThanOrEqual(
            DialogueTracker.similarity("你好世界", "你好世畀"),
            0.75
        )
    }

    func testSlidingTwoLineWindowSpeaksOnlyNewLine() {
        var tracker = DialogueTracker(stableDuration: 0.8)

        XCTAssertNil(tracker.update(rawText: "L1\nL2", now: 10.0))
        XCTAssertEqual(tracker.update(rawText: "L1\nL2", now: 10.8), "L1L2")
        XCTAssertNil(tracker.update(rawText: "L2\nL3", now: 11.0))
        XCTAssertEqual(tracker.update(rawText: "L2\nL3", now: 11.8), "L3")
        XCTAssertNil(tracker.update(rawText: "L3\nL4", now: 12.0))
        XCTAssertEqual(tracker.update(rawText: "L3\nL4", now: 12.8), "L4")
    }
}
