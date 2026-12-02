import CoreGraphics
import Foundation
@testable import HerdrVoiceHelperKit
import XCTest

/// What the floating indicator shows for each state, and where it goes on the screens.
final class IndicatorTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_000_000)
    func show(_ i: IndicatorState.Input) -> IndicatorState { IndicatorState.make(i, now: now) }
    func input(_ phase: VoiceClient.Phase = .idle) -> IndicatorState.Input { IndicatorState.Input(phase: phase, key: "Option+Command") }

    let web = AgentLabel(space: "web", session: "fix the login redirect")
    let docs = AgentLabel(space: "docs", session: "notes")

    func testIdleNamesTheFocusedAgentAndTheKey() {
        XCTAssertEqual(show(input()), IndicatorState(symbol: "waveform", title: "Herdr Voice", detail: "Hold Option+Command to talk", tone: .quiet))
        var i = input(); i.focus = web
        XCTAssertEqual(show(i), IndicatorState(symbol: "waveform", title: "fix the login redirect", space: "web",
                                               detail: "Hold Option+Command to talk", tone: .quiet), "space, then session; dimmed")
        i.focus = AgentLabel(space: "  ", session: "notes")
        XCTAssertNil(show(i).space, "a space with no name is left out")
    }

    func testTheCountOfTheFocusedAgentsUnheardLines() {
        var i = input(); i.focus = web; i.unheard = 3
        XCTAssertEqual(show(i).count, 3)
        i.unheard = 0
        XCTAssertNil(show(i).count, "no button with nothing unheard")
        i.focus = nil; i.unheard = 3
        XCTAssertNil(show(i).count, "no button without a focused agent")
        XCTAssertEqual(show(i).title, "Herdr Voice")
        i.focus = web; i.unheard = 12; i.muted = true
        XCTAssertEqual(show(i).count, 12, "muted: the lines wait, and are counted")
        i.muted = false; i.notice = "Skipped"; i.noticeAt = now
        XCTAssertEqual(show(i).count, 12, "a notice keeps the count")
        i.notice = nil; i.phase = .recording; i.talkingTo = web
        XCTAssertNil(show(i).count, "not while talking")
    }

    func testFocusIsNotTheReader() {
        // the voice reads another agent: the title stays on the focused one, with the idle symbol
        var i = input(); i.focus = web; i.reading = .anotherAgent; i.unheard = 2
        XCTAssertEqual(show(i), IndicatorState(symbol: "waveform", title: "fix the login redirect", space: "web", count: 2,
                                               detail: "Hold Option+Command to talk", tone: .quiet))
        // no focus at all while another agent is read
        i.focus = nil
        XCTAssertEqual(show(i), IndicatorState(symbol: "waveform", title: "Herdr Voice", detail: "Hold Option+Command to talk", tone: .quiet))
    }

    func testFocusIsTheReader() {
        var i = input(); i.focus = web; i.reading = .focusedAgent
        XCTAssertEqual(show(i), IndicatorState(symbol: "speaker.wave.2.fill", title: "fix the login redirect", space: "web",
                                               detail: "Hold Option+Command to talk", tone: .active))
        i.unheard = 1
        XCTAssertEqual(show(i).count, 1, "more lines wait behind the one being read")
    }

    func testMuted() {
        var i = input(); i.muted = true; i.focus = web
        XCTAssertEqual(show(i), IndicatorState(symbol: "speaker.slash", title: "fix the login redirect", space: "web",
                                               detail: "Muted. Hold Option+Command to talk", tone: .quiet))
        i.focus = nil
        XCTAssertEqual(show(i).title, "Herdr Voice")
    }

    func testRecordingNamesTheAgentOnceKnownAndShowsTheWords() {
        var i = input(.starting)
        XCTAssertEqual(show(i), IndicatorState(symbol: "mic.fill", title: "Recording", detailKind: .liveWords, tone: .recording))
        i.phase = .recording; i.talkingTo = web; i.focus = docs; i.muted = true
        XCTAssertEqual(show(i).title, "fix the login redirect", "talking comes before mute and the focus")
        XCTAssertEqual(show(i).space, "web")
        XCTAssertNil(show(i).detail)
        i.liveWords = "run the tests"
        XCTAssertEqual(show(i).detail, "run the tests")
        XCTAssertEqual(show(i).detailKind, .liveWords)
        i.problems = [.modelLoading]; i.notice = "Nothing was sent."; i.noticeAt = now
        XCTAssertEqual(show(i).symbol, "mic.fill", "neither a notice nor a problem covers the recording")
    }

    func testHearing() {
        var i = input(.hearing)
        XCTAssertEqual(show(i), IndicatorState(symbol: "ellipsis", title: "Hearing…", tone: .active))
        i.talkingTo = web
        XCTAssertEqual(show(i), IndicatorState(symbol: "ellipsis", title: "fix the login redirect", space: "web", detail: "Hearing…", tone: .active))
    }

    func testANoticeShowsForSixSecondsThenTheStateAgain() {
        var i = input(); i.focus = docs; i.reading = .focusedAgent
        i.notice = "Nothing sent. That did not sound like a message."
        i.noticeAt = now.addingTimeInterval(-5.9)
        XCTAssertEqual(show(i), IndicatorState(symbol: "text.bubble", title: "notes", space: "docs", detail: i.notice, tone: .active))
        XCTAssertEqual(IndicatorState.noticeEnds(i, now: now), now.addingTimeInterval(0.1))
        i.noticeAt = now.addingTimeInterval(-6)
        XCTAssertEqual(show(i).symbol, "speaker.wave.2.fill")
        XCTAssertNil(IndicatorState.noticeEnds(i, now: now))
        i.noticeAt = nil
        XCTAssertEqual(show(i).symbol, "speaker.wave.2.fill", "a notice without a time is old")
    }

    func testStandingProblems() {
        var i = input(); i.problems = [.modelLoading]
        XCTAssertEqual(show(i), IndicatorState(symbol: "hourglass", title: "Herdr Voice", detail: "Speech model loading…", tone: .active))
        i.problems = [.modelFailed]
        XCTAssertEqual(show(i), IndicatorState(symbol: "exclamationmark.triangle", title: "Herdr Voice", detail: "Speech model failed to load", tone: .warning))
        i.focus = web
        XCTAssertEqual(show(i).title, "fix the login redirect", "the focused agent with a problem")
        i.focus = nil
        i.problems = [.modelLoading, .keyTaken]
        XCTAssertEqual(show(i).symbol, "exclamationmark.triangle", "the worse one names the symbol")
        XCTAssertEqual(show(i).detail, "Speech model loading…\nTalk key taken by another app")
        i.muted = true
        XCTAssertEqual(show(i).symbol, "speaker.slash")
        XCTAssertEqual(show(i).tone, .warning)
        i.muted = false; i.focus = docs; i.reading = .focusedAgent
        XCTAssertEqual(show(i).symbol, "speaker.wave.2.fill")
        XCTAssertEqual(show(i).detail, "Speech model loading…\nTalk key taken by another app")
    }

    // MARK: the agent's name: space and session

    func testTheLabel() {
        XCTAssertEqual(web.text, "web · fix the login redirect")
        XCTAssertEqual(AgentLabel(session: "notes").text, "notes")
        XCTAssertEqual(AgentLabel(space: "", session: "notes").text, "notes")
        let a = FocusedAgent(address: TerminalAddress("t7")!, name: "fix the login redirect", space: "web")
        XCTAssertEqual(a.label, web)
        var b = a; b.tab = "release"
        XCTAssertEqual(b.label, AgentLabel(space: "web", session: "release"), "a named tab, as the agents list shows it")
        let c = FocusedAgent(address: TerminalAddress("t7")!)
        XCTAssertEqual(c.label, AgentLabel(session: "t7"), "nothing known: the terminal")
    }

    // MARK: placement

    let main = CGRect(x: 0, y: 0, width: 1440, height: 875)
    let side = CGRect(x: 1440, y: 0, width: 1920, height: 1055)
    let size = CGSize(width: 200, height: 40)

    func testTheStandardPlaceIsTheBottomRightOfTheMainScreen() {
        let f = IndicatorPlacement.restore(size: size, saved: nil, screens: [main, side], main: main)
        XCTAssertEqual(f, CGRect(x: 1440 - 16 - 200, y: 16, width: 200, height: 40))
    }

    func testASavedPlaceIsKeptAndOneOffEveryScreenComesBack() {
        let saved = CGRect(x: 1600, y: 500, width: 200, height: 40)
        XCTAssertEqual(IndicatorPlacement.restore(size: size, saved: saved, screens: [main, side], main: main), saved)
        // the second screen is gone
        XCTAssertEqual(IndicatorPlacement.restore(size: size, saved: saved, screens: [main], main: main),
                       IndicatorPlacement.standard(size: size, main: main))
        // half over the edge of a screen: pulled fully onto it
        let edge = CGRect(x: 1340, y: 500, width: 200, height: 40)
        XCTAssertEqual(IndicatorPlacement.restore(size: size, saved: edge, screens: [main], main: main).maxX, 1440)
    }

    func testGrowingKeepsTheNearestCorner() {
        let bottomRight = CGRect(x: 1224, y: 16, width: 200, height: 40)
        let grown = IndicatorPlacement.resized(bottomRight, to: CGSize(width: 300, height: 90), on: main)
        XCTAssertEqual(grown, CGRect(x: 1124, y: 16, width: 300, height: 90), "grows up and to the left")
        let topLeft = CGRect(x: 16, y: 800, width: 200, height: 40)
        let grown2 = IndicatorPlacement.resized(topLeft, to: CGSize(width: 300, height: 90), on: main)
        XCTAssertEqual(grown2, CGRect(x: 16, y: 750, width: 300, height: 90), "grows down and to the right")
        let tooHigh = IndicatorPlacement.kept(CGRect(x: 100, y: 860, width: 200, height: 40), on: main)
        XCTAssertEqual(tooHigh.maxY, 875)
    }
}
