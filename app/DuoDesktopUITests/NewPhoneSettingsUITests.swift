import XCTest
import UIKit

/// Pictures: the Mac's settings page after only the this-device items were
/// wiped (a run script prepares that state). Native scrolling, no below-the-fold guess:
///   1. close the new-phone sheet, open "Test Mac"'s settings, swipe until the Terminal key section shows;
///   2. its state line is not "Key installed on this Mac"; picture of that section only (cropped: the page above shows
///      the SSH account and the section below shows the key line, neither may be kept);
///   3. "Add This iPhone's Key to Your Macs…" reopens the new-phone sheet; picture.
/// Run: TEST_RUNNER_DUO_NP_UI=1 TEST_RUNNER_DUO_NP_OUT=<prefix> xcodebuild test-without-building …
///      -only-testing:DuoDesktopUITests/NewPhoneSettingsUITests
@MainActor
final class NewPhoneSettingsUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        guard ProcessInfo.processInfo.environment["DUO_NP_UI"] != nil else { throw XCTSkip("DUO_NP_UI not set") }
        app.launchArguments = ["--no-app-lock", "--force-open-layout"]
        app.launch()
    }

    private func save(_ name: String, from top: CGFloat? = nil, to bottom: CGFloat? = nil, x: CGFloat = 0, width: CGFloat? = nil) throws {
        guard let prefix = ProcessInfo.processInfo.environment["DUO_NP_OUT"] else { return }
        let image = XCUIScreen.main.screenshot().image
        var data = image.pngData()!
        if let top, let bottom, let cg = image.cgImage {
            let s = image.scale
            let r = CGRect(x: x * s, y: max(0, top) * s, width: width.map { $0 * s } ?? CGFloat(cg.width), height: (bottom - max(0, top)) * s)
            data = UIImage(cgImage: cg.cropping(to: r)!).pngData()!
        }
        try data.write(to: URL(fileURLWithPath: "\(prefix)-\(name)"))
    }

    func testSettingsPageAfterWipe() throws {
        let close = app.buttons["newPhoneClose"]
        XCTAssertTrue(close.waitForExistence(timeout: 15), "the new-phone sheet at launch\n\(app.debugDescription)")
        close.tap()
        let info = app.buttons["macSettings.Test Mac"]
        XCTAssertTrue(info.waitForExistence(timeout: 10), "the row's (i)")
        info.tap()
        XCTAssertTrue(app.navigationBars["Test Mac"].waitForExistence(timeout: 5), "its settings page")
        let reopen = app.buttons["settingsNewPhoneSheet"]
        // Drag inside the app's own window: on an iPad the app is a phone-sized window, and a swipe on the whole app can
        // land outside it.
        let win = app.windows.firstMatch
        func drag(_ from: CGFloat, _ to: CGFloat) {
            win.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
                .press(forDuration: 0.05, thenDragTo: win.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)))
        }
        var n = 0
        while !(reopen.exists && reopen.isHittable) && n < 12 { drag(0.75, 0.4); n += 1 }
        XCTAssertTrue(reopen.isHittable, "the reopen button after \(n) swipes")
        let state = app.staticTexts["settingsTerminalKeyState"]
        XCTAssertTrue(state.exists, "the key state line")
        XCTAssertFalse(state.label.contains("installed"), "no false installed line: \(state.label)")
        // While swiping the state line can sit under the top bar; one small swipe down if so.
        if state.frame.minY < 120 { drag(0.4, 0.55) }
        sleep(1)
        let addKey = app.buttons["settingsTerminalAddKey"]
        try save("d1-settings-key-section.png", from: state.frame.minY - 50, to: reopen.frame.maxY + 12,
                 x: win.frame.minX, width: win.frame.width)
        print("NP-UI state line: \(state.label) | add: \(addKey.label) | reopen: \(reopen.label)")
        reopen.tap()
        let sheetClose = app.buttons["newPhoneClose"]
        XCTAssertTrue(sheetClose.waitForExistence(timeout: 5), "the sheet reopened from Settings")
        sleep(1)
        try save("d2-sheet-reopened-from-settings.png")
        print("NP-UI sheet row: \(app.staticTexts["newPhoneRowState"].firstMatch.label)")
    }
}
