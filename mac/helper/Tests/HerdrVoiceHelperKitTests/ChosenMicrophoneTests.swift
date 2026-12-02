@testable import HerdrVoiceHelperKit
import XCTest

/// The chosen microphone's time limit and log lines, and the microphone probe's command line and lines. No device is used;
/// device names are made up.
final class ChosenMicrophoneTests: XCTestCase {
    func testWorkThatFinishesInTimeIsReturned() {
        let q = DispatchQueue(label: "test.bounded")
        var lateCalls = 0
        let r = BoundedWork.run(seconds: 2, on: q, { 42 }, late: { _ in lateCalls += 1 })
        guard case .finished(let v) = r else { return XCTFail("timed out") }
        XCTAssertEqual(v, 42)
        q.sync {}
        XCTAssertEqual(lateCalls, 0)
    }

    func testWorkThatStallsIsGivenUpOnWithinTheLimitAndClosedWhenItReturns() {
        let q = DispatchQueue(label: "test.bounded.stall")
        let release = DispatchSemaphore(value: 0)
        let closed = expectation(description: "late gets the result")
        let t0 = Date()
        let r = BoundedWork.run(seconds: 0.2, on: q, { () -> String in release.wait(); return "opened" },
                                late: { v in XCTAssertEqual(v, "opened"); closed.fulfill() })
        let waited = Date().timeIntervalSince(t0)
        guard case .timedOut = r else { return XCTFail("should have timed out") }
        XCTAssertLessThan(waited, 1.0, "the caller waits about the limit, not for the work")
        XCTAssertGreaterThanOrEqual(waited, 0.19)
        release.signal()
        wait(for: [closed], timeout: 2)
    }

    func testWorkThatNeverReturnsStillLetsTheCallerGo() {
        let q = DispatchQueue(label: "test.bounded.never")
        let never = DispatchSemaphore(value: 0)
        let t0 = Date()
        let r = BoundedWork.run(seconds: 0.1, on: q, { () -> Int in never.wait(); return 1 }, late: { _ in })
        guard case .timedOut = r else { return XCTFail("should have timed out") }
        XCTAssertLessThan(Date().timeIntervalSince(t0), 1.0)
        never.signal()  // let the queue's thread go at the end of the test
    }

    func testTheLimitIsAFewSeconds() {
        XCTAssertEqual(ChosenMicrophoneWords.startLimit, 3)
    }

    func testTheLogLines() {
        XCTAssertEqual(ChosenMicrophoneWords.started("Desk Mic", rate: 48000, channels: 1, ms: 140),
                       "microphone: recording from Desk Mic (chosen), 48000 Hz, 1 ch, started in 140 ms")
        XCTAssertEqual(ChosenMicrophoneWords.fallback("Desk Mic", "there is no capture device with its UID"),
                       "microphone: could not record from Desk Mic (chosen): there is no capture device with its UID; "
                       + "recording from the system default")
        XCTAssertEqual(ChosenMicrophoneWords.timedOut("Desk Mic"),
                       "microphone: could not record from Desk Mic (chosen): it did not start within 3 s; recording from the system default")
        XCTAssertTrue(ChosenMicrophoneWords.stillStuck("Desk Mic").hasSuffix("an earlier start from it has not returned yet; "
                                                                             + "recording from the system default"))
        let half = [Float](repeating: 0.5, count: 48000)
        XCTAssertEqual(ChosenMicrophoneWords.stopped("Desk Mic", samples: half),
                       "microphone: Desk Mic (chosen) stopped, 48000 samples kept (3.00 s), peak -6.0 dBFS, RMS -6.0 dBFS")
        XCTAssertEqual(ChosenMicrophoneWords.stopped("Desk Mic", samples: []),
                       "microphone: Desk Mic (chosen) stopped, 0 samples kept (0.00 s), peak -inf dBFS, RMS -inf dBFS; "
                       + "no sound came from it")
        let silence = [Float](repeating: 0, count: 16000)
        XCTAssertEqual(ChosenMicrophoneWords.defaultStopped("Laptop Microphone", samples: silence),
                       "microphone: Laptop Microphone (system default) stopped, 16000 samples kept (1.00 s), "
                       + "peak -inf dBFS, RMS -inf dBFS")
        XCTAssertEqual(ChosenMicrophoneWords.defaultStopped(nil, samples: []),
                       "microphone: the system default stopped, 0 samples kept (0.00 s), peak -inf dBFS, RMS -inf dBFS; "
                       + "no sound came from it")
    }

    func testLoudness() {
        XCTAssertEqual(Loudness([0.5, -0.5]).words, "peak -6.0 dBFS, RMS -6.0 dBFS")
        XCTAssertEqual(Loudness([1, 0, 0, 0]).words, "peak 0.0 dBFS, RMS -6.0 dBFS")
        XCTAssertEqual(Loudness([]).words, "peak -inf dBFS, RMS -inf dBFS")
        XCTAssertEqual(Loudness.dBFS(0.001), "-60.0")
        XCTAssertEqual(Loudness.dBFS(0), "-inf")
    }

    // MARK: holding the microphone as a call does

