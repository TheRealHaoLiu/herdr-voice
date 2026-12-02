import Foundation
@testable import HerdrVoiceHelperKit
import XCTest

/// A renderer that renders when the test says so. It notes how many renders were asked while another was going on.
@MainActor
final class FakeRenderer: PieceRendering {
    private(set) var asked: [String] = []
    private var waiting: [(Result<RenderedPiece, SpeechFileError>) -> Void] = []
    private(set) var overlapped = 0
    private(set) var begins = 0, ends = 0

    func beginLine() { begins += 1 }
    func render(_ text: String, done: @escaping @MainActor (Result<RenderedPiece, SpeechFileError>) -> Void) {
        if !waiting.isEmpty { overlapped += 1 }
        asked.append(text)
        waiting.append(done)
    }
    func endLine() { ends += 1 }
    /// Whether a render is waiting to be answered.
    var busy: Bool { !waiting.isEmpty }
    /// Answers the oldest render: a sound of `seconds`, or a failure.
    func succeed(seconds: Double = 2, ms: Int = 500) {
        guard !waiting.isEmpty else { return XCTFail("no render waits") }
        waiting.removeFirst()(.success(RenderedPiece(sound: Data([1]), seconds: seconds, renderMs: ms)))
    }
    func fail(_ why: String = "The system voice failed (status 1).") {
        guard !waiting.isEmpty else { return XCTFail("no render waits") }
        waiting.removeFirst()(.failure(SpeechFileError(why)))
    }
}

/// A player that plays until the test ends the sound.
@MainActor
final class FakePlayer: PiecePlaying {
    private(set) var plays: [RenderedPiece] = []
    private var done: (() -> Void)?
    private(set) var paused = false
    private(set) var pauses = 0, resumes = 0, stops = 0
    var played = 0.0
    var refuse: String?
    var route = ""
    var playing: Bool { done != nil }

    func beginLine() -> String { route }
    func play(_ piece: RenderedPiece, done: @escaping @MainActor () -> Void) -> String? {
        if let why = refuse { return why }
        plays.append(piece); self.done = done; paused = false; played = 0
        return nil
    }
    func pause() { if done != nil { paused = true; pauses += 1 } }
    func resume() { if paused { paused = false; resumes += 1 } }
    func stop() { done = nil; paused = false; stops += 1 }
    /// The sound playing comes to its end.
    func end() {
        guard let d = done else { return XCTFail("nothing plays") }
        done = nil
        d()
    }
}

@MainActor
final class RenderedVoiceTests: XCTestCase {
    let three = "The first one is here. The second one comes next. And the third one ends it."

    struct Parts {
        let voice: RenderedVoice
        let renderer: FakeRenderer
        let player: FakePlayer
        let live: FakeVoice
        var lines: [String] { box.lines }
        var finishes: Int { box.finishes }
        let box: Box
        final class Box { var lines: [String] = []; var finishes = 0; var now = 0.0 }
        func advance(_ s: Double) { box.now += s }
    }

    func make() -> Parts {
        let box = Parts.Box()
        let r = FakeRenderer(), p = FakePlayer(), l = FakeVoice()
        let v = RenderedVoice(renderer: r, player: p, live: l, clock: { box.now })
        v.log = { box.lines.append($0) }
        v.onFinish = { box.finishes += 1 }
        return Parts(voice: v, renderer: r, player: p, live: l, box: box)
    }

    // MARK: pieces

    private func assertCovers(_ line: String, _ pieces: [SpeechPiece], file: StaticString = #filePath, line l: UInt = #line) {
        let ns = line as NSString
        var at = 0
        for p in pieces {
            XCTAssertEqual(p.range.location, at, "pieces follow each other", file: file, line: l)
            XCTAssertEqual(p.text, ns.substring(with: p.range), file: file, line: l)
            XCTAssertTrue(SpeechPieces.hasLetterOrDigit(p.range, ns) || pieces.count == 1, "no piece without a letter", file: file, line: l)
            if p.range.location > 0, p.range.location < ns.length {
                XCTAssertFalse((0xDC00...0xDFFF).contains(ns.character(at: p.range.location)), "never inside a surrogate pair", file: file, line: l)
            }
            at = p.end
        }
        XCTAssertEqual(at, ns.length, "every character is in a piece", file: file, line: l)
        XCTAssertEqual(pieces.map(\.text).joined(), line, file: file, line: l)
    }

