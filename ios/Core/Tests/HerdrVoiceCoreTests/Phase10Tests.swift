import XCTest
@testable import HerdrVoiceCore

final class Phase10Tests: XCTestCase {
    private let rule = String(repeating: "─", count: 40)

    // MARK: what the agent wrote leaves out the program's own furniture

    func testAnInputBoxWithRulesAndStatusLinesUnderItIsLeftOut() {
        let screen = """
        > [voice] go

        ⏺ Built 3 targets
          and linked them
        \(rule)
        >
        \(rule)
          ⏵⏵ accept edits on (shift+tab to cycle)
          [Sample Model] [ctx: 12%]
        """
        XCTAssertEqual(TurnText.extract(fromScreen: screen), "⏺ Built 3 targets\n  and linked them")
    }

    func testASingleRuleWithStatusLinesUnderItIsLeftOut() {
        let screen = "> [voice] go\n\nDone.\n\(rule)\n  ? for shortcuts\n  [Sample Model] [ctx: 3%]\n"
        XCTAssertEqual(TurnText.extract(fromScreen: screen), "Done.")
    }

    func testARuleLineInsideTheTextIsLeftOutButTableEdgesStay() {
        let screen = "> [voice] go\n\nPart one\n\(rule)\nPart two\n\n┌────┬────┐\n│ a  │ b  │\n└────┴────┘\n"
        let t = TurnText.extract(fromScreen: screen)!
        XCTAssertEqual(t, "Part one\nPart two\n\n┌────┬────┐\n│ a  │ b  │\n└────┴────┘")
    }

    func testADrawnBoxAtTheBottomIsLeftOut() {
        let top = "╭" + String(repeating: "─", count: 38) + "╮", bottom = "╰" + String(repeating: "─", count: 38) + "╯"
        let screen = "> [voice] go\n\nAll good\n\(top)\n│ >                                    │\n\(bottom)\n  ctrl-c to exit\n"
        XCTAssertEqual(TurnText.extract(fromScreen: screen), "All good")
    }

    // MARK: when a notification is raised

    func testNotificationsFollowTheSwitchesTheScreenAndTheBackgroundSession() {
        let on = NotifySwitches()
        // in the background, kept alive: any thread, every kind
        for k in NotifyKind.allCases {
            XCTAssertTrue(NotificationRules.shouldRaise(k, switches: on, appInFront: false, threadOnScreen: false, awake: true))
            XCTAssertTrue(NotificationRules.shouldRaise(k, switches: on, appInFront: false, threadOnScreen: true, awake: true))
            // once the app let go there is nothing to raise it
            XCTAssertFalse(NotificationRules.shouldRaise(k, switches: on, appInFront: false, threadOnScreen: false, awake: false))
        }
        // in front: not for the thread on screen
        XCTAssertFalse(NotificationRules.shouldRaise(.permission, switches: on, appInFront: true, threadOnScreen: true, awake: true))
        XCTAssertTrue(NotificationRules.shouldRaise(.permission, switches: on, appInFront: true, threadOnScreen: false, awake: true))
        // an announcement in front has the app's own banner
        XCTAssertFalse(NotificationRules.shouldRaise(.announcement, switches: on, appInFront: true, threadOnScreen: false, awake: true))
        // a switch per kind
        XCTAssertFalse(NotificationRules.shouldRaise(.permission, switches: NotifySwitches(permission: false), appInFront: false, threadOnScreen: false, awake: true))
        XCTAssertFalse(NotificationRules.shouldRaise(.announcement, switches: NotifySwitches(announcement: false), appInFront: false, threadOnScreen: false, awake: true))
        XCTAssertTrue(NotificationRules.shouldRaise(.permission, switches: NotifySwitches(announcement: false), appInFront: false, threadOnScreen: false, awake: true))
    }

    func testOneEventIsNotifiedOnce() {
        var l = EventLedger()
        XCTAssertTrue(l.first("ann|t1|4"))
        XCTAssertFalse(l.first("ann|t1|4"))
        XCTAssertTrue(l.first("ann|t1|5"))
        l.forget(prefix: "ann|t1|")
        XCTAssertTrue(l.first("ann|t1|4"))
    }

    func testNotificationWords() {
        XCTAssertEqual(NotificationText.body(.permission, detail: "approve Bash: ls"), "Asks: approve Bash: ls")
        XCTAssertEqual(NotificationText.body(.permission, detail: ""), "Asks for permission.")
        XCTAssertEqual(NotificationText.body(.announcement, detail: String(repeating: "x", count: 300)).count, 160)
    }
}
