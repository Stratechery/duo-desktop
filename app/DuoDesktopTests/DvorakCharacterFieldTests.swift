import GlassActSession
import XCTest
@testable import DuoDesktop

/// Dvorak: the app fills INPUT's `b` for Glass Act sessions.
/// Every expected event below is written by hand from the contract, the US key table and the one-shot latch
/// (`MacKeyboardEngine.tapModifier` / `releaseLatchedModifiers`); none is produced by the code under test.
@MainActor
final class DvorakCharacterFieldTests: XCTestCase {
    private let shiftF = 0x0002_0000, controlF = 0x0004_0000, optionF = 0x0008_0000, cmdF = 0x0010_0000
    private let fn = 1 << 23, arrow = (1 << 23) | (1 << 21)

    private func glassAct() -> (MacKeyboardEngine, Recorder) {
        let r = Recorder()
        let e = MacKeyboardEngine(sink: r)
        e.sendsCharacters = true
        return (e, r)
    }

    private func type(_ s: String, _ e: MacKeyboardEngine) { for c in s { MacTyping.type(c, into: e) } }

    /// One typed character: down and up, same x, a and b.
    private func press(_ x: Int, _ a: Int, _ b: Int) -> [InputEvent] {
        [InputEvent(kind: 5, x: x, y: 0, a: a, b: b), InputEvent(kind: 6, x: x, y: 0, a: a, b: b)]
    }

    private func down(_ x: Int, _ a: Int, _ b: Int = 0) -> InputEvent { InputEvent(kind: 5, x: x, y: 0, a: a, b: b) }
    private func up(_ x: Int, _ a: Int, _ b: Int = 0) -> InputEvent { InputEvent(kind: 6, x: x, y: 0, a: a, b: b) }

    /// Today's recording of "Hello, World!" (x and a only, b was always 0): US key codes, Shift on H, W and !.
    private lazy var todayHelloWorld: [(x: Int, a: Int)] = [
        (4, shiftF), (14, 0), (37, 0), (37, 0), (31, 0), (43, 0), (49, 0),
        (13, shiftF), (31, 0), (15, 0), (37, 0), (2, 0), (18, shiftF),
    ]

    /// "Hello, World!" scalars by hand: H e l l o , space W o r l d ! (space is positional, 0).
    private let helloWorldB = [72, 101, 108, 108, 111, 44, 0, 87, 111, 114, 108, 100, 33]

    private func expectedHelloWorld(firstB: Int? = nil) -> [InputEvent] {
        var out: [InputEvent] = []
        for (i, t) in todayHelloWorld.enumerated() {
            out += press(t.x, t.a, i == 0 && firstB != nil ? firstB! : helloWorldB[i])
        }
        return out
    }

    // 1. Nothing latched: b > 0 per character, Space 0.
    func testHelloWorldCompletedText() {
        let (e, r) = glassAct()
        type("Hello, World!", e)
        XCTAssertEqual(r.events, expectedHelloWorld())
    }

    // 2. Shift latch set once before it: "H" is a chord with base h (-104), x 4 with Shift; the latch is then used
    //    up and the rest is completed text.
    func testHelloWorldShiftLatch() {
        let (e, r) = glassAct()
        e.tapModifier(.shift)
        type("Hello, World!", e)
        var want = [down(56, shiftF)] + press(4, shiftF, -104) + [up(56, 0)]
        want += Array(expectedHelloWorld().dropFirst(2))
        XCTAssertEqual(r.events, want)
    }

    // 2. Option latch set once before it: "H" is x 4 with Option and Shift, chord base h; the rest completed text.
    func testHelloWorldOptionLatch() {
        let (e, r) = glassAct()
        e.tapModifier(.option)
        type("Hello, World!", e)
        var want = [down(58, optionF)] + press(4, optionF | shiftF, -104) + [up(58, 0)]
        want += Array(expectedHelloWorld().dropFirst(2))
        XCTAssertEqual(r.events, want)
    }