    func testALineIsCutAtSentenceEnds() {
        let pieces = SpeechPieces.split(three)
        XCTAssertEqual(pieces.map(\.text), ["The first one is here. ", "The second one comes next. ", "And the third one ends it."])
        assertCovers(three, pieces)
        XCTAssertEqual(SpeechPieces.split(""), [])
        XCTAssertEqual(SpeechPieces.split("One sentence only").map(\.text), ["One sentence only"])
        let spaced = "  Leading spaces. Then more.  "
        assertCovers(spaced, SpeechPieces.split(spaced))
        let lines = "First line\nSecond line\n\nThird line."
        assertCovers(lines, SpeechPieces.split(lines))
    }

    func testALongSentenceIsCutAtTheClauseNearestItsMiddle() {
        let a = String(repeating: "word ", count: 30) + "and so, " + String(repeating: "more ", count: 2)
        let b = String(repeating: "this ", count: 16) + "comes, then " + String(repeating: "rest ", count: 20) + "end."
        let long = a + b   // one sentence of more than 220 chars with two commas
        XCTAssertGreaterThan((long as NSString).length, 220)
        let pieces = SpeechPieces.split(long)
        assertCovers(long, pieces)
        XCTAssertEqual(pieces.count, 2)
        let middle = (long as NSString).length / 2
        let cuts = [(long as NSString).range(of: "so, ").upperBound, (long as NSString).range(of: "comes, ").upperBound]
        let nearest = cuts.min { abs($0 - middle) < abs($1 - middle) }!
        XCTAssertEqual(pieces[1].range.location, nearest, "the comma nearest the middle, the space after it in the first piece")
        // no clause mark: it stays whole; a long part is cut again
        let plain = String(repeating: "word ", count: 60) + "end."
        XCTAssertEqual(SpeechPieces.split(plain).count, 1)
        let many = (0..<12).map { _ in String(repeating: "word ", count: 8) + "and," }.joined(separator: " ") + " end."
        let parts = SpeechPieces.split(many)
        assertCovers(many, parts)
        XCTAssertTrue(parts.allSatisfy { $0.range.length <= 220 }, parts.map(\.range.length).description)
        // a short sentence is never cut at its commas
        XCTAssertEqual(SpeechPieces.split("Yes, no, maybe.").count, 1)
    }

    func testNumbersAndHyphensAreNotClauses() {
        let ns = "It cost 1,000 dollars at 10:30 for a well-known thing - really; yes – and — so" as NSString
        func at(_ s: String) -> Int { ns.range(of: s).location }
        XCTAssertFalse(SpeechPieces.isClauseMark(ns, at(",000")))
        XCTAssertFalse(SpeechPieces.isClauseMark(ns, at(":30")))
        XCTAssertFalse(SpeechPieces.isClauseMark(ns, at("-known")))
        XCTAssertTrue(SpeechPieces.isClauseMark(ns, at("- really")))
        XCTAssertTrue(SpeechPieces.isClauseMark(ns, at("; yes")))
        XCTAssertTrue(SpeechPieces.isClauseMark(ns, at("– and")))
        XCTAssertTrue(SpeechPieces.isClauseMark(ns, at("— so")))
    }

    func testPiecesWithoutLettersJoinANeighbour() {
        let ns = "Done. 👍🎉 ... Next." as NSString
        let a = NSRange(location: 0, length: 6), mark = NSRange(location: 6, length: 9), b = NSRange(location: 15, length: 5)
        XCTAssertEqual(ns.length, 20)
        XCTAssertEqual(SpeechPieces.joinLetterless([a, mark, b], ns), [NSRange(location: 0, length: 15), b], "to the piece before")
        XCTAssertEqual(SpeechPieces.joinLetterless([mark, b], ns), [NSRange(location: 6, length: 14)], "first: to the piece after")
        XCTAssertEqual(SpeechPieces.joinLetterless([mark], ns), [mark], "nothing but marks: one piece")
        for line in ["Done. 👍 Next one.", "Well... ok!!! ?? Fine.", "🎉🎉🎉", "Read it. 🙂", "!!! Start here.", "Number 42. Yes."] {
            let pieces = SpeechPieces.split(line)
            assertCovers(line, pieces)
            XCTAssertFalse(pieces.isEmpty)
        }
        XCTAssertEqual(SpeechPieces.split("🎉🎉🎉").count, 1)
    }