    func testTheHoldCallModeCommandLine() {
        XCTAssertEqual(HelperCommandLine.parse(["--microphone-hold-call-mode"]), .microphoneHoldCallMode(MicrophoneHoldArguments()))
        XCTAssertEqual(MicrophoneHoldArguments().seconds, 20)
        XCTAssertFalse(MicrophoneHoldArguments().askAccess, "it never asks for access unless told to")
        XCTAssertEqual(HelperCommandLine.parse(["--microphone-hold-call-mode", "--seconds", "45", "--ask-access"]),
                       .microphoneHoldCallMode(MicrophoneHoldArguments(seconds: 45, askAccess: true)))
        for wrong in [["--microphone-hold-call-mode", "--seconds"], ["--microphone-hold-call-mode", "--seconds", "0"],
                      ["--microphone-hold-call-mode", "--seconds", "601"], ["--microphone-hold-call-mode", "extra"],
                      ["--microphone-hold-call-mode", "--microphone-hold-call-mode"],
                      ["--microphone-hold-call-mode", "--microphone-probe", "x", "--out", "/o"],
                      ["--microphone-hold-call-mode", "--speech-worker"],
                      ["--microphone-hold-call-mode", "--indicator-pictures", "/p"]] {
            guard case .wrong(let why) = HelperCommandLine.parse(wrong) else { return XCTFail("\(wrong) was taken") }
            XCTAssertTrue(why.hasSuffix(HelperCommandLine.usage), why)
        }
    }

    // MARK: the probe

    func testTheProbeCommandLine() {
        XCTAssertEqual(HelperCommandLine.parse(["--microphone-probe", "usb-desk-mic-01", "--rounds", "5", "--seconds", "3",
                                                "--out", "/tmp/p.txt"]),
                       .microphoneProbe(MicrophoneProbeArguments(uid: "usb-desk-mic-01", rounds: 5, seconds: 3, out: "/tmp/p.txt")))
        XCTAssertEqual(HelperCommandLine.parse(["--out", "/tmp/p.txt", "--microphone-probe", "default"]),
                       .microphoneProbe(MicrophoneProbeArguments(uid: nil, out: "/tmp/p.txt")))
        XCTAssertEqual(HelperCommandLine.parse(["--microphone-probe", "x", "--ask-access", "--out", "/o"]),
                       .microphoneProbe(MicrophoneProbeArguments(uid: "x", out: "/o", askAccess: true)))
        let d = MicrophoneProbeArguments(uid: "x", out: "/o")
        XCTAssertEqual(d.rounds, 3)
        XCTAssertEqual(d.seconds, 2)
        XCTAssertFalse(d.askAccess, "the probe never asks for access unless told to")
        for wrong in [["--microphone-probe"], ["--microphone-probe", "x"], ["--microphone-probe", "x", "--out"],
                      ["--microphone-probe", "x", "--out", "relative.txt"], ["--microphone-probe", "--out", "/o"],
                      ["--microphone-probe", "x", "--out", "/o", "--rounds", "0"],
                      ["--microphone-probe", "x", "--out", "/o", "--rounds", "many"],
                      ["--microphone-probe", "x", "--out", "/o", "--seconds", "0"],
                      ["--microphone-probe", "x", "--out", "/o", "--seconds", "60"],
                      ["--microphone-probe", "x", "--out", "/o", "extra"],
                      ["--microphone-probe", "x", "--microphone-probe", "y", "--out", "/o"],
                      ["--microphone-probe", "x", "--out", "/o", "--speech-worker"],
                      ["--indicator-pictures", "/p", "--microphone-probe", "x", "--out", "/o"]] {
            guard case .wrong(let why) = HelperCommandLine.parse(wrong) else { return XCTFail("\(wrong) was taken") }
            XCTAssertTrue(why.hasSuffix(HelperCommandLine.usage), why)
        }
    }

    func testTheProbeLine() {
        let r = MicrophoneProbeRound(round: 2, of: 5, device: "Desk Mic (chosen)", startMs: 120, fellBack: false,
                                     soFar: [12000, 24000, 36000, 48000], kept: 48160, held: 3.01, peak: 0.25)
        XCTAssertEqual(r.line, "round 2/5: Desk Mic (chosen), start 120 ms, fell back no, so far 12000/24000/36000/48000, "
                       + "kept 48160 samples (3.01 s of 3.01 s held), peak 0.2500")
        let failed = MicrophoneProbeRound(round: 1, of: 1, device: "default (Laptop Microphone)", startMs: 3,
                                          startError: "There is no microphone to record from.", fellBack: false, soFar: [],
                                          kept: 0, held: 0, peak: 0)
        XCTAssertTrue(failed.line.contains("start failed after 3 ms (There is no microphone to record from.)"), failed.line)
        XCTAssertTrue(failed.line.contains("so far -"), failed.line)
        XCTAssertEqual(MicrophoneProbeRound.peak([0.1, -0.5, 0.3]), 0.5)
        XCTAssertEqual(MicrophoneProbeRound.peak([]), 0)
    }

    func testTheProbeFacts() {
        var r = SinkReport()
        r.buffers = 141
        r.formats = [DeliveredFormat(rate: 48000, channels: 3, interleaved: false, sample: "Float32", layout: .added)]
        r.channelPeaks = [0.5, 0.25, 0]
        XCTAssertEqual(MicrophoneProbeFacts.lines(r, kept: [0.5, -0.5]), [
            "  delivered: 48000 Hz, 3 ch, non-interleaved, Float32, no channel layout (an unlabelled one was added)",
            "  buffers: 141 received, 0 gave nothing",
            "  kept: peak -6.0 dBFS, RMS -6.0 dBFS",
            "  raw channel peaks: ch1 -6.0, ch2 -12.0, ch3 -inf dBFS",
        ])
        XCTAssertEqual(MicrophoneProbeFacts.lines(SinkReport(), kept: []), [
            "  delivered: no buffers", "  buffers: 0 received, 0 gave nothing", "  kept: peak -inf dBFS, RMS -inf dBFS",
            "  raw channel peaks: -",
        ])
        XCTAssertEqual(MicrophoneProbeFacts.lines(nil, kept: []), ["  given: nothing (no recording was made)"])
    }
}
