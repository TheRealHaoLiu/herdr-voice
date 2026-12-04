import Foundation
@testable import HerdrVoiceHelperKit
import XCTest

/// Pairing needs approval on this Mac: the server's list of waiting requests, the words of the question, and `PairApprovals`
/// (shows each new request once, takes the question away when the request is gone, answers Allow or Deny, one log line each).
/// A stand-in for the server's two routes plays the other side; no network, no AppKit.
final class PairApprovalTests: XCTestCase {

    /// The server's side: the list it gives, whether it answers, and what it was told.
    final class FakeServer: @unchecked Sendable {
        private let lock = NSLock()
        private var _list: [PairRequest] = []
        private var _down = false
        private var _answers: [String] = []
        private var _refuseAnswers = false
        private var _shown: [String] = []
        private var _dismissed: [String] = []
        private var _log: [String] = []
        var list: [PairRequest] { get { lock.withLock { _list } } set { lock.withLock { _list = newValue } } }
        var down: Bool { get { lock.withLock { _down } } set { lock.withLock { _down = newValue } } }
        var refuseAnswers: Bool { get { lock.withLock { _refuseAnswers } } set { lock.withLock { _refuseAnswers = newValue } } }
        var answers: [String] { lock.withLock { _answers } }
        var shown: [String] { lock.withLock { _shown } }
        var dismissed: [String] { lock.withLock { _dismissed } }
        var log: [String] { lock.withLock { _log } }

        func fetch() async throws -> [PairRequest] {
            if down { throw CommandError("Can't reach the server.") }
            return list
        }
        func answer(_ id: String, _ allow: Bool) async throws {
            if refuseAnswers { throw CommandError("no such pairing request") }
            lock.withLock { _answers.append("\(id):\(allow ? "allow" : "deny")") }
            list.removeAll { $0.id == id }   // the server drops a request once answered
        }
        func approvals() -> PairApprovals {
            PairApprovals(.init(fetch: { try await self.fetch() }, answer: { try await self.answer($0, $1) },
                                show: { r in self.lock.withLock { self._shown.append(r.id) } },
                                dismiss: { id in self.lock.withLock { self._dismissed.append(id) } },
                                log: { l in self.lock.withLock { self._log.append(l) } },
                                sleep: { _ in try? await Task.sleep(nanoseconds: 5_000_000) }, interval: 0.005))
        }
    }