    // 2. While a latch is active: a digit is a chord with its base, punctuation 0; Command and Control too.
    func testLatchedDigitPunctuationAndCommand() {
        let (e, r) = glassAct()
        e.tapModifier(.option); type("1", e)
        e.tapModifier(.option); type(",", e)
        e.tapModifier(.shift); type("!", e)
        e.tapModifier(.command); type("c", e)
        e.tapModifier(.control); type("C", e)
        let want: [InputEvent] =
            [down(58, optionF)] + press(18, optionF, -49) + [up(58, 0)]
            + [down(58, optionF)] + press(43, optionF, 0) + [up(58, 0)]
            + [down(56, shiftF)] + press(18, shiftF, 0) + [up(56, 0)]
            + [down(55, cmdF)] + press(8, cmdF, -99) + [up(55, 0)]
            + [down(59, controlF)] + press(8, controlF | shiftF, -99) + [up(59, 0)]
        XCTAssertEqual(r.events, want)
    }

    // 2. Punctuation in a Command or Control shortcut carries what its key types without Shift; x and a as before.
    func testShortcutPunctuationCarriesItsBase() {
        let (e, r) = glassAct()
        e.tapModifier(.command); type(",", e)
        e.tapModifier(.command); type("<", e)
        e.tapModifier(.command); e.tapModifier(.shift); type(",", e)
        e.tapModifier(.control); type("/", e)
        e.tapModifier(.command); type("+", e)
        e.tapModifier(.command); type("!", e)
        let want: [InputEvent] =
            [down(55, cmdF)] + press(43, cmdF, -44) + [up(55, 0)]
            + [down(55, cmdF)] + press(43, cmdF | shiftF, -44) + [up(55, 0)]
            + [down(56, shiftF), down(55, shiftF | cmdF)] + press(43, cmdF | shiftF, -44) + [up(55, shiftF), up(56, 0)]
            + [down(59, controlF)] + press(44, controlF, -47) + [up(59, 0)]
            + [down(55, cmdF)] + press(24, cmdF | shiftF, -61) + [up(55, 0)]
            + [down(55, cmdF)] + press(18, cmdF | shiftF, -49) + [up(55, 0)]
        XCTAssertEqual(r.events, want)
    }

    // 2. Space, return and tab stay by position in a shortcut; every US punctuation key has a base.
    func testShortcutPunctuationBases() {
        for c in [" ", "\n", "\t", "é"] as [Character] {
            XCTAssertEqual(MacKeyboardEngine.shortcutPunctuation(c, shift: true), 0, "\(c.debugDescription)")
        }
        let pairs: [(Character, Character)] = [("-", "_"), ("=", "+"), ("[", "{"), ("]", "}"), ("\\", "|"), (";", ":"),
                                               ("'", "\""), (",", "<"), (".", ">"), ("/", "?"), ("`", "~"), ("7", "&")]
        for (plain, shifted) in pairs {
            let b = -Int(plain.unicodeScalars.first!.value)
            XCTAssertEqual(MacKeyboardEngine.shortcutPunctuation(plain, shift: false), b, "\(plain)")
            XCTAssertEqual(MacKeyboardEngine.shortcutPunctuation(shifted, shift: true), b, "\(shifted)")
            XCTAssertEqual(MacKeyboardEngine.shortcutPunctuation(shifted, shift: false), 0, "\(shifted) without Shift")
        }
    }

    // 2. The app switcher open: typed letters are chords with the base letter.
    func testSwitcherOpenTypedLetterIsChord() {
        let (e, r) = glassAct()
        e.tapAppSwitcher()
        r.events.removeAll()
        type("q", e)
        XCTAssertEqual(r.events, press(12, cmdF, -113))
    }

