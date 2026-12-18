#if DUO_TERMINAL
import GlassActCore
import GlassActWire
import SwiftUI
import UIKit
import XCTest
@testable import DuoDesktop

/// Never removing keys: the line "This Mac also has
/// N other Duo Desktop key(s)" from the Host's count, and the named key line. One test per claim.
@MainActor
final class NewPhoneM2Tests: XCTestCase {
    private func answer(_ other: UInt16?, status: WireTerminalKeyResult.Status = .installed) -> TerminalKeyState {
        var s = TerminalKeyState(WireTerminalKeyResult(requestID: 1, status: status, remoteLoginOn: true,
                                                       tmuxPresent: true, userName: "u", otherDuoKeys: other))
        if s.keyOnMac { s.keyFingerprint = "SHA256:me" }
        return s
    }

    func testLineSingularAndPlural() {
        XCTAssertEqual(TerminalKeyByHost.otherKeysLine(answer(1), currentKey: "SHA256:me"),
                       "This Mac also has 1 other Duo Desktop key")
        XCTAssertEqual(TerminalKeyByHost.otherKeysLine(answer(3), currentKey: "SHA256:me"),
                       "This Mac also has 3 other Duo Desktop keys")
        XCTAssertEqual(TerminalKeyByHost.otherKeysLine(answer(2, status: .alreadyThere), currentKey: "SHA256:me"),
                       "This Mac also has 2 other Duo Desktop keys")
    }

    func testHiddenForZeroAndForAnOlderHost() {
        XCTAssertNil(TerminalKeyByHost.otherKeysLine(answer(0), currentKey: "SHA256:me"))
        XCTAssertNil(TerminalKeyByHost.otherKeysLine(answer(nil), currentKey: "SHA256:me")) // an older Host: no answer
        XCTAssertNil(TerminalKeyByHost.otherKeysLine(TerminalKeyState(answer: .olderHost), currentKey: "SHA256:me"))
        XCTAssertNil(TerminalKeyByHost.otherKeysLine(nil, currentKey: "SHA256:me"))
    }

    func testHiddenWhenTheAnswerIsNotThisKeysInstall() {
        XCTAssertNil(TerminalKeyByHost.otherKeysLine(answer(1), currentKey: "SHA256:another")) // a new key: stale
        XCTAssertNil(TerminalKeyByHost.otherKeysLine(answer(1, status: .refused), currentKey: "SHA256:me"))
        var refusedLater = answer(1); refusedLater.notOnMac = true
        XCTAssertNil(TerminalKeyByHost.otherKeysLine(refusedLater, currentKey: "SHA256:me"))
    }

    func testNeverCallsThemOld() {
        for n: UInt16 in [1, 2, 9] {
            let line = TerminalKeyByHost.otherKeysLine(answer(n), currentKey: "SHA256:me") ?? ""
            XCTAssertFalse(line.lowercased().contains("old"), line)
        }
    }