    func testOtherScriptsAndEmoji() {
        let chinese = "今天天气很好。我们去公园吧！你想去吗？"
        XCTAssertEqual(SpeechPieces.split(chinese).map(\.text), ["今天天气很好。", "我们去公园吧！", "你想去吗？"])
        let mixed = "Привет, мир. Это тест 😀 с эмодзи. ¿Qué tal? Ça va bien. 日本語の文です。"
        assertCovers(mixed, SpeechPieces.split(mixed))
        XCTAssertGreaterThanOrEqual(SpeechPieces.split(mixed).count, 4)
        // a long Chinese sentence is cut at its full-width comma
        let longChinese = String(repeating: "很", count: 120) + "，" + String(repeating: "好", count: 120) + "。"
        let pieces = SpeechPieces.split(longChinese)
        assertCovers(longChinese, pieces)
        XCTAssertEqual(pieces.count, 2)
        XCTAssertEqual(pieces[1].range.location, 121)
        let emoji = "Hi 👋🏽 there. " + String(repeating: "😀", count: 120) + ", " + String(repeating: "x 🎉 ", count: 30) + "end."
        assertCovers(emoji, SpeechPieces.split(emoji))
    }

    // MARK: the heard position

    func testTheHeardPositionFollowsTheTimePlayed() {
        let line = "Hello there. The second sentence is here."
        let piece = NSRange(location: 13, length: 28)   // "The second sentence is here."
        func heard(_ played: Double) -> String {
            let p = HeardEstimate.position(line: line, piece: piece, played: played, duration: 4)
            return (line as NSString).substring(to: p)
        }
        XCTAssertEqual(heard(0), "Hello there. ", "nothing of the piece before its sound")
        XCTAssertEqual(heard(0.2), "Hello there. The", "1 char in: the first word")
        XCTAssertEqual(heard(1), "Hello there. The second", "7 chars in: inside 'second', to its end")
        XCTAssertEqual(heard(2), "Hello there. The second sentence", "14 chars in")
        XCTAssertEqual(heard(4), line)
        XCTAssertEqual(heard(9), line, "never beyond the piece")
        XCTAssertEqual(HeardEstimate.position(line: line, piece: NSRange(location: 0, length: 13), played: 9, duration: 1), 13,
                       "never beyond the piece, even in the middle of the line")
        XCTAssertEqual(HeardEstimate.position(line: line, piece: piece, played: 1, duration: 0), 13)
    }

    func testTheHeardPositionIsNeverInsideASurrogatePair() {
        let line = "😀😀😀😀"   // 8 UTF-16 units
        for k in 0...40 {
            let p = HeardEstimate.position(line: line, piece: NSRange(location: 0, length: 8), played: Double(k) / 10, duration: 4)
            XCTAssertEqual(p % 2, 0, "at \(k)")
        }
        let chinese = "今天天气很好。"
        let p = HeardEstimate.position(line: chinese, piece: NSRange(location: 0, length: 7), played: 1, duration: 4)
        XCTAssertGreaterThanOrEqual(p, 1); XCTAssertLessThanOrEqual(p, 7)
    }

    // MARK: the sequence