    // 3. x and a identical to today's recording, field by field, in all three runs; and with `b` off (JetKVM,
    //    Remote Desktop) the whole recording is exactly today's.
    func testXAndAUnchanged() {
        for latch: KeyMap.Modifier? in [nil, .shift, .option] {
            let (e, r) = glassAct()
            if let latch { e.tapModifier(latch) }
            type("Hello, World!", e)
            // The latch's own modifier key down and up (Shift 56, Option 58) are not typed keys; nothing in the
            // string uses those codes.
            let presses = r.events.filter { ![56, 58].contains($0.x) }
            XCTAssertEqual(presses.count, todayHelloWorld.count * 2, "\(String(describing: latch))")
            for (i, ev) in presses.enumerated() {
                let t = todayHelloWorld[i / 2]
                XCTAssertEqual(ev.x, t.x, "x at \(i), latch \(String(describing: latch))")
                let latchFlag = (i < 2 && latch == .option) ? optionF : 0
                XCTAssertEqual(ev.a, t.a | latchFlag, "a at \(i), latch \(String(describing: latch))")
            }
        }
        let r = Recorder()
        let off = MacKeyboardEngine(sink: r)
        type("Hello, World!", off)
        off.sendShortcut(.copy)
        XCTAssertEqual(r.events, todayHelloWorld.flatMap { press($0.x, $0.a, 0) }
                       + [down(55, cmdF), down(8, cmdF), up(8, cmdF), up(55, 0)])
    }

    // 4. Band letter shortcuts: b < 0 with the base letter, today's flags.
    func testShortcutsCarryBaseLetter() {
        let cases: [(MacShortcut, Int, Character)] = [
            (.copy, 8, "c"), (.paste, 9, "v"), (.cut, 7, "x"), (.undo, 6, "z"), (.selectAll, 0, "a"),
            (.save, 1, "s"), (.find, 3, "f"), (.closeWindow, 13, "w"), (.quit, 12, "q"),
        ]
        for (s, code, base) in cases {
            let (e, r) = glassAct()
            e.sendShortcut(s)
            let b = -Int(base.asciiValue!)
            XCTAssertEqual(r.events, [down(55, cmdF), down(code, cmdF, b), up(code, cmdF, b), up(55, 0)], s.id)
        }
        let (e, r) = glassAct()
        e.sendShortcut(.redo)
        XCTAssertEqual(r.events, [down(56, shiftF), down(55, shiftF | cmdF), down(6, shiftF | cmdF, -122),
                                  up(6, shiftF | cmdF, -122), up(55, shiftF), up(56, 0)])
    }

    // 5. Esc, arrows, F-keys, return, delete, tab, space and modifier keys: b = 0.
    func testPositionalKeys() {
        let (e, r) = glassAct()
        for k in [MacKeyboardLayout.escape, MacKeyboardLayout.left, MacKeyboardLayout.up,
                  MacKeyboardLayout.functionKeys[0], MacKeyboardLayout.delete] {
            e.keyDown(k); e.keyUp(k)
        }
        type("\n\t ", e)
        e.tapModifier(.command)
        e.keyDown(MacKeyboardLayout.right); e.keyUp(MacKeyboardLayout.right)
        let want: [InputEvent] = press(53, 0, 0) + press(123, arrow, 0) + press(126, arrow, 0) + press(122, fn, 0)
            + press(51, 0, 0) + press(36, 0, 0) + press(48, 0, 0) + press(49, 0, 0)
            + [down(55, cmdF)] + press(124, cmdF | arrow, 0) + [up(55, 0)]
        XCTAssertEqual(r.events, want)
        // Spotlight and the app switcher's own keys stay positional too.
        let (e2, r2) = glassAct()
        e2.sendShortcut(.spotlight)
        XCTAssertEqual(r2.events, [down(55, cmdF), down(49, cmdF), up(49, cmdF), up(55, 0)])
    }

    // a band modifier still held down (pressed for a held arrow) keeps typed
    // characters a chord after its latch is turned off. Command latch, hold ←, Command off, "c": b = -99.
    func testHeldCommandAfterLatchOffKeepsLetterChord() {
        let (e, r) = glassAct()
        e.tapModifier(.command)
        e.keyDown(MacKeyboardLayout.left)
        e.tapModifier(.command)
        type("c", e)
        e.keyUp(MacKeyboardLayout.left)
        let want: [InputEvent] = [down(55, cmdF), down(123, cmdF | arrow, 0)]
            + [down(8, 0, -99), up(8, 0, -99)]
            + [up(123, cmdF | arrow, 0), up(55, 0)]
        XCTAssertEqual(r.events, want)
    }

