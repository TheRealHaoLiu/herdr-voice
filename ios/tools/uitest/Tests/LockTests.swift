import XCTest

/// One test per step; the shell driver (`run.sh`) runs them one at a time between actions on the app.
final class LockTests: XCTestCase {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    var shots: String { ProcessInfo.processInfo.environment["HV_SHOTS"] ?? NSTemporaryDirectory() }
    var shotName: String { ProcessInfo.processInfo.environment["HV_NAME"] ?? "shot" }
    var button: String { ProcessInfo.processInfo.environment["HV_BUTTON"] ?? "Stop" }

    func shoot(_ n: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? png.write(to: URL(fileURLWithPath: shots + "/" + n + ".png"))
    }

    func pressLock() { XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton")) }

    /// Lock, wake the screen, photograph the lock screen.
    func testLockAndShoot() {
        pressLock(); sleep(2)
        pressLock(); sleep(3)
        shoot(shotName)
    }

    /// Home screen with the app behind: the compact Dynamic Island, then the expanded one.
    func testIsland() {
        XCUIDevice.shared.press(.home); sleep(3)
        shoot(shotName + "-compact")
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03)).press(forDuration: 1.2); sleep(2)
        shoot(shotName + "-expanded")
    }

    /// Lock, wake the screen, photograph it, then tap the activity's button (HV_BUTTON) and photograph again: one run, for
    /// buttons that only exist for a few seconds.
    func testLockShootTap() {
        pressLock(); sleep(2)
        pressLock(); sleep(2)
        shoot(shotName)
        let b = springboard.buttons[button]
        XCTAssertTrue(b.waitForExistence(timeout: 6), "no button \(button) on screen")
        b.tap(); sleep(1)
        shoot(shotName + "-after")
    }

    /// Tap a button of the Live Activity on the lock screen or in the expanded island.
    func testTap() {
        let b = springboard.buttons[button]
        XCTAssertTrue(b.waitForExistence(timeout: 8), "no button \(button) on screen")
        b.tap(); sleep(2)
        shoot(shotName)
    }

    /// The one-time system question "Allow Live Activities from ...?": answer Allow (its button has this identifier).
    func testApprovePrompt() {
        let b = springboard.buttons.matching(identifier: "swipe-action-button-identifier").matching(NSPredicate(format: "label IN {'Allow', 'Always Allow'}")).firstMatch
        if b.waitForExistence(timeout: 6) { b.tap(); sleep(2) }
        shoot(shotName)
    }

    /// Photograph and list what the home screen process shows (to find the buttons).
    func testDump() {
        shoot(shotName)
        try? springboard.debugDescription.write(toFile: shots + "/" + shotName + ".txt", atomically: true, encoding: .utf8)
    }

    /// Press and hold a button of the app while a photograph is taken from another thread (shows a pressed state).
    /// HV_BUNDLE is the app's bundle id; HV_BUTTON is the start of the button's label.
    func testPressHeld() {
        let app = XCUIApplication(bundleIdentifier: ProcessInfo.processInfo.environment["HV_BUNDLE"] ?? "")
        let b = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", button)).firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 10), "no button \(button)")
        let name = shotName
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { self.shoot(name) }
        b.press(forDuration: 3.5)
    }

    var app: XCUIApplication { XCUIApplication(bundleIdentifier: ProcessInfo.processInfo.environment["HV_BUNDLE"] ?? "") }

    /// Tap the app element with this accessibility identifier (HV_ID), then photograph.
    func testTapId() {
        let id = ProcessInfo.processInfo.environment["HV_ID"] ?? ""
        let e = app.descendants(matching: .any).matching(identifier: id).firstMatch
        XCTAssertTrue(e.waitForExistence(timeout: 10), "no element \(id)")
        var tries = 0
        while !e.isHittable && tries < 6 { app.swipeUp(); tries += 1 }   // a form may need scrolling to reach it
        e.tap(); sleep(2)
        shoot(shotName)
    }

    /// Tap a button of the app whose label is exactly HV_ID (a menu item or a button of a confirmation dialog), then photograph.
    func testTapLabel() {
        let label = ProcessInfo.processInfo.environment["HV_ID"] ?? ""
        let b = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 10), "no button \(label)")
        b.tap(); sleep(2)
        shoot(shotName)
    }

    /// Open a menu (HV_ID is its identifier), photograph it, tap the item labelled HV_LABEL, photograph the result,
    /// and when HV_LABEL2 is set tap that one too (a button of a confirmation dialog) and photograph that.
    func testMenu() {
        let env = ProcessInfo.processInfo.environment
        let m = app.descendants(matching: .any).matching(identifier: env["HV_ID"] ?? "").firstMatch
        XCTAssertTrue(m.waitForExistence(timeout: 10), "no menu \(env["HV_ID"] ?? "")")
        m.tap(); sleep(1); shoot(shotName + "-menu")
        func item(_ l: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", l)).firstMatch }
        let a = item(env["HV_LABEL"] ?? "")
        XCTAssertTrue(a.waitForExistence(timeout: 8), "no item \(env["HV_LABEL"] ?? "")")
        a.tap(); sleep(2); shoot(shotName + "-after")
        if let l2 = env["HV_LABEL2"], !l2.isEmpty {
            let b = item(l2)
            XCTAssertTrue(b.waitForExistence(timeout: 8), "no item \(l2)")
            b.tap(); sleep(2); shoot(shotName + "-final")
        }
    }

    /// The home screen, with the app behind it (photographed after a short wait).
    func testHome() {
        XCUIDevice.shared.press(.home); sleep(2)
        shoot(shotName)
    }

    /// The system's question "Allow notifications?": answer Allow.
    func testNotifyPrompt() {
        let b = springboard.alerts.buttons["Allow"]
        XCTAssertTrue(b.waitForExistence(timeout: 10), "no notification question")
        shoot(shotName + "-question")
        b.tap(); sleep(1)
        shoot(shotName)
    }

    /// Lock and wake the screen (notifications that arrived are listed there), photograph it, tap what is labelled HV_BUTTON
    /// (a notification), and photograph again.
    func testLockTapAny() {
        pressLock(); sleep(2)
        pressLock(); sleep(2)
        shoot(shotName)
        let e = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", button)).firstMatch
        XCTAssertTrue(e.waitForExistence(timeout: 8), "nothing labelled \(button) on screen")
        e.tap(); sleep(3)
        shoot(shotName + "-after")
    }

    /// Tap whatever the home screen process shows with this label (HV_BUTTON): a notification banner or a Link of the activity.
    func testTapAny() {
        let e = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", button)).firstMatch
        XCTAssertTrue(e.waitForExistence(timeout: 10), "nothing labelled \(button) on screen")
        e.tap(); sleep(3)
        shoot(shotName)
    }

    /// Photograph only (the app as it is now).
    func testShoot() { shoot(shotName) }

    /// A finger scrolls the open thread's conversation up (drags it down) a few times; the jump button must appear. Photographed.
    func testScrollUp() {
        let a = app
        for _ in 0..<3 {
            a.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                .press(forDuration: 0.05, thenDragTo: a.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72)))
        }
        sleep(2)
        let jump = a.buttons["jump-to-bottom"]
        XCTAssertTrue(jump.waitForExistence(timeout: 5), "no jump button after scrolling up")
        shoot(shotName)
    }

    /// The jump button must be gone (the conversation is at its newest line). Photographed.
    func testNoJumpButton() {
        sleep(1)
        XCTAssertFalse(app.buttons["jump-to-bottom"].exists, "the jump button shows at the bottom")
        shoot(shotName)
    }

    /// The jump button shows its dot: its value says new messages arrived. Photographed.
    func testJumpDot() {
        let jump = app.buttons["jump-to-bottom"]
        XCTAssertTrue(jump.waitForExistence(timeout: 10), "no jump button")
        var tries = 0
        while (jump.value as? String) != "New messages" && tries < 20 { usleep(500_000); tries += 1 }
        XCTAssertEqual(jump.value as? String, "New messages")
        shoot(shotName)
    }

    /// Drafts: in the thread list, open thread HV_LABEL and type HV_TEXT, go back, open thread HV_LABEL2 (its field must be empty),
    /// go back, open HV_LABEL again (the text must be there). Photographs each step.
    func testDraftAcrossThreads() {
        let env = ProcessInfo.processInfo.environment
        let a = app, first = env["HV_LABEL"] ?? "", second = env["HV_LABEL2"] ?? "", text = env["HV_TEXT"] ?? "draft"
        func open(_ name: String) {
            let row = a.staticTexts.matching(NSPredicate(format: "label == %@", name)).firstMatch   // the row's name
            XCTAssertTrue(row.waitForExistence(timeout: 10), "no row \(name)")
            row.tap(); sleep(2)
        }
        func back() { a.navigationBars.buttons.element(boundBy: 0).tap(); sleep(2) }
        func field() -> XCUIElement { a.descendants(matching: .any).matching(identifier: "message-field").firstMatch }
        func value() -> String { (field().value as? String) ?? "" }
        open(first)
        XCTAssertTrue(field().waitForExistence(timeout: 5))
        field().tap(); field().typeText(text); sleep(1)
        shoot(shotName + "-1-typed-in-first")
        back()
        open(second)
        XCTAssertFalse(value().contains(text), "the other thread's field shows the draft")
        shoot(shotName + "-2-second-empty")
        back()
        open(first)
        XCTAssertEqual(value(), text, "the draft is not back")
        shoot(shotName + "-3-first-again")
    }

    /// The open thread's field holds HV_TEXT (after a restart). Photographed.
    func testFieldHolds() {
        let text = ProcessInfo.processInfo.environment["HV_TEXT"] ?? ""
        let f = app.descendants(matching: .any).matching(identifier: "message-field").firstMatch
        XCTAssertTrue(f.waitForExistence(timeout: 10))
        XCTAssertEqual(f.value as? String, text)
        shoot(shotName)
    }

    /// B3: the debug script shows twenty permission cards in a row; tap Allow on the odd ones and Deny on the even ones,
    /// and require each card to be gone after its tap.
    func testCards() {
        let a = app
        for i in 1...20 {
            let id = i % 2 == 1 ? "card-allow" : "card-deny"
            let b = a.buttons[id]
            XCTAssertTrue(b.waitForExistence(timeout: 40), "card \(i): no \(id)")
            XCTAssertTrue(b.isHittable, "card \(i): \(id) is not hittable")
            if i == 2 || i == 3 { shoot("\(shotName)-card\(i)") }
            b.tap()
            // the app's own log says when the card was answered (the next card can appear too quickly to see the gap)
            let log = ProcessInfo.processInfo.environment["HV_LOG"] ?? ""
            var answered = false
            for _ in 0..<60 {
                if let t = try? String(contentsOfFile: log, encoding: .utf8), t.contains("cardloop \(i): card answered") { answered = true; break }
                usleep(250_000)
            }
            XCTAssertTrue(answered, "card \(i): the tap on \(id) did not answer the card")
            NSLog("HVUITEST card %d tapped %@", i, id)
        }
    }
}