    func testPiecesPlayInOrderOneRenderAtATime() {
        let t = make()
        t.player.route = ", on Desk (chosen)"
        t.voice.speak(three)
        XCTAssertTrue(t.voice.isBusy)
        XCTAssertEqual(t.voice.progress?.heardText, "", "before the first sound: nothing heard")
        XCTAssertEqual(t.voice.progress?.text, three)
        XCTAssertEqual(t.renderer.asked, ["The first one is here. "])
        XCTAssertEqual(t.lines.first, "voice: speak (rendered), \(EventLog.size(three)), 3 pieces, on Desk (chosen)")
        t.advance(0.3)
        t.renderer.succeed(seconds: 2)
        XCTAssertEqual(t.player.plays.count, 1, "the first piece plays as soon as it is rendered")
        XCTAssertTrue(t.lines.contains("voice: first sound 300 ms after speak"))
        XCTAssertEqual(t.renderer.asked.count, 2, "the next is rendered while the first plays")
        t.renderer.succeed(seconds: 3)
        XCTAssertEqual(t.renderer.asked.count, 3)
        t.renderer.succeed(seconds: 2.5)
        t.player.end()
        XCTAssertEqual(t.player.plays.map(\.seconds), [2, 3])
        XCTAssertEqual(t.voice.progress?.heardText, "The first one is here. ", "a new piece just started")
        t.player.end()
        t.player.end()
        XCTAssertEqual(t.player.plays.map(\.seconds), [2, 3, 2.5])
        XCTAssertEqual(t.finishes, 1)
        XCTAssertFalse(t.voice.isBusy)
        XCTAssertNil(t.voice.progress)
        XCTAssertEqual(t.renderer.overlapped, 0, "never two renders at once")
        XCTAssertEqual(t.renderer.asked.joined(), three)
        XCTAssertEqual(t.voice.lastHeard, (three as NSString).length)
        XCTAssertFalse(t.voice.lastWentLive)
        XCTAssertTrue(t.live.spoken.isEmpty)
        XCTAssertGreaterThanOrEqual(t.renderer.ends, 1, "the line's files are removed")
        XCTAssertTrue(t.lines.contains { $0.hasPrefix("voice: piece 2 of 3 rendered, 27 chars, render 500 ms, sound 3.00 s") })
        XCTAssertTrue(t.lines.last?.hasPrefix("voice: finish (rendered, ") == true)
        XCTAssertTrue(t.lines.last?.contains("heard to char 76 of 76, first sound 300 ms") == true, t.lines.last ?? "")
        XCTAssertFalse(t.lines.joined().contains("first one"), "no text in the log")
    }

    func testALatePieceIsWaitedForAtTheSentenceEnd() {
        let t = make()
        t.voice.speak(three)
        t.renderer.succeed()
        t.player.end()   // the first piece ends before the second is rendered
        XCTAssertFalse(t.player.playing)
        XCTAssertTrue(t.voice.isBusy)
        XCTAssertEqual(t.voice.progress?.heardText, "The first one is here. ")
        t.advance(0.4)
        t.renderer.succeed()
        XCTAssertEqual(t.player.plays.count, 2)
        XCTAssertEqual(t.voice.waits, [400])
        XCTAssertTrue(t.lines.contains("voice: waited 400 ms for piece 2 of 3"))
        t.renderer.succeed()
        t.player.end(); t.player.end()
        XCTAssertEqual(t.finishes, 1)
        XCTAssertTrue(t.lines.last?.contains("1 wait between pieces, longest 400 ms") == true)
    }

    func testTheHeardTextWhileAPiecePlays() {
        let t = make()
        t.voice.speak(three)
        t.renderer.succeed(seconds: 2)
        t.player.played = 0.5   // a quarter of "The first one is here. " (23 chars): 5 chars, inside "first"
        XCTAssertEqual(t.voice.progress?.heardText, "The first")
    }

    func testPauseAndResume() {
        let t = make()
        t.voice.speak(three)
        // paused before the first sound: the rendered piece waits for the resume
        t.voice.pause()
        XCTAssertTrue(t.voice.isPaused)
        t.renderer.succeed()
        XCTAssertTrue(t.player.plays.isEmpty)
        t.voice.resume()
        XCTAssertEqual(t.player.plays.count, 1)
        // paused while playing: the sound pauses, then goes on
        t.voice.pause()
        XCTAssertEqual(t.player.pauses, 1)
        t.voice.pause()
        XCTAssertEqual(t.player.pauses, 1, "a second pause changes nothing")
        t.renderer.succeed()   // rendering goes on while paused
        XCTAssertEqual(t.player.plays.count, 1)
        t.voice.resume()
        XCTAssertEqual(t.player.resumes, 1)
        XCTAssertFalse(t.voice.isPaused)
        // paused while waiting between pieces
        t.player.end()
        XCTAssertEqual(t.player.plays.count, 2)
        t.player.end()
        t.voice.pause()
        t.advance(5)
        t.renderer.succeed()
        XCTAssertEqual(t.player.plays.count, 2, "nothing plays while paused")
        t.advance(1)
        t.voice.resume()
        XCTAssertEqual(t.player.plays.count, 3)
        XCTAssertEqual(t.voice.waits, [], "the time paused is not a wait")
        t.player.end()
        XCTAssertEqual(t.finishes, 1)
        XCTAssertTrue(t.lines.contains { $0.hasPrefix("voice: pause (rendered, ") })
        XCTAssertTrue(t.lines.contains { $0.hasPrefix("voice: resume (rendered, ") })
    }