    // Fix 1: Option latch, hold ←, Option off, "^" (Shift-6): punctuation with a held modifier stays b = 0.
    func testHeldOptionAfterLatchOffKeepsPunctuationPositional() {
        let (e, r) = glassAct()
        e.tapModifier(.option)
        e.keyDown(MacKeyboardLayout.left)
        e.tapModifier(.option)
        type("^", e)
        e.keyUp(MacKeyboardLayout.left)
        let want: [InputEvent] = [down(58, optionF), down(123, optionF | arrow, 0)]
            + [down(22, shiftF, 0), up(22, shiftF, 0)]
            + [up(123, optionF | arrow, 0), up(58, 0)]
        XCTAssertEqual(r.events, want)
    }

    // 6. A repeat and an up carry their down's b; a cleanup up (releaseAll) is today's: flags 0, b 0.
    func testRepeatAndUpCarryDownsB() {
        let (e, r) = glassAct()
        let a = MacTyping.keys["a"]!
        e.keyDown(a, text: "a"); e.keyRepeat(a); e.keyRepeat(a); e.keyUp(a)
        e.tapModifier(.command)
        e.keyDown(a, text: "a"); e.keyRepeat(a); e.keyUp(a)
        e.keyDown(a, text: "a")
        e.releaseAll()
        let want: [InputEvent] = [down(0, 0, 97), down(0, 0, 97), down(0, 0, 97), up(0, 0, 97)]
            + [down(55, cmdF), down(0, cmdF, -97), down(0, cmdF, -97), up(0, cmdF, -97), up(55, 0)]
            + [down(0, 0, 97), up(0, 0, 0)]
        XCTAssertEqual(r.events, want)
    }

    // 7. é and emoji still send nothing.
    func testUnsupportedCharactersSendNothing() {
        let (e, r) = glassAct()
        XCTAssertFalse(MacTyping.type("é", into: e))
        XCTAssertFalse(MacTyping.type("😀", into: e))
        XCTAssertEqual(r.events, [])
    }

    // 1. Our own keyboard: shift (once) and caps fold into completed text with explicit case.
    func testOwnKeyboardCompletedText() {
        let (e, r) = glassAct()
        let m = TouchKeyboardModel(engine: e)
        m.shift = .once
        m.lifted(.char("h"))
        m.lifted(.char("i"))
        m.shift = .locked
        m.lifted(.char("o"))
        m.lifted(.space)
        m.shift = .off
        e.tapModifier(.command)
        m.lifted(.char("v"))
        XCTAssertEqual(r.events, press(4, shiftF, 72) + press(34, 0, 105) + press(31, shiftF, 79) + press(49, 0, 0)
                       + [down(55, cmdF)] + press(9, cmdF, -118) + [up(55, 0)])
    }

    // 5 (Glass Act only). The session parts fill b only behind a Glass Act door; JetKVM and Remote Desktop do not,
    // and a PC's Windows shortcuts stay positional even if it were on.
    func testOnlyGlassActFillsB() {
        XCTAssertTrue(SessionParts(sink: InputGate()).keyboard.engine.sendsCharacters)
        #if DUO_JETKVM
        XCTAssertFalse(SessionParts(sink: JetKVMInput()).keyboard.engine.sendsCharacters)
        #endif
        XCTAssertFalse(SessionParts(sink: RDPInput()).keyboard.engine.sendsCharacters)
        let (e, r) = glassAct()
        e.target = .windows
        e.sendShortcut(.copy)
        XCTAssertEqual(r.events, [down(59, controlF), down(8, controlF), up(8, controlF), up(59, 0)])
    }
}