    func testTheServersListIsRead() throws {
        let data = Data(#"{"requests":[{"id":"a1","name":"Android phone","ip":"192.0.2.20","age_s":3},{"id":"","name":"x","ip":"y"},{"id":"b2","name":"  ","ip":"192.0.2.21"}]}"#.utf8)
        XCTAssertEqual(PairRequest.parseList(data), [PairRequest(id: "a1", name: "Android phone", ip: "192.0.2.20", ageSeconds: 3),
                                                     PairRequest(id: "b2", name: "A device", ip: "192.0.2.21")])
        XCTAssertEqual(PairRequest.parseList(Data(#"{"requests":[]}"#.utf8)), [])
        for bad in [#"{"error":"only from this machine"}"#, "not json", #"{"requests":"x"}"#] { XCTAssertNil(PairRequest.parseList(Data(bad.utf8)), bad) }
    }

    func testTheQuestionIsInPlainWords() {
        let r = PairRequest(id: "a1", name: "Handheld", ip: "192.0.2.20")
        XCTAssertEqual(PairApprovalWords.title, "A device wants to pair")
        XCTAssertEqual(PairApprovalWords.message(r), "Handheld at 192.0.2.20 wants to pair with this Mac.")
        XCTAssertEqual([PairApprovalWords.allow, PairApprovalWords.deny], ["Allow", "Deny"])
    }

    func testANewRequestIsShownOnceAndAllowedOnce() async {
        let s = FakeServer(); let a = s.approvals()
        s.list = [PairRequest(id: "a1", name: "Handheld", ip: "192.0.2.20")]
        await a.poll(); await a.poll(); await a.poll()
        XCTAssertEqual(s.shown, ["a1"], "shown once, however often the list is read")
        await a.respond(to: "a1", allow: true)
        XCTAssertEqual(s.answers, ["a1:allow"])
        let asking = await a.asking
        XCTAssertEqual(asking, [])
        await a.poll()
        XCTAssertEqual(s.shown, ["a1"], "answered requests are not asked again")
        XCTAssertEqual(s.log, ["server: pairing request shown: Handheld at 192.0.2.20", "server: pairing request allowed: Handheld at 192.0.2.20"])
        await a.respond(to: "a1", allow: true)
        XCTAssertEqual(s.answers, ["a1:allow"], "a second press answers nothing")
    }

    func testDenySendsDenyAndTwoRequestsAreTwoQuestions() async {
        let s = FakeServer(); let a = s.approvals()
        s.list = [PairRequest(id: "a1", name: "One", ip: "192.0.2.20"), PairRequest(id: "b2", name: "Two", ip: "192.0.2.21")]
        await a.poll()
        XCTAssertEqual(s.shown.sorted(), ["a1", "b2"])
        await a.respond(to: "b2", allow: false)
        XCTAssertEqual(s.answers, ["b2:deny"])
        XCTAssertTrue(s.log.contains("server: pairing request denied: Two at 192.0.2.21"))
        let asking = await a.asking.map(\.id)
        XCTAssertEqual(asking, ["a1"])
    }

    func testAQuestionIsTakenAwayWhenItsRequestIsGone() async {
        let s = FakeServer(); let a = s.approvals()
        s.list = [PairRequest(id: "a1", name: "Phone", ip: "192.0.2.20")]
        await a.poll()
        s.list = []   // it ran out
        await a.poll()
        XCTAssertEqual(s.dismissed, ["a1"])
        XCTAssertEqual(s.log.last, "server: pairing request gone before an answer: Phone at 192.0.2.20")
        await a.respond(to: "a1", allow: true)
        XCTAssertEqual(s.answers, [], "nothing is sent for a question that was taken away")
    }

    func testAnAnswerTheServerRefusesIsLoggedAndTheQuestionStaysGone() async {
        let s = FakeServer(); let a = s.approvals()
        s.list = [PairRequest(id: "a1", name: "Phone", ip: "192.0.2.20")]
        await a.poll()
        s.refuseAnswers = true   // it ran out between the look and the press
        await a.respond(to: "a1", allow: true)
        XCTAssertTrue(s.log.last?.hasPrefix("server: pairing request allow not taken (") == true, s.log.last ?? "")
        let asking = await a.asking
        XCTAssertEqual(asking, [])
    }

    func testAServerThatDoesNotAnswerChangesNothingAndIsLoggedOnce() async {
        let s = FakeServer(); let a = s.approvals()
        s.list = [PairRequest(id: "a1", name: "Phone", ip: "192.0.2.20")]
        await a.poll()
        s.down = true
        await a.poll(); await a.poll()
        XCTAssertEqual(s.dismissed, [], "an unreachable server is not a vanished request")
        XCTAssertEqual(s.log.filter { $0.contains("could not read the pairing requests") }.count, 1)
    }

    func testStoppingTakesEveryQuestionAway() async {
        let s = FakeServer(); let a = s.approvals()
        s.list = [PairRequest(id: "a1", name: "One", ip: "192.0.2.20"), PairRequest(id: "b2", name: "Two", ip: "192.0.2.21")]
        await a.poll()
        await a.stop()
        XCTAssertEqual(s.dismissed.sorted(), ["a1", "b2"])
        let asking = await a.asking
        XCTAssertEqual(asking, [])
    }

    func testTheLoopLooksUntilStopped() async throws {
        let s = FakeServer(); let a = s.approvals()
        await a.start(); await a.start()   // a second start does not make a second loop
        s.list = [PairRequest(id: "a1", name: "Phone", ip: "192.0.2.20")]
        for _ in 0..<200 where s.shown.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(s.shown, ["a1"])
        await a.stop()
        s.list = [PairRequest(id: "b2", name: "Later", ip: "192.0.2.21")]
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(s.shown, ["a1"], "nothing is looked at after stop")
    }
}
