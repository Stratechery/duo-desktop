import XCTest
import JetKVMProtocol
@testable import TinyPilotProtocol

/// Message shapes as TinyPilot's own parsers read them (app/request_parsers/keystroke.py, mouse_event.py).
final class TinyPilotProtocolTests: XCTestCase {
    private func json(_ m: TinyPilotWire.Message) -> (String, [String: Any]?) {
        let f = m.frame
        XCTAssertTrue(f.hasPrefix("42["))
        let a = try! JSONSerialization.jsonObject(with: Data(f.dropFirst(2).utf8)) as! [Any]
        return (a[0] as! String, a.count > 1 ? a[1] as? [String: Any] : nil)
    }

    func testPlainKey() {
        let t = TinyPilotTranslator()
        let out = t.keyboard(modifiers: [], keys: [0x04])
        XCTAssertEqual(out, [.keystroke(code: "KeyA", modifiers: [])])
        let (name, p) = json(out[0])
        XCTAssertEqual(name, "keystroke"); XCTAssertEqual(p?["code"] as? String, "KeyA")
        for k in ["ctrlLeft", "ctrlRight", "shiftLeft", "shiftRight", "altLeft", "altRight", "metaLeft", "metaRight"] {
            XCTAssertEqual(p?[k] as? Bool, false, k) // booleans, as _parse_modifier_key requires
        }
        XCTAssertEqual(t.keyboard(modifiers: [], keys: []), []) // key up: the device already released it
    }

    /// Shifted capital as the shared adapter sends it: Shift alone first, then the key with Shift, then up.
    func testShiftedKey() {
        let t = TinyPilotTranslator()
        XCTAssertEqual(t.keyboard(modifiers: [.leftShift], keys: []), [.keystroke(code: "ShiftLeft", modifiers: [.leftShift])])
        let out = t.keyboard(modifiers: [.leftShift], keys: [0x04])
        XCTAssertEqual(out, [.keystroke(code: "KeyA", modifiers: [.leftShift])])
        XCTAssertEqual(json(out[0]).1?["shiftLeft"] as? Bool, true)
        XCTAssertEqual(t.keyboard(modifiers: [.leftShift], keys: []), [])
        XCTAssertEqual(t.keyboard(modifiers: [], keys: []), [.keyRelease])
        XCTAssertEqual(json(.keyRelease).0, "keyRelease")
        XCTAssertEqual(TinyPilotWire.Message.keyRelease.frame, "42[\"keyRelease\"]")
    }

    func testControlAndCommandCombinations() {
        let t = TinyPilotTranslator()
        _ = t.keyboard(modifiers: [.leftControl], keys: [])
        XCTAssertEqual(t.keyboard(modifiers: [.leftControl], keys: [0x06]), [.keystroke(code: "KeyC", modifiers: [.leftControl])])
        _ = t.keyboard(modifiers: [], keys: [])
        _ = t.keyboard(modifiers: [.leftCommand], keys: [])
        let out = t.keyboard(modifiers: [.leftCommand, .leftShift], keys: [0x14])
        XCTAssertEqual(out, [.keystroke(code: "KeyQ", modifiers: [.leftCommand, .leftShift])])
        let p = json(out[0]).1
        XCTAssertEqual(p?["metaLeft"] as? Bool, true); XCTAssertEqual(p?["shiftLeft"] as? Bool, true)
        XCTAssertEqual(p?["ctrlLeft"] as? Bool, false)
        // Right-hand modifiers keep their own side.
        let r = TinyPilotTranslator()
        XCTAssertEqual(r.keyboard(modifiers: [.rightOption], keys: []), [.keystroke(code: "AltRight", modifiers: [.rightOption])])
    }

    func testFunctionArrowAndNamedKeys() {
        XCTAssertEqual(TinyPilotWire.code[0x3A], "F1"); XCTAssertEqual(TinyPilotWire.code[0x45], "F12")
        XCTAssertEqual(TinyPilotWire.code[0x68], "F13"); XCTAssertEqual(TinyPilotWire.code[0x72], "F23"); XCTAssertNil(TinyPilotWire.code[0x73])
        XCTAssertEqual(TinyPilotWire.code[0x4F], "ArrowRight"); XCTAssertEqual(TinyPilotWire.code[0x50], "ArrowLeft")
        XCTAssertEqual(TinyPilotWire.code[0x51], "ArrowDown"); XCTAssertEqual(TinyPilotWire.code[0x52], "ArrowUp")
        XCTAssertEqual(TinyPilotWire.code[0x1E], "Digit1"); XCTAssertEqual(TinyPilotWire.code[0x27], "Digit0")
        XCTAssertEqual(TinyPilotWire.code[0x28], "Enter"); XCTAssertEqual(TinyPilotWire.code[0x2A], "Backspace")
        XCTAssertEqual(TinyPilotWire.code[0x35], "Backquote")
        let t = TinyPilotTranslator()
        XCTAssertEqual(t.keyboard(modifiers: [], keys: [0x3B]), [.keystroke(code: "F2", modifiers: [])])
        // Two keys held: only the new one is pressed.
        XCTAssertEqual(t.keyboard(modifiers: [], keys: [0x3B, 0x52]), [.keystroke(code: "ArrowUp", modifiers: [])])
    }

