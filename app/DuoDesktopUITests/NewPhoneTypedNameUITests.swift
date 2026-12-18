import XCTest
import UIKit

/// Typing the name on the keyboard and pressing one Add Key. After only the
/// this-device items were wiped (a run script prepares that state: the Glass Act test host,
/// the account's real authorized_keys saved, seeded and restored), the way a person does it:
///   1. tap "Name on Your Macs", delete the prefill and type the name key by key on the on-screen keyboard, then the
///      keyboard's Return (Done) key; picture with the keyboard up and the name typed;
///   2. press the single Add Key on Test Mac's row (not Add to All); wait until the row says the key was added; picture;
///   3. (the script checks the file: seeded lines byte for byte, one new line whose label decodes to the name)
///   4. relaunch on the Mac's settings at the Terminal key section: the field shows the typed name; picture.
/// Pictures are raw; the script covers names before they are kept.
/// Run: TEST_RUNNER_DUO_NP_UI=1 TEST_RUNNER_DUO_NP_OUT=<prefix> TEST_RUNNER_DUO_NP_NAME=<name> xcodebuild
///      test-without-building … -only-testing:DuoDesktopUITests/NewPhoneTypedNameUITests
@MainActor
final class NewPhoneTypedNameUITests: XCTestCase {
    private let app = XCUIApplication()
    private var typed = ""