    func testStopAtEveryStageFinishesExactlyOnce() {
        // before the first render
        var t = make()
        t.voice.speak(three)
        t.voice.stop()
        XCTAssertEqual(t.finishes, 1)
        t.renderer.succeed()   // a render that comes after the stop
        XCTAssertTrue(t.player.plays.isEmpty)
        XCTAssertEqual(t.finishes, 1)
        XCTAssertFalse(t.voice.isBusy)

        // while a piece plays
        t = make()
        t.voice.speak(three)
        t.renderer.succeed()
        t.player.played = 1
        t.voice.stop()
        XCTAssertEqual(t.finishes, 1)
        XCTAssertFalse(t.player.playing)
        XCTAssertGreaterThan(t.voice.lastHeard, 0)
        t.renderer.succeed()
        XCTAssertEqual(t.player.plays.count, 1)
        XCTAssertEqual(t.finishes, 1)

        // while waiting between pieces
        t = make()
        t.voice.speak(three)
        t.renderer.succeed(); t.player.end()
        t.voice.stop()
        t.renderer.succeed()
        XCTAssertEqual(t.player.plays.count, 1)
        XCTAssertEqual(t.finishes, 1)

        // while paused
        t = make()
        t.voice.speak(three)
        t.renderer.succeed()
        t.voice.pause()
        t.voice.stop()
        XCTAssertFalse(t.voice.isPaused)
        XCTAssertEqual(t.finishes, 1)

        // while the live voice reads the rest: it is stopped, and its own end does not end the line again
        t = make()
        t.voice.speak(three)
        t.renderer.fail()
        XCTAssertTrue(t.live.isBusy)
        t.voice.stop()
        XCTAssertEqual(t.live.stops, 1)
        XCTAssertEqual(t.finishes, 1)
        t.live.speak("late"); t.live.finish()
        XCTAssertEqual(t.finishes, 1)

        // after the end, and twice
        t = make()
        t.voice.speak("Only one.")
        t.renderer.succeed(); t.player.end()
        XCTAssertEqual(t.finishes, 1)
        t.voice.stop(); t.voice.stop()
        XCTAssertEqual(t.finishes, 1)
        XCTAssertEqual(t.lines.filter { $0.hasPrefix("voice: stop") }.count, 0, "no stop is logged when nothing is read")
    }

    func testARenderFailureHandsTheRestToTheLiveVoice() {
        let t = make()
        t.voice.speak(three)
        t.renderer.succeed()
        t.renderer.fail("The system voice took longer than 15 seconds.")
        XCTAssertFalse(t.renderer.busy, "nothing more is rendered")
        XCTAssertEqual(t.renderer.asked.count, 2)
        XCTAssertTrue(t.live.spoken.isEmpty, "the first piece plays to its end first")
        t.player.end()
        XCTAssertEqual(t.live.spoken, ["The second one comes next. And the third one ends it."])
        t.live.heardText = "The second"
        XCTAssertEqual(t.voice.progress?.heardText, "The first one is here. The second")
        t.voice.pause()
        XCTAssertEqual(t.live.pauses, 1)
        t.voice.resume()
        XCTAssertEqual(t.live.resumes, 1)
        t.live.finish()
        XCTAssertEqual(t.finishes, 1)
        XCTAssertTrue(t.voice.lastWentLive)
        XCTAssertTrue(t.lines.contains { $0.contains("piece 2 of 3 could not be rendered (The system voice took longer than 15 seconds.)") })
        XCTAssertTrue(t.lines.contains("voice: reading live from char 23 of 76, 53 chars"))
        XCTAssertTrue(t.lines.last?.contains("the rest read live from char 23") == true)
    }

    func testAFirstPieceThatFailsIsTheWholeLineReadLive() {
        let t = make()
        t.voice.speak(three)
        t.renderer.fail()
        XCTAssertEqual(t.live.spoken, [three])
        XCTAssertTrue(t.player.plays.isEmpty)
        t.live.finish()
        XCTAssertEqual(t.finishes, 1)
        // a player that cannot play hands over the same way
        let u = make()
        u.player.refuse = "the player did not start"
        u.voice.speak(three)
        u.renderer.succeed()
        XCTAssertEqual(u.live.spoken, [three])
        u.live.finish()
        XCTAssertEqual(u.finishes, 1)
        // an empty line has nothing to render
        let e = make()
        e.voice.speak("")
        XCTAssertEqual(e.live.spoken, [""])
        XCTAssertTrue(e.renderer.asked.isEmpty)
        e.live.finish()
        XCTAssertEqual(e.finishes, 1)
    }

