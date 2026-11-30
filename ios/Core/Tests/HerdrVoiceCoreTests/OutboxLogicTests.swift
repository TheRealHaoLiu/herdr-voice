import XCTest
@testable import HerdrVoiceCore

/// Matching the app's own messages to the record, and sending to a thread one message at a time. No network.
final class OutboxLogicTests: XCTestCase {
    private func me(_ seq: Int, _ words: String, device: String = "phone") -> RecordLine {
        RecordLine(seq: seq, at: 0, who: .me, device: device, words: words)
    }

    // MARK: line breaks and runs of spaces

    func testATypedMultiLineMessageMatchesItsRecordedLine() {
        // hear records line breaks and tabs as spaces
        let item = OutboxMatch.Item(words: "first line\nsecond line\n\n  third\tline", spoken: false, seqBefore: 3)
        let lines = [me(4, "first line second line   third line")]
        XCTAssertEqual(OutboxMatch.assign([item], lines: lines, device: "phone"), [4])
    }

    func testComparableFormMergesBreaksAndSpacesOnly() {
        XCTAssertEqual(OutboxMatch.comparable("  a\r\nb \t c\n"), "a b c")
        XCTAssertEqual(OutboxMatch.comparable("Ab, c."), "Ab, c.")
        XCTAssertNotEqual(OutboxMatch.comparable("ab"), OutboxMatch.comparable("a b"))
    }

    func testATypedMessageDoesNotTakeALineWithOtherWords() {
        let item = OutboxMatch.Item(words: "one\ntwo", spoken: false, seqBefore: 0)
        XCTAssertEqual(OutboxMatch.assign([item], lines: [me(1, "one three")], device: "phone"), [nil])
    }

    // MARK: a failed call that delivered all the same

    func testAFailedSendWhoseLineIsInTheRecordArrived() {
        let failed = OutboxMatch.Item(words: "please run\nthe tests", spoken: false, seqBefore: 10, eligible: false)
        XCTAssertEqual(OutboxMatch.arrived(failed, others: [], lines: [me(11, "please run the tests")], device: "phone"), 11)
        // a tidied spoken message takes its device's next free line
        let spoken = OutboxMatch.Item(words: "um so so do it", spoken: true, seqBefore: 10, eligible: false)
        XCTAssertEqual(OutboxMatch.arrived(spoken, others: [], lines: [me(12, "so do it")], device: "phone"), 12)
    }

    func testAFailedSendWithNoLineDidNotArrive() {
        let failed = OutboxMatch.Item(words: "hello", spoken: true, seqBefore: 10)
        let lines = [me(9, "hello"), me(11, "hello", device: "tablet"),
                     RecordLine(seq: 12, at: 0, who: .agent, words: "hello")]
        XCTAssertNil(OutboxMatch.arrived(failed, others: [], lines: lines, device: "phone"))
    }

    func testAFailedSendNeverTakesTheLineOfAnotherMessage() {
        // a later message went and its line is in the record; the failed spoken one comes first in the outbox
        let failed = OutboxMatch.Item(words: "first try", spoken: true, seqBefore: 10)
        let later = OutboxMatch.Item(words: "second message", spoken: false, seqBefore: 10)
        XCTAssertNil(OutboxMatch.arrived(failed, others: [later], lines: [me(11, "second message")], device: "phone"))
        // a line another message already holds is not free either
        let held = OutboxMatch.Item(words: "x", spoken: true, seqBefore: 10, seq: 11)
        XCTAssertNil(OutboxMatch.arrived(failed, others: [held], lines: [me(11, "first try")], device: "phone"))
    }

    // MARK: one message at a time

    @MainActor
    func testMessagesToOneThreadGoOneAtATimeInOrder() async {
        let lanes = SerialLanes()
        var events: [String] = []
        var tasks: [Task<Void, Never>] = []
        for (i, ms) in [60, 5, 30, 0].enumerated() {
            tasks.append(lanes.add("thread-a") {
                events.append("start \(i)")
                try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
                events.append("end \(i)")
            })
        }
        XCTAssertTrue(lanes.busy("thread-a"))
        for t in tasks { await t.value }
        XCTAssertEqual(events, ["start 0", "end 0", "start 1", "end 1", "start 2", "end 2", "start 3", "end 3"])
        XCTAssertFalse(lanes.busy("thread-a"))
    }

    @MainActor
    func testAnotherThreadDoesNotWait() async {
        let lanes = SerialLanes()
        var events: [String] = []
        let slow = lanes.add("a") {
            events.append("a starts")
            try? await Task.sleep(nanoseconds: 80_000_000)
            events.append("a ends")
        }
        let quick = lanes.add("b") { events.append("b runs") }
        await quick.value
        XCTAssertEqual(events, ["a starts", "b runs"])
        await slow.value
        XCTAssertEqual(events.last, "a ends")
        // a job added after the lane went quiet runs at once
        await lanes.add("a") { events.append("a again") }.value
        XCTAssertEqual(events.last, "a again")
    }

    // MARK: the rest of the rule

    func testASpokenMessageTakesItsDevicesNextFreeLine() {
        let items = [OutboxMatch.Item(words: "hello um world", spoken: true, seqBefore: 0),
                     OutboxMatch.Item(words: "next one", spoken: true, seqBefore: 0)]
        let lines = [me(1, "elsewhere", device: "tablet"), me(2, "hello world"), me(3, "next one")]
        XCTAssertEqual(OutboxMatch.assign(items, lines: lines, device: "phone"), [2, 3])
    }

    func testTakenLinesAndIneligibleItemsAreLeftAlone() {
        let items = [OutboxMatch.Item(words: "a", spoken: false, seqBefore: 0, seq: 2),
                     OutboxMatch.Item(words: "a", spoken: true, seqBefore: 0, eligible: false),
                     OutboxMatch.Item(words: "a", spoken: false, seqBefore: 0)]
        let lines = [me(2, "a"), me(5, "a")]
        XCTAssertEqual(OutboxMatch.assign(items, lines: lines, device: "phone"), [nil, nil, 5])
    }

    func testOnlyLinesAfterTheSendBeganCount() {
        let item = OutboxMatch.Item(words: "same words", spoken: false, seqBefore: 7)
        XCTAssertEqual(OutboxMatch.assign([item], lines: [me(6, "same words")], device: "phone"), [nil])
        XCTAssertEqual(OutboxMatch.assign([item], lines: [me(6, "same words"), me(8, "same words")], device: "phone"), [8])
    }
}