    override func setUp() async throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        guard env["DUO_NP_UI"] != nil, let n = env["DUO_NP_NAME"], !n.isEmpty else {
            throw XCTSkip("DUO_NP_UI or DUO_NP_NAME not set")
        }
        typed = n
        XCUIDevice.shared.orientation = .portrait
    }

    private func save(_ file: String) throws {
        guard let prefix = ProcessInfo.processInfo.environment["DUO_NP_OUT"] else { return }
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(prefix)-\(file)"))
    }

    private func waitUntil(_ timeout: TimeInterval, _ ok: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if ok() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return ok()
    }

    /// One key of the on-screen keyboard, by its label (the keyboard's own keys only).
    private func key(_ label: String) -> XCUIElement { app.keyboards.firstMatch.keys[label] }

    /// Types one character by tapping its key; for a capital the keyboard's shift key first when needed.
    private func tapKey(for c: Character) {
        let label = c == " " ? "space" : String(c)
        if !key(label).exists, c.isLetter, c.isUppercase {
            let shift = app.keyboards.firstMatch.buttons["shift"].exists
                ? app.keyboards.firstMatch.buttons["shift"] : key("shift")
            XCTAssertTrue(shift.exists, "the keyboard's shift key\n\(app.keyboards.firstMatch.debugDescription)")
            shift.tap()
        }
        XCTAssertTrue(key(label).waitForExistence(timeout: 3),
                      "the on-screen key \"\(label)\"\n\(app.keyboards.firstMatch.debugDescription)")
        key(label).tap()
    }

    private func fieldText(_ f: XCUIElement) -> String { (f.value as? String) ?? "" }

    func testTypeTheNameThenOneAddKeyThenSettings() throws {
        app.launchArguments = ["--no-app-lock"]
        app.launch()
        let field = app.textFields["phoneNameField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "the sheet's name field\n\(app.debugDescription)")
        let prefill = fieldText(field)
        print("NP-UI prefill in the field: \(prefill)")

        // 1. Tap the field; the on-screen keyboard must come up (hardware keyboard not connected).
        field.tap()
        let kb = app.keyboards.firstMatch
        XCTAssertTrue(kb.waitForExistence(timeout: 5), "the on-screen keyboard did not show")
        // Delete the prefill with the keyboard's delete key. A person taps after the word to put the cursor at its
        // end, so tap the field's right edge (the text is right-aligned), then delete.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        let delete = key("delete")
        XCTAssertTrue(delete.waitForExistence(timeout: 3), "the delete key\n\(kb.debugDescription)")
        for _ in 0..<(prefill.count + 2) { delete.tap() }
        // Empty now; an empty field reports its placeholder (the prefill word) as its value.
        XCTAssertTrue(waitUntil(3) { let t = fieldText(field); return t.isEmpty || t == prefill },
                      "field after deleting: \(fieldText(field))")
        for c in typed { tapKey(for: c) }
        XCTAssertTrue(waitUntil(3) { fieldText(field) == typed }, "field after typing: \(fieldText(field))")
        sleep(1)
        try save("c1-keyboard-name-typed.png")
        print("NP-UI typed on the on-screen keyboard: \(fieldText(field)) (keyboard shown: \(kb.exists))")
        // The Return key (shown as Done for this field).
        let ret = ["done", "Done", "return", "Return"].map { kb.buttons[$0] }.first { $0.exists }
            ?? ["done", "Done", "return", "Return"].map { key($0) }.first { $0.exists }
        XCTAssertNotNil(ret, "the keyboard's Return key\n\(kb.debugDescription)")
        ret?.tap()
        XCTAssertTrue(waitUntil(5) { !app.keyboards.firstMatch.exists }, "the keyboard stayed up after Return")
        XCTAssertEqual(fieldText(field), typed, "the field after Return")

        // 2. The single Add Key on Test Mac's row.
        let add = app.buttons["newPhoneAddKey"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), "Test Mac's Add Key\n\(app.debugDescription)")
        add.tap()
        let row = app.staticTexts["newPhoneRowState"].firstMatch
        XCTAssertTrue(waitUntil(30) { row.label.localizedCaseInsensitiveContains("added") }, "row: \(row.label)")
        sleep(1)
        try save("c2-add-key-added.png")
        print("NP-UI sheet row after Add Key: \(row.label)")
        app.buttons["newPhoneClose"].tap()
        app.terminate()

        // 4. The Mac's settings, at its Terminal key section: the field shows the typed name.
        app.launchArguments = ["--no-app-lock", "--mac-settings", "Test Mac", "--settings-at-terminal-key"]
        app.launch()
        let sfield = app.textFields["phoneNameField"].firstMatch
        XCTAssertTrue(sfield.waitForExistence(timeout: 15), "the settings' name field\n\(app.debugDescription)")
        XCTAssertTrue(waitUntil(5) { fieldText(sfield) == typed }, "settings field: \(fieldText(sfield))")
        sleep(2)
        try save("c3-settings-name.png")
        print("NP-UI settings field shows: \(fieldText(sfield))")
    }

    /// no relaunch. Open the Mac's
    /// settings, open the new-phone sheet from there, type the name on the on-screen keyboard, close the sheet: the
    /// settings field underneath, never remounted, shows the name. Then the single Copy in settings (the script reads
    /// the simulator's pasteboard) and, in the sheet reopened, the single Add Key on Test Mac's row (the script checks
    /// the file). Pictures e1-e3.
    func testSettingsStillOpenShowsTheNameTypedInTheSheet() throws {
        guard ProcessInfo.processInfo.environment["DUO_NP_MOUNTED"] != nil else { throw XCTSkip("DUO_NP_MOUNTED not set") }
        app.launchArguments = ["--no-app-lock", "--mac-settings", "Test Mac", "--settings-at-terminal-key"]
        app.launch()
        // After the wipe the new-phone sheet comes up on its own; close it to start from the settings.
        let close = app.buttons["newPhoneClose"].firstMatch
        if close.waitForExistence(timeout: 8) { close.tap() }
        let reopen = app.buttons["settingsNewPhoneSheet"].firstMatch
        XCTAssertTrue(reopen.waitForExistence(timeout: 15), "settings' reopen button\n\(app.debugDescription)")
        let sfield = app.textFields["phoneNameField"].firstMatch
        XCTAssertTrue(sfield.waitForExistence(timeout: 5), "the settings' name field")
        let before = fieldText(sfield)
        print("NP-MOUNTED settings field before: \(before)")
        XCTAssertNotEqual(before, typed)

        // The sheet, from the settings (which stay mounted underneath).
        reopen.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 8), "the sheet did not open")
        // Two fields now exist (the settings' one stays mounted underneath); the sheet's is the one a finger reaches.
        XCTAssertTrue(app.textFields["phoneNameField"].firstMatch.waitForExistence(timeout: 5), "the sheet's name field")
        sleep(1)
        let all = app.textFields.matching(identifier: "phoneNameField").allElementsBoundByIndex
        print("NP-MOUNTED name fields mounted with the sheet open: \(all.count)")
        let field = all.last { $0.isHittable } ?? all.last!
        field.tap()
        let kb = app.keyboards.firstMatch
        XCTAssertTrue(kb.waitForExistence(timeout: 5), "the on-screen keyboard did not show")
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        let delete = key("delete")
        XCTAssertTrue(delete.waitForExistence(timeout: 3), "the delete key\n\(kb.debugDescription)")
        for _ in 0..<(fieldText(field).count + 2) { delete.tap() }
        for c in typed { tapKey(for: c) }
        XCTAssertTrue(waitUntil(3) { fieldText(field) == typed }, "sheet field after typing: \(fieldText(field))")
        sleep(1)
        try save("e1-sheet-name-typed.png")
        print("NP-MOUNTED typed in the sheet on the on-screen keyboard: \(fieldText(field))")
        let ret = ["done", "Done", "return", "Return"].map { kb.buttons[$0] }.first { $0.exists }
            ?? ["done", "Done", "return", "Return"].map { key($0) }.first { $0.exists }
        XCTAssertNotNil(ret, "the keyboard's Return key\n\(kb.debugDescription)")
        ret?.tap()
        XCTAssertTrue(waitUntil(5) { !app.keyboards.firstMatch.exists }, "the keyboard stayed up after Return")
        close.tap()
        XCTAssertTrue(waitUntil(5) { !close.exists }, "the sheet stayed open")

        // The settings, not relaunched: the field shows the name typed in the sheet.
        XCTAssertTrue(waitUntil(5) { fieldText(sfield) == typed }, "settings field after the sheet: \(fieldText(sfield))")
        sleep(1)
        try save("e2-settings-shows-name.png")
        print("NP-MOUNTED settings field after closing the sheet (no relaunch): \(fieldText(sfield))")

        // The single Copy in the settings.
        let copy = app.buttons["Copy This Phone's Key"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "Copy This Phone's Key")
        copy.tap()
        print("NP-MOUNTED pressed Copy This Phone's Key")
        sleep(1)

        // The sheet again: it shows the same name; one Add Key on Test Mac's row.
        reopen.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 8), "the sheet did not reopen")
        XCTAssertTrue(waitUntil(5) { fieldText(app.textFields["phoneNameField"].firstMatch) == typed }, "sheet field reopened")
        let add = app.buttons["newPhoneAddKey"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), "Test Mac's Add Key\n\(app.debugDescription)")
        add.tap()
        let row = app.staticTexts["newPhoneRowState"].firstMatch
        XCTAssertTrue(waitUntil(30) { row.label.localizedCaseInsensitiveContains("added") }, "row: \(row.label)")
        sleep(1)
        try save("e3-add-key-added.png")
        print("NP-MOUNTED sheet row after one Add Key: \(row.label)")
        close.tap()
        XCTAssertTrue(waitUntil(5) { fieldText(sfield) == typed }, "settings field at the end: \(fieldText(sfield))")
    }
}