    func testPointerMoveClickDrag() {
        let t = TinyPilotTranslator(); t.screen = (1000, 500)
        XCTAssertEqual(t.pointer(dx: 100, dy: -50, buttons: nil), .mouse(buttons: 0, x: 0.6, y: 0.4, wheelY: 0, wheelX: 0))
        XCTAssertEqual(t.pointer(dx: 0, dy: 0, buttons: [.primary]), .mouse(buttons: 1, x: 0.6, y: 0.4, wheelY: 0, wheelX: 0))
        // Drag: the button stays down while moving.
        guard case let .mouse(b, x, _, _, _) = t.pointer(dx: 100, dy: 0, buttons: nil) else { return XCTFail() }
        XCTAssertEqual(b, 1); XCTAssertEqual(x, 0.7, accuracy: 1e-9)
        XCTAssertEqual(t.pointer(dx: 0, dy: 0, buttons: []).frame.contains("\"buttons\":0"), true)
        XCTAssertEqual(t.pointer(dx: 0, dy: 0, buttons: [.secondary]).frame.contains("\"buttons\":2"), true)
        // Clamped to 0…1 (the parser refuses anything outside).
        _ = t.pointer(dx: 99_999, dy: -99_999, buttons: nil)
        XCTAssertEqual(t.x, 1); XCTAssertEqual(t.y, 0)
        let p = json(t.pointer(dx: 0, dy: 0, buttons: nil)).1!
        XCTAssertEqual(Set(p.keys), ["buttons", "relativeX", "relativeY", "verticalWheelDelta", "horizontalWheelDelta"])
    }

    func testScroll() {
        let t = TinyPilotTranslator()
        let out = t.scroll(dy: -3, dx: 1)
        XCTAssertEqual(out.count, 3)
        XCTAssertEqual(out[0], .mouse(buttons: 0, x: 0.5, y: 0.5, wheelY: -1, wheelX: 1))
        XCTAssertEqual(out[2], .mouse(buttons: 0, x: 0.5, y: 0.5, wheelY: -1, wheelX: 0))
        for m in out { guard case let .mouse(_, _, _, wy, wx) = m else { return XCTFail() }
            XCTAssertTrue([-1, 0, 1].contains(wy)); XCTAssertTrue([-1, 0, 1].contains(wx)) }
    }

    func testFraming() {
        XCTAssertEqual(TinyPilotWire.parse("0{\"sid\":\"x\"}"), .open)
        XCTAssertEqual(TinyPilotWire.parse("40{\"sid\":\"y\"}"), .connected)
        XCTAssertEqual(TinyPilotWire.parse("44{\"message\":\"no\"}"), .refused)
        XCTAssertEqual(TinyPilotWire.parse("2"), .ping)
        XCTAssertEqual(TinyPilotWire.namespaceConnect, "40"); XCTAssertEqual(TinyPilotWire.pong, "3")
    }

    func testMJPEGSplitter() {
        var s = MJPEGSplitter()
        let jpeg1 = Data([0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9]), jpeg2 = Data([0xFF, 0xD8, 9, 0xFF, 0xD9])
        let head = Data("--boundarydonotcross\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
        var all = head + jpeg1 + Data("\r\n".utf8) + head + jpeg2
        let first = all.prefix(30); all.removeFirst(30)
        XCTAssertEqual(s.append(first), [])
        XCTAssertEqual(s.append(all), [jpeg1, jpeg2])
    }
}

final class TinyPilotSessionTests: XCTestCase {
    func testCSRFTokenFromSignInPage() {
        XCTAssertEqual(TinyPilotSession.csrfToken(#"<head><meta name="csrf-token" content="abc.123-x" /></head>"#), "abc.123-x")
        XCTAssertNil(TinyPilotSession.csrfToken("<head></head>"))
    }

    /// The session keeps only the origin: a sign-in, path or query in the address is dropped; other schemes refused.
    func testOriginOnly() {
        let s = TinyPilotSession(address: URL(string: "https://u:p@kvm.example:8443/some/path?q=1")!, signIn: nil,
                                 trust: { _ in false })
        XCTAssertEqual(s?.origin.absoluteString, "https://kvm.example:8443")
        XCTAssertNil(TinyPilotSession(address: URL(string: "ftp://kvm.example")!, signIn: nil, trust: { _ in false }))
    }
}