    func testANewLineWhileBusyEndsTheOldOneWithoutAFinish() {
        let t = make()
        t.voice.speak(three)
        t.renderer.succeed()
        t.voice.speak("Another line.")
        XCTAssertEqual(t.finishes, 0)
        XCTAssertTrue(t.lines.contains { $0.hasPrefix("voice: speak over a line still busy (") })
        t.renderer.succeed()   // the old line's second render: dropped
        XCTAssertEqual(t.player.plays.count, 1)
        t.renderer.succeed()   // the new line's piece
        XCTAssertEqual(t.player.plays.count, 2)
        XCTAssertEqual(t.voice.progress?.text, "Another line.")
        t.player.end()
        XCTAssertEqual(t.finishes, 1)
    }

    // MARK: the sound files

    func testTheSoundIsReadAndItsLongSilencesCut() throws {
        let rate = 1000
        let sound = [Int16](repeating: 0, count: 400) + [Int16](repeating: 5000, count: 300) + [Int16](repeating: 50, count: 100)
        let wav = SpeechClip.wav(sound, rate: rate)
        let (samples, r) = try RenderedSound.read(wav)
        XCTAssertEqual(r, rate)
        XCTAssertEqual(samples, sound)
        let ends = RenderedSound.silentEnds(samples)
        XCTAssertEqual(ends.leading, 400)
        XCTAssertEqual(ends.trailing, 100, "50 is below -50 dBFS (104)")
        XCTAssertEqual(RenderedSound.trimmed(samples, rate: rate).count, 150 + 300 + 100, "150 ms kept at the start; 100 ms at the end is kept whole")
        let piece = try RenderedSound.piece(from: wav, renderMs: 77)
        XCTAssertEqual(piece.renderedSeconds, 0.8, accuracy: 0.0001)
        XCTAssertEqual(piece.seconds, 0.55, accuracy: 0.0001)
        XCTAssertEqual([piece.leadingSilenceMs, piece.trailingSilenceMs, piece.renderMs], [400, 100, 77])
        XCTAssertEqual(WavHeader(piece.sound)?.dataBytes, 1100)
        XCTAssertEqual(RenderedSound.trimmed([Int16](repeating: 0, count: 900), rate: rate).count, 150, "all silent")
        XCTAssertEqual(RenderedSound.silentEnds([0, 104, 0]).leading, 1, "104 is at the limit and counts as sound")
        XCTAssertThrowsError(try RenderedSound.read(Data("junk".utf8)))
        XCTAssertThrowsError(try RenderedSound.read(SpeechClip.wav([], rate: 1000)))
        XCTAssertThrowsError(try RenderedSound.read(aiff([[1]])), "AIFF is not what is asked for")
    }

