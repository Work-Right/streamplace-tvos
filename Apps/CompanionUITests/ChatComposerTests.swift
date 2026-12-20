import XCTest

/// Sending chat messages with a pretend account: nothing is posted, and no
/// network or TV is needed.
@MainActor
final class ChatComposerTests: XCTestCase {
    private var app: XCUIApplication!

    private func launch(_ results: String) -> XCUIElement {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-place.stream.nodeURL", "http://127.0.0.1:9", "-SPOpenChat", "did:key:uitest", "-SPFakeChat", results]
        app.launch()
        let field = app.descendants(matching: .any)["messageText"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        return field
    }

    private func text(_ field: XCUIElement) -> String {
        let value = field.value as? String ?? ""
        return value == "Send a message" ? "" : value
    }

    /// Rows with this text. A row and the text inside it both match, at the same height.
    private func posted(_ text: String) -> Int {
        let found = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).allElementsBoundByIndex
        return Set(found.map { Int($0.frame.minY) }).count
    }

    private func wait(_ what: String, line: UInt = #line, _ condition: @escaping () -> Bool) {
        let end = Date().addingTimeInterval(8)
        while !condition() {
            if Date() > end { print(app.debugDescription); return XCTFail(what, line: line) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }

    /// The last word is one the keyboard corrects as Send is tapped.
    func testSentTextLeavesTheBoxAtOnceAndStaysGone() {
        let field = launch("ok")
        field.typeText("hello from teh")
        app.buttons["sendMessage"].tap()
        wait("the box should empty right away") { self.text(field).isEmpty }
        field.typeText("next")
        wait("the message should appear") { self.posted("hello from") == 1 }
        XCTAssertEqual(text(field).lowercased(), "next", "only what was typed since should be left")
    }

    func testReturnSendsOnce() {
        let field = launch("ok")
        field.typeText("with return\n")
        wait("the message should appear; the box has \(text(field).debugDescription)") { self.posted("with return") == 1 }
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        XCTAssertEqual(posted("with return"), 1)
        XCTAssertEqual(text(field), "")
    }

    func testAFailedMessageComesBackAndCanBeSentAgain() {
        let field = launch("fail,ok")
        field.typeText("try me")
        app.buttons["sendMessage"].tap()
        wait("the box should empty") { self.text(field).isEmpty }
        wait("the words should come back") { self.text(field).lowercased() == "try me" }
        app.buttons["sendMessage"].tap()
        wait("the message should appear") { self.posted("try me") == 1 && self.text(field).isEmpty }
    }
}
