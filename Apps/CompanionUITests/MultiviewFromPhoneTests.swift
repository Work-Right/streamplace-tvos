import XCTest

/// Controls a real multiview on a paired TV. What the map shows comes back from
/// the TV, so every check here is a round trip.
///
/// Needs the TV app running with four live streams (`-SPMultiview <did,…>`) and
/// this phone already paired with it; skips otherwise. See docs/DEVELOPMENT.md.
@MainActor
final class MultiviewFromPhoneTests: XCTestCase {
    private var app: XCUIApplication!

    private func launch() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-SPTab", "tv", "-SPOpenTVChat", "YES"]
        app.launch()
        let bar = app.buttons.matching(NSPredicate(format: "label CONTAINS 'streams on TV'")).firstMatch
        wait("", failing: false, for: 20) { self.map(1).exists || bar.exists }
        if bar.exists { bar.tap() }
        guard map(1).waitForExistence(timeout: 3) else { throw XCTSkip("No paired TV is showing a multiview") }
        // A known starting point, whatever the last run left behind.
        app.buttons["Same size"].tap()
        try XCTSkipUnless(map(4).waitForExistence(timeout: 5), "The TV's multiview needs four streams")
    }

    private func map(_ n: Int) -> XCUIElement { app.buttons["map-\(n)"] }
    private func chat(_ n: Int) -> XCUIElement { app.buttons["chat-\(n)"] }

    private func wait(_ what: String, failing: Bool = true, for seconds: TimeInterval = 8, line: UInt = #line, _ condition: @escaping () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > end { return failing ? XCTFail(what, line: line) : () }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }

    private func isHeard(_ n: Int) -> Bool { map(n).value as? String == "Playing sound" }

    private func choose(_ item: String, on n: Int) {
        map(n).press(forDuration: 1)
        let button = app.buttons[item]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no \(item) in the menu")
        button.tap()
    }

    private func snapshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testTappingTheMapSwitchesAndMutesTheSound() throws {
        try launch()
        if !isHeard(2) { map(2).tap() }
        wait("stream 2 should be heard") { self.isHeard(2) }
        map(3).tap()
        wait("the sound should move to stream 3") { self.isHeard(3) && !self.isHeard(2) }
        map(3).tap()
        wait("tapping the heard stream should mute it") { !(1...4).contains { self.isHeard($0) } }
        map(1).tap()
        wait("stream 1 should be heard") { self.isHeard(1) }
    }

    func testLayoutBigAndFullScreen() throws {
        try launch()
        app.buttons["Others below"].tap()
        wait("stream 1 should be big") { self.map(1).frame.width > self.map(2).frame.width * 2 && self.map(2).frame.minY >= self.map(1).frame.maxY }
        snapshot("strip-below")
        let second = map(2).label
        choose("Make Big", on: 2)
        wait("the second stream should be big now") { self.map(1).label == second }
        app.buttons["Others above"].tap()
        wait("the others should be above") { self.map(2).frame.maxY <= self.map(1).frame.minY }
        choose("Full Screen", on: 2)
        let back = app.buttons["Back to multiview on TV"]
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        snapshot("full-screen")
        back.tap()
        wait("full screen should end") { !back.exists }
        app.buttons["Show chat on TV"].tap()
        XCTAssertTrue(app.buttons["Hide chat on TV"].waitForExistence(timeout: 8))
        snapshot("tv-chat")
        app.buttons["Hide chat on TV"].tap()
        app.buttons["Same size"].tap()
        wait("all should be the same size") { abs(self.map(1).frame.width - self.map(4).frame.width) < 1 }
    }

    func testSwitchingChatsLeavesTheTVAlone() throws {
        try launch()
        if !isHeard(1) { map(1).tap() }
        wait("stream 1 should be heard") { self.isHeard(1) }
        choose("Open Chat", on: 3)
        wait("chat 3 should open") { self.chat(3).isSelected }
        chat(2).tap()
        wait("chat 2 should open") { self.chat(2).isSelected && !self.chat(3).isSelected }
        XCTAssertTrue(isHeard(1), "choosing a chat must not change the TV")
        for n in [3, 4, 2, 1, 2] {
            // The row of chats scrolls sideways on a phone.
            for _ in 0..<3 where !app.frame.insetBy(dx: 20, dy: 0).contains(CGPoint(x: chat(n).frame.midX, y: chat(n).frame.midY)) {
                let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: chat(n).frame.midY))
                let left = chat(n).frame.midX > app.frame.midX
                start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: left ? -150 : 150, dy: 0)))
            }
            chat(n).tap()
            wait("chat \(n) should open") { self.chat(n).isSelected }
            wait("chat \(n) should open at its newest message") { !self.app.buttons["Jump to latest"].exists }
        }
        app.buttons["Hide TV controls"].tap()
        wait("the map should fold away") { !self.map(1).exists }
        XCTAssertTrue(chat(2).isSelected)
        snapshot("collapsed")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'streams on TV'")).firstMatch.tap()
        XCTAssertTrue(map(1).waitForExistence(timeout: 5))
    }

    func testRemovingAndAddingAStream() throws {
        try launch()
        choose("Remove", on: 4)
        wait("stream 4 should go") { !self.map(4).exists && !self.chat(4).exists }
        let plus = app.buttons["map-plus"]
        XCTAssertTrue(plus.waitForExistence(timeout: 5))
        plus.tap()
        let sheet = app.navigationBars["Add to TV"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        let row = app.collectionViews.cells.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        snapshot("add-sheet")
        row.tap()
        wait("there should be four streams again") { self.map(4).exists && self.chat(4).exists }
    }

    func testLandscape() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        try launch()
        wait("map and chat should be side by side") { self.chat(1).frame.minX >= self.map(2).frame.maxX }
        snapshot("landscape")
    }
}
