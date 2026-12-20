import XCTest

/// Builds a multiview from what's live right now, the way a viewer would:
/// hold menus in Browse, then the "+" tile. Needs the network and at least four
/// live streams; skips without them.
@MainActor
final class MultiviewLiveTests: XCTestCase {
    private let remote = XCUIRemote.shared
    private var app: XCUIApplication!

    private func wait(_ what: String, timeout: TimeInterval = 8, line: UInt = #line, _ condition: @escaping () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { return XCTFail(what, line: line) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }

    private func press(_ button: XCUIRemote.Button, until what: String, line: UInt = #line, _ condition: () -> Bool) {
        for _ in 0..<8 where !condition() {
            remote.press(button)
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        }
        XCTAssertTrue(condition(), what, line: line)
    }

    /// Opens the highlighted card's hold menu and takes its only item.
    private func addToMultiview(line: UInt = #line) {
        remote.press(.select, forDuration: 1.5)
        let item = app.collectionViews.cells.firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no hold menu", line: line)
        wait("menu item highlighted", line: line) { item.hasFocus }
        remote.press(.select)
        wait("menu closed", line: line) { !item.exists }
    }

    private func snapshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testBuildingAMultiviewFromBrowse() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-place.stream.nodeURL", "https://stream.place"]
        app.launch()
        let watching = app.buttons.matching(NSPredicate(format: "label CONTAINS 'watching'"))
        guard watching.element(boundBy: 2).waitForExistence(timeout: 20) else { throw XCTSkip("Fewer than four streams are live") }
        let featured = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Featured:'")).firstMatch

        press(.down, until: "featured card highlighted") { featured.hasFocus }
        addToMultiview()
        // A menu, not a button, so look it up by its words.
        let one = app.descendants(matching: .any).matching(NSPredicate(format: "label == '1 stream in multiview'")).firstMatch
        XCTAssertTrue(one.waitForExistence(timeout: 5))
        remote.press(.down)
        wait("a card in the grid is highlighted") { !featured.hasFocus }
        addToMultiview()
        let watch2 = app.buttons["Watch Multiview (2)"]
        XCTAssertTrue(watch2.waitForExistence(timeout: 5))

        press(.up, until: "top row highlighted") { !featured.hasFocus && watch2.isHittable && watch2.frame.minY > 0 }
        press(.up, until: "header highlighted") { app.buttons["Settings"].hasFocus || watch2.hasFocus || app.buttons.matching(NSPredicate(format: "label CONTAINS 'Pair' OR label CONTAINS 'connected'")).firstMatch.hasFocus }
        press(.left, until: "Watch Multiview highlighted") { watch2.hasFocus }
        remote.press(.select)
        let first = app.buttons["tile-1"], third = app.buttons["tile-3"], plus = app.buttons["tile-plus"]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        wait("the first stream is heard") { first.value as? String == "Playing sound" }

        press(.down, until: "plus highlighted") { plus.hasFocus }
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Add a Stream"].waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        snapshot("picker")
        remote.press(.select)
        XCTAssertTrue(third.waitForExistence(timeout: 8), "the picked stream should join")
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        snapshot("three")

        // Back keeps the multiview; so does watching something on its own.
        remote.press(.menu)
        let watch3 = app.buttons["Watch Multiview (3)"]
        XCTAssertTrue(watch3.waitForExistence(timeout: 8))
        press(.down, until: "featured card highlighted") { featured.hasFocus }
        remote.press(.select)
        wait("the normal player opens") { !featured.exists || !featured.isHittable }
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        snapshot("single")
        for _ in 0..<3 where !featured.isHittable {
            remote.press(.menu) // the first one may only hide the player's controls
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        }
        XCTAssertTrue(watch3.waitForExistence(timeout: 5), "watching one stream must keep the multiview")
    }
}