    func testRecordKeepsTheCountAndOldRecordsDecodeWithout() throws {
        let s = answer(2)
        let back = try JSONDecoder().decode(TerminalKeyState.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.otherDuoKeys, 2)
        // An older record (no field): no count, no line.
        let old = try JSONDecoder().decode(TerminalKeyState.self, from: Data(
            #"{"answer":"installed","remoteLoginOn":true,"tmuxPresent":true,"user":"u","reason":"","keyFingerprint":"SHA256:me"}"#.utf8))
        XCTAssertNil(old.otherDuoKeys)
        XCTAssertNil(TerminalKeyByHost.otherKeysLine(old, currentKey: "SHA256:me"))
    }

    func testThisDevicesLineIsNamedAndAcceptedByTheHostCheck() throws {
        let key = try TerminalKeys.phoneKey()
        let line = key.authorizedKeysLine(comment: TerminalKeys.comment)
        let comment = String(line.split(separator: " ").last ?? "")
        XCTAssertEqual(DuoKeyLabel.parse(comment), .named(DuoKeyLabel.cleanName(PhoneName.shared.name)))
        guard case .success = TerminalKeyLine.check(line) else { return XCTFail("the Host's check refused \(line)") }
    }

    // MARK: "Type a name" 

    func testTheLabelUsesTheTypedName() throws {
        let shared = PhoneName.shared, before = shared.typed
        defer { shared.set(before) }
        shared.set("Test Pocket Phone")
        let line = try TerminalKeys.phoneKey().authorizedKeysLine(comment: TerminalKeys.comment)
        XCTAssertEqual(DuoKeyLabel.parse(String(line.split(separator: " ").last ?? "")), .named("Test Pocket Phone"))
    }

    func testPrefillAndEmptyFallBackToTheDeviceWord() {
        XCTAssertTrue(["iPhone", "iPad"].contains(PhoneName.prefill))
        XCTAssertEqual(PhoneName.prefill, NewPhoneWords.device)
        let p = PhoneName(store: NewPhoneTests.FakeMarker())
        XCTAssertEqual(p.typed, "")
        XCTAssertEqual(p.name, PhoneName.prefill)                   // nothing typed: the prefill
        for blank in ["", "   ", " \t\n "] {
            p.set(blank)
            XCTAssertEqual(p.name, PhoneName.prefill, "blank \(blank.debugDescription)")
        }
        p.set("  Test Phone  ")
        XCTAssertEqual(p.name, "Test Phone")
    }

    func testTheNameStaysOnThisDeviceAndIsNotInTheSettings() {
        let device = NewPhoneTests.FakeMarker()
        let p = PhoneName(store: device)
        p.set("Test Name Kept Here")
        XCTAssertEqual(device.id, "Test Name Kept Here")             // written to the this-device item
        XCTAssertEqual(PhoneName(store: device).name, "Test Name Kept Here") // read back on the same device
        // The settings a backup moves (UserDefaults) do not hold it.
        let all = UserDefaults.standard.dictionaryRepresentation().values.compactMap { $0 as? String }
        XCTAssertFalse(all.contains { $0.contains("Test Name Kept Here") })
        // A restored settings copy without the this-device item: the prefill.
        XCTAssertEqual(PhoneName(store: NewPhoneTests.FakeMarker()).name, PhoneName.prefill)
        // On a device the item is in the Keychain under its own service, written this-device-only like the marker.
        XCTAssertEqual(KeychainMarkerStore(service: PhoneName.keychainService).service,
                       "com.example.duodesktop.this-phone-name")
        XCTAssertNotEqual(PhoneName.keychainService, KeychainMarkerStore().service)
    }

    func testUnicodeSpacesAndLongNamesStillPassTheHostCheck() throws {
        let key = try TerminalKeys.phoneKey()
        for typed in ["Zoë’s Phone 📱", "  two   spaces  ", "名前のテスト", String(repeating: "Ünïcødé ", count: 80)] {
            let name = PhoneName.effective(typed: typed, prefill: "iPhone")
            let line = key.authorizedKeysLine(comment: DuoKeyLabel.comment(deviceName: name))
            guard case .success = TerminalKeyLine.check(line) else { XCTFail("refused for \(typed)"); continue }
            XCTAssertEqual(DuoKeyLabel.parse(String(line.split(separator: " ").last ?? "")),
                           .named(DuoKeyLabel.cleanName(name)))
        }
    }
    // settings stays mounted under the new-phone sheet. A name changed through
    // the sheet's field must show in the mounted settings field too (the review's harness, on the app's own field).
    private func textFields(_ v: UIView) -> [UITextField] {
        (v as? UITextField).map { [$0] } ?? v.subviews.flatMap(textFields)
    }

    func testMountedFieldShowsTheNameChangedByTheOtherField() async throws {
        let store = NewPhoneTests.FakeMarker(); store.id = "Before"
        let p = PhoneName(store: store)
        let host = UIHostingController(rootView: PhoneNameField(phoneName: p).padding())
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(300))
        host.view.layoutIfNeeded()
        XCTAssertEqual(textFields(host.view).count, 1)
        XCTAssertEqual(textFields(host.view).first?.text, "Before")
        let writesBefore = store.writes
        p.set("After")                                  // what the sheet's own PhoneNameField does when typed in
        try await Task.sleep(for: .milliseconds(300))
        host.view.layoutIfNeeded()
        print("NAME-FIX1 model=\(p.name); mounted field=\(textFields(host.view).first?.text ?? "absent")")
        XCTAssertEqual(textFields(host.view).first?.text, "After", "the mounted field shows the name Copy/Add use")
        XCTAssertEqual(p.typed, "After")
        XCTAssertEqual(store.writes, writesBefore + 1, "showing the new name does not write it back again")
        // The other field cleared: the shared name is the prefill, and this field shows it.
        p.set("")
        try await Task.sleep(for: .milliseconds(300))
        host.view.layoutIfNeeded()
        XCTAssertEqual(textFields(host.view).first?.text, PhoneName.prefill)
        XCTAssertEqual(p.typed, "", "showing the prefill does not store it as a typed name")
    }
}
#endif
