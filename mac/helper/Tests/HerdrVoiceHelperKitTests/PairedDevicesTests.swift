import Foundation
@testable import HerdrVoiceHelperKit
import XCTest

/// One key per device: the server's list of paired devices, the words beside each one, and `PairedDevices` (the list the
/// settings window shows, and the removal). A stand-in for the server's two routes plays the other side; no network, no AppKit.
final class PairedDevicesTests: XCTestCase {

    final class FakeServer: @unchecked Sendable {
        private let lock = NSLock()
        private var _devices: [PairedDevice] = []
        private var _down = false
        private var _removed: [String] = []
        private var _log: [String] = []
        var devices: [PairedDevice] { get { lock.withLock { _devices } } set { lock.withLock { _devices = newValue } } }
        var down: Bool { get { lock.withLock { _down } } set { lock.withLock { _down = newValue } } }
        var removed: [String] { lock.withLock { _removed } }
        var log: [String] { lock.withLock { _log } }
        func list() -> PairedDevices {
            PairedDevices(.init(fetch: {
                if self.down { throw CommandError("Can't reach the server.") }
                return self.devices
            }, remove: { id in
                if self.down { throw CommandError("Can't reach the server.") }
                guard self.devices.contains(where: { $0.id == id }) else { throw CommandError("no such device") }
                self.lock.withLock { self._removed.append(id) }
                self.devices.removeAll { $0.id == id }
            }, log: { l in self.lock.withLock { self._log.append(l) } }))
        }
    }

    func testTheServersListIsRead() {
        let data = Data(#"{"devices":[{"id":"a1","name":"Android phone","created":1700000000000,"last_seen":1700000300000},{"id":"","name":"x"},{"id":"b2","name":"  ","created":5,"last_seen":5}]}"#.utf8)
        XCTAssertEqual(PairedDevice.parseList(data), [PairedDevice(id: "a1", name: "Android phone", created: 1700000000000, lastSeen: 1700000300000),
                                                      PairedDevice(id: "b2", name: "A device", created: 5, lastSeen: 5)])
        XCTAssertEqual(PairedDevice.parseList(Data(#"{"devices":[]}"#.utf8)), [])
        for bad in [#"{"error":"only from this machine"}"#, "not json", #"{"devices":"x"}"#] { XCTAssertNil(PairedDevice.parseList(Data(bad.utf8)), bad) }
    }

    func testLastSeenIsInWords() {
        let now = Date(timeIntervalSince1970: 1_700_100_000)
        let ms = { (secondsAgo: Double) in (now.timeIntervalSince1970 - secondsAgo) * 1000 }
        func words(_ ago: Double?, created: Double = 1_600_000_000_000) -> String {
            PairedDeviceWords.lastSeen(PairedDevice(id: "x", name: "N", created: created, lastSeen: ago.map(ms)), now: now)
        }
        XCTAssertEqual(words(nil), "never")
        XCTAssertEqual(words(10), "just now")
        XCTAssertEqual(words(5 * 60), "5 min ago")
        XCTAssertEqual(words(60 * 60), "1 hour ago")
        XCTAssertEqual(words(3 * 3600), "3 hours ago")
        XCTAssertEqual(words(86400), "1 day ago")
        XCTAssertEqual(words(4 * 86400), "4 days ago")
        let pairedJustNow = PairedDevice(id: "x", name: "N", created: ms(300), lastSeen: ms(300))
        XCTAssertEqual(PairedDeviceWords.lastSeen(pairedJustNow, now: now), "never", "the key has not been used since pairing")
        XCTAssertEqual(PairedDeviceWords.line(PairedDevice(id: "x", name: "Handheld", created: 0, lastSeen: ms(120)), now: now), "Handheld — last seen 2 min ago")
    }

    func testTheQuestionBeforeARemovalIsInPlainWords() {
        XCTAssertEqual(PairedDeviceWords.confirmTitle(PairedDevice(id: "a", name: "Handheld")), "Remove Handheld?")
        XCTAssertEqual(PairedDeviceWords.confirmDetail, "It will have to pair again.")
        XCTAssertEqual(PairedDeviceWords.header, "Paired devices")
    }

    func testTheListIsShownAndARemovalCutsOnlyThatDevice() async {
        let s = FakeServer(); let l = s.list()
        s.devices = [PairedDevice(id: "a1", name: "One"), PairedDevice(id: "b2", name: "Two")]
        let first = await l.refresh()
        XCTAssertEqual(first, .list(s.devices))
        let after = await l.remove(PairedDevice(id: "a1", name: "One"))
        XCTAssertEqual(s.removed, ["a1"])
        XCTAssertEqual(after, .list([PairedDevice(id: "b2", name: "Two")]))
        XCTAssertEqual(s.log, ["server: paired device removed: One"], "the name only")
    }

    func testARemovalTheServerRefusesIsLoggedAndTheListIsReadAgain() async {
        let s = FakeServer(); let l = s.list()
        s.devices = [PairedDevice(id: "b2", name: "Two")]
        let after = await l.remove(PairedDevice(id: "gone", name: "Gone"))   // already removed elsewhere
        XCTAssertEqual(after, .list(s.devices))
        XCTAssertTrue(s.log.last?.hasPrefix("server: paired device Gone not removed (") == true, s.log.last ?? "")
    }

    func testAServerThatDoesNotAnswerIsSaidOnceInTheLog() async {
        let s = FakeServer(); let l = s.list()
        s.down = true
        let a = await l.refresh(), b = await l.refresh()
        guard case .problem(let words) = a else { return XCTFail("expected a problem") }
        XCTAssertFalse(words.isEmpty)
        XCTAssertEqual(a, b)
        XCTAssertEqual(s.log.filter { $0.contains("could not read the paired devices") }.count, 1)
        s.down = false
        let back = await l.refresh()
        XCTAssertEqual(back, .list([]))
        s.down = true
        _ = await l.refresh()
        XCTAssertEqual(s.log.filter { $0.contains("could not read the paired devices") }.count, 2, "said again after it had answered")
    }
}
