import XCTest
import UIKit

/// Pictures: the session route. After only the this-device items were wiped
/// (a run script prepares that state, the test "Mac" being Glass Act's test host plus this Mac's
/// own Remote Login on port 22):
///   1. the new-phone sheet at launch: Add Key on Test Mac's row, wait until the row says the key was added; picture;
///   2. close it, open the Screen Sharing session to Test Mac (`--connect`); picture;
///   3. switch to Terminal with the session's own views control (the switch, or its menu form when narrow) and wait
///      until Terminal has no status line left (signed in); picture.
/// Pictures are raw (they show the account's prompt); the script covers names before they are kept.
/// Run: TEST_RUNNER_DUO_NP_UI=1 TEST_RUNNER_DUO_NP_OUT=<prefix> xcodebuild test-without-building …
///      -only-testing:DuoDesktopUITests/NewPhoneSessionRouteUITests
@MainActor
final class NewPhoneSessionRouteUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        guard ProcessInfo.processInfo.environment["DUO_NP_UI"] != nil else { throw XCTSkip("DUO_NP_UI not set") }
        XCUIDevice.shared.orientation = .portrait
    }

    private func save(_ name: String) throws {
        guard let prefix = ProcessInfo.processInfo.environment["DUO_NP_OUT"] else { return }
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(prefix)-\(name)"))
    }

    private func waitUntil(_ timeout: TimeInterval, _ ok: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if ok() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return ok()
    }

    func testAddKeyThenSessionThenTerminal() throws {
        app.launchArguments = ["--no-app-lock"]
        app.launch()
        let add = app.buttons["newPhoneAddKey"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 15), "the new-phone sheet's Add Key\n\(app.debugDescription)")
        add.tap()
        let row = app.staticTexts["newPhoneRowState"].firstMatch
        XCTAssertTrue(waitUntil(30) { row.label.localizedCaseInsensitiveContains("added") }, "row: \(row.label)")
        sleep(1)
        try save("e1-sheet-add-key-done.png")
        print("NP-UI sheet row after Add Key: \(row.label)")
        app.buttons["newPhoneClose"].tap()
        app.terminate()

        app.launchArguments = ["--no-app-lock", "--connect", "Test Mac"]
        app.launch()
        let sw = app.buttons["sessionView.terminal"], menu = app.buttons["viewMenu"]
        XCTAssertTrue(waitUntil(30) { sw.exists || menu.exists }, "the session's views control\n\(app.debugDescription)")
        sleep(3)
        try save("e2-session.png")
        if sw.exists { sw.tap() } else {
            menu.tap()
            let item = app.buttons["Terminal"].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5), "menu item Terminal")
            item.tap()
        }
        let term = app.descendants(matching: .any)["terminal"]
        XCTAssertTrue(term.waitForExistence(timeout: 20), "the Terminal screen")
        let status = app.staticTexts["terminalStatus"]
        // Signed in = the status line has gone and stays gone.
        XCTAssertTrue(waitUntil(30) { !status.exists }, "Terminal status: \(status.exists ? status.label : "")")
        sleep(4)
        XCTAssertFalse(status.exists, "Terminal status came back: \(status.exists ? status.label : "")")
        try save("e3-session-to-terminal-signed-in.png")
        // The top bar names the view now shown (its menu form has no readable value on this iPhone).
        XCTAssertTrue(app.staticTexts["Terminal"].exists, "the top bar says Terminal")
        print("NP-UI session → Terminal: signed in, control is \(sw.exists ? "switch" : "menu \(String(describing: menu.value))")")
    }
}