    func testTheRendererAsksSayForTheSystemVoiceOnItsInputInAPrivateFolder() async throws {
        let base = TestBed.cacheRoot.appendingPathComponent("rendered-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        // a folder left by a helper that no longer runs is swept; one of a running helper is kept
        let dead = base.appendingPathComponent("\(SystemVoiceRenderer.folderPrefix)999999-old", isDirectory: true)
        let alive = base.appendingPathComponent("\(SystemVoiceRenderer.folderPrefix)\(getpid())-other", isDirectory: true)
        for f in [dead, alive] { try FileManager.default.createDirectory(at: f, withIntermediateDirectories: false) }
        let wav = SpeechClip.wav([Int16](repeating: 3000, count: 480), rate: 48000)
        let say = FakeSay(.writes(wav))
        let renderer = SystemVoiceRenderer(runner: say, base: base)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dead.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: alive.path))
        renderer.beginLine()
        let folders = try FileManager.default.contentsOfDirectory(atPath: base.path).filter { $0.hasPrefix(SystemVoiceRenderer.folderPrefix) && $0 != alive.lastPathComponent }
        XCTAssertEqual(folders.count, 1)
        let folder = base.appendingPathComponent(folders[0])
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o700)
        let result = await withCheckedContinuation { c in renderer.render("-v Zarvox hello") { c.resume(returning: $0) } }
        let piece = try result.get()
        XCTAssertEqual(piece.seconds, 0.01, accuracy: 0.0001)
        let argv = try XCTUnwrap(say.calls.first)
        XCTAssertEqual(argv[0], "/usr/bin/say")
        XCTAssertEqual(argv[1], "-o")
        XCTAssertTrue(argv[2].hasPrefix(folder.path + "/") && argv[2].hasSuffix(".wav"))
        XCTAssertEqual(Array(argv[3...]), ["--file-format=WAVE", "--data-format=LEI16@48000"])
        XCTAssertFalse(argv.contains("-v"), "no -v: the system voice")
        XCTAssertEqual(say.inputs, ["-v Zarvox hello"], "the text goes on standard input")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [], "the file is removed once read")
        renderer.endLine()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the folder is removed when the line ends")
        renderer.endLine()
    }

    func testRenderFailuresAreSaidInWords() async throws {
        let base = TestBed.cacheRoot.appendingPathComponent("rendered-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let cases: [(FakeSay.Way, String)] = [
            (.status(1), "The system voice failed (status 1)."),
            (.slow, "The system voice took longer than 15 seconds."),
            (.nothing, "The system voice wrote nothing."),
            (.writes(Data("junk".utf8)), "The system voice's file is not WAV."),
            (.writes(SpeechClip.wav([], rate: 48000)), "The system voice made no sound."),
        ]
        for (way, why) in cases {
            let renderer = SystemVoiceRenderer(runner: FakeSay(way), base: base)
            renderer.beginLine()
            let result = await withCheckedContinuation { c in renderer.render("hello") { c.resume(returning: $0) } }
            XCTAssertEqual(result, .failure(SpeechFileError(why)))
            renderer.endLine()
        }
        // a render still going on when the line ends never answers
        let slow = SystemVoiceRenderer(runner: FakeSay(.writes(SpeechClip.wav([1], rate: 48000)), delay: 0.2), base: base)
        slow.beginLine()
        var answered = false
        slow.render("hello") { _ in answered = true }
        slow.endLine()
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertFalse(answered)
    }

    // MARK: the setting and the probe's command line

    func testTheVoiceEngineSetting() {
        final class Store: SettingsStore {
            var values: [String: Any] = [:]
            func object(forKey key: String) -> Any? { values[key] }
            func set(_ value: Any?, forKey key: String) { values[key] = value }
        }
        let s = Store()
        XCTAssertEqual(VoiceEngineSetting.current(s), .rendered)
        s.set("live", forKey: "voiceEngine")
        XCTAssertEqual(VoiceEngineSetting.current(s), .live)
        s.set("rendered", forKey: "voiceEngine")
        XCTAssertEqual(VoiceEngineSetting.current(s), .rendered)
        s.set("other", forKey: "voiceEngine")
        XCTAssertEqual(VoiceEngineSetting.current(s), .rendered)
        s.set(1, forKey: "voiceEngine")
        XCTAssertEqual(VoiceEngineSetting.current(s), .rendered)
    }

    func testTheRenderProbesCommandLine() {
        XCTAssertEqual(HelperCommandLine.parse(["--voice-render-probe", "--silent"]),
                       .voiceRenderProbe(VoiceRenderProbeArguments(silent: true)))
        XCTAssertEqual(HelperCommandLine.parse(["--voice-render-probe"]), .voiceRenderProbe(VoiceRenderProbeArguments(silent: false)))
        XCTAssertEqual(HelperCommandLine.parse(["--voice-render-probe", "--text", "Hello there.", "--out", "/tmp/r.txt"]),
                       .voiceRenderProbe(VoiceRenderProbeArguments(silent: false, text: "Hello there.", out: "/tmp/r.txt")))
        for wrong in [["--voice-render-probe", "--out", "rel.txt"], ["--voice-render-probe", "--text"],
                      ["--voice-render-probe", "--bogus"], ["--voice-render-probe", "--voice-render-probe"],
                      ["--voice-render-probe", "--voice-cut-probe", "--after-words", "3"],
                      ["--voice-render-probe", "--speech-worker"]] {
            guard case .wrong(let why) = HelperCommandLine.parse(wrong) else { return XCTFail("\(wrong) was taken") }
            XCTAssertTrue(why.hasSuffix(HelperCommandLine.usage), why)
        }
        let sample = VoiceRenderProbeArguments.sampleText
        XCTAssertEqual(SpeechPieces.split(sample).count, 5)
        XCTAssertEqual(sample.split(separator: " ").count, 66)
    }
}
