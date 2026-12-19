import XCTest

/// The multiview's Siri Remote rules: what moves the highlight, what changes
/// the sound, and where Back goes. The streams are made up and the server
/// can't be reached, so every tile is offline; the rules are the same.
@MainActor
final class MultiviewRemoteTests: XCTestCase {
    private let remote = XCUIRemote.shared
    private var app: XCUIApplication!

    private func launch(count: Int, layout: String = "grid", extra: [String] = []) {
        continueAfterFailure = false
        app = XCUIApplication()
        let dids = (1...count).map { "did:key:uitest\($0)" }.joined(separator: ",")
        app.launchArguments = ["-place.stream.nodeURL", "http://127.0.0.1:9", "-SPMultiview", dids, "-SPMultiviewLayout", layout] + extra
        app.launch()
        XCTAssertTrue(tile(1).waitForExistence(timeout: 20))
        assertFocused(1)
    }

    private func tile(_ n: Int) -> XCUIElement { app.buttons["tile-\(n)"] }
    private var plus: XCUIElement { app.buttons["tile-plus"] }

    private func wait(_ what: String, timeout: TimeInterval = 5, line: UInt = #line, _ condition: @escaping () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { return XCTFail(what, line: line) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }

    private func assertFocused(_ n: Int, line: UInt = #line) {
        wait("tile \(n) should be highlighted", line: line) { self.tile(n).exists && self.tile(n).hasFocus }
    }

    private func assertAudible(_ n: Int?, count: Int, line: UInt = #line) {
        wait("audible should be \(n.map(String.init) ?? "none")", line: line) {
            (1...count).allSatisfy { i in
                !self.tile(i).exists || (self.tile(i).value as? String == "Playing sound") == (i == n)
            }
        }
    }

    /// tvOS doesn't expose hold-menu titles to tests, so items go by position.
    private enum MenuItem { case fullScreen, makeBig, remove }

    private func menu(_ item: MenuItem, line: UInt = #line) {
        remote.press(.select, forDuration: 1.5)
        let cells = app.collectionViews.cells
        XCTAssertTrue(cells.firstMatch.waitForExistence(timeout: 5), "no hold menu", line: line)
        let index = switch item {
        case .fullScreen: 0
        case .makeBig: 1
        case .remove: cells.count - 1
        }
        let cell = cells.element(boundBy: index)
        for _ in 0..<8 where !cell.hasFocus { remote.press(.down) }
        XCTAssertTrue(cell.hasFocus, "couldn't reach \(item)", line: line)
        remote.press(.select)
    }

    private func isWide(_ n: Int) -> Bool { tile(n).frame.width > app.windows.firstMatch.frame.width * 0.9 }

    func testMovingKeepsTheSoundAndClickingSwitchesIt() {
        launch(count: 4)
        assertAudible(1, count: 4)
        remote.press(.right)
        assertFocused(2)
        assertAudible(1, count: 4)
        remote.press(.select)
        assertAudible(2, count: 4)
        remote.press(.select)
        assertAudible(nil, count: 4)
        remote.press(.playPause)
        assertAudible(2, count: 4)
    }

    func testFullScreenAndBackTwice() {
        launch(count: 3)
        remote.press(.right)
        assertFocused(2)
        menu(.fullScreen)
        wait("tile 2 fills the screen") { self.isWide(2) }
        assertAudible(2, count: 3)
        remote.press(.left) // nothing else can take the highlight
        remote.press(.menu)
        wait("back to the tiles") { self.tile(2).exists && !self.isWide(2) }
        assertFocused(2)
        assertAudible(2, count: 3)
        remote.press(.menu)
        let watch = app.buttons["Watch Multiview (3)"]
        XCTAssertTrue(watch.waitForExistence(timeout: 5), "the lineup should be kept")
        wait("the multiview is closed") { !self.tile(1).exists }
    }

    func testMakeBigSwaps() {
        launch(count: 4, layout: "stripBelow")
        remote.press(.down)
        wait("in the strip") { !self.tile(1).hasFocus }
        let picked = (2...4).first { tile($0).hasFocus }!
        menu(.makeBig)
        wait("tile \(picked) is the big one") { self.tile(picked).frame.width > self.tile(1).frame.width * 2 }
        assertFocused(picked)
        assertAudible(1, count: 4)
    }

    func testRemovingMovesTheHighlightAndEndsAtOneStream() {
        launch(count: 3)
        remote.press(.right)
        assertFocused(2)
        menu(.remove)
        wait("tile 2 is gone") { !self.tile(2).exists }
        assertFocused(3)
        menu(.remove)
        wait("one stream uses the normal player") { !self.tile(1).exists && !self.tile(3).exists }
        remote.press(.menu)
        XCTAssertTrue(app.staticTexts["Streamplace"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["1 stream in multiview"].exists)
    }

    func testPlusComesBackAfterHiding() {
        launch(count: 3)
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        remote.press(.down)
        assertFocused(3)
        remote.press(.right)
        wait("plus is highlighted") { self.plus.hasFocus }
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Add a Stream"].waitForExistence(timeout: 5))
        remote.press(.menu)
        wait("picker closed") { !self.app.staticTexts["Add a Stream"].exists }
        XCTAssertTrue(tile(1).exists)
    }
}
