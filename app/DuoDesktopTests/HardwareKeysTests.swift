import GlassActSession
import UIKit
import XCTest
@testable import DuoDesktop

/// Dvorak: hardware keyboard chords and named keys in a Glass Act session, through the
/// seam the typing view's `pressesBegan`/`pressesEnded`/`pressesCancelled` call (HID usage, UIKit flags and
/// `charactersIgnoringModifiers`). Every expected event is written by hand: HID usages from the USB HID Usage
/// Tables, Mac key codes from Apple's kVK_ constants, flags as CGEventFlags bits.
@MainActor
final class HardwareKeysTests: XCTestCase {
    private let shiftF = 0x0002_0000, controlF = 0x0004_0000, cmdF = 0x0010_0000
    private let fn = 1 << 23, arrow = (1 << 23) | (1 << 21)
    // HID usages.
    private let usageA = 0x04, usageC = 0x06, usageE = 0x08, usageZ = 0x1D, usageEsc = 0x29, usageLeft = 0x50
    private let usageF5 = 0x3E

    private func glassAct() -> (MacKeyboardEngine, Recorder, HardwareKeys) {
        let r = Recorder()
        let e = MacKeyboardEngine(sink: r)
        e.sendsCharacters = true
        return (e, r, HardwareKeys())
    }

    private func down(_ x: Int, _ a: Int, _ b: Int = 0) -> InputEvent { InputEvent(kind: 5, x: x, y: 0, a: a, b: b) }
    private func up(_ x: Int, _ a: Int, _ b: Int = 0) -> InputEvent { InputEvent(kind: 6, x: x, y: 0, a: a, b: b) }

    func testCommandC() {
        let (e, r, h) = glassAct()
        XCTAssertTrue(h.began(usage: usageC, modifiers: .command, charactersIgnoringModifiers: "c", engine: e))
        XCTAssertTrue(h.ended(usage: usageC))
        XCTAssertEqual(r.events, [down(8, cmdF, -99), up(8, cmdF, -99)])
    }

    /// ⌘⇧Z: Apple may give "Z" or "z"; both send base "z" (−122).
    func testCommandShiftZ() {
        for chars in ["Z", "z"] {
            let (e, r, h) = glassAct()
            XCTAssertTrue(h.began(usage: usageZ, modifiers: [.command, .shift], charactersIgnoringModifiers: chars,
                                  engine: e))
            XCTAssertTrue(h.ended(usage: usageZ))
            XCTAssertEqual(r.events, [down(6, cmdF | shiftF, -122), up(6, cmdF | shiftF, -122)])
        }
    }

    func testControlC() {
        let (e, r, h) = glassAct()
        XCTAssertTrue(h.began(usage: usageC, modifiers: .control, charactersIgnoringModifiers: "c", engine: e))
        XCTAssertTrue(h.ended(usage: usageC))
        XCTAssertEqual(r.events, [down(8, controlF, -99), up(8, controlF, -99)])
    }

    /// Dvorak hardware layout on the phone: the key at US "c" types "j", so ⌘ there is ⌘J by base, x by position.
    func testChordBaseComesFromCharactersNotPosition() {
        let (e, r, h) = glassAct()
        XCTAssertTrue(h.began(usage: usageC, modifiers: .command, charactersIgnoringModifiers: "j", engine: e))
        XCTAssertTrue(h.ended(usage: usageC))
        XCTAssertEqual(r.events, [down(8, cmdF, -106), up(8, cmdF, -106)])
    }

    func testArrowAndEscapeByPosition() {
        let (e, r, h) = glassAct()
        XCTAssertTrue(h.began(usage: usageLeft, modifiers: [], charactersIgnoringModifiers: "UIKeyInputLeftArrow",
                              engine: e))
        XCTAssertTrue(h.ended(usage: usageLeft))
        XCTAssertTrue(h.began(usage: usageEsc, modifiers: [], charactersIgnoringModifiers: "UIKeyInputEscape",
                              engine: e))
        XCTAssertTrue(h.ended(usage: usageEsc))
        XCTAssertTrue(h.began(usage: usageLeft, modifiers: .command, charactersIgnoringModifiers: "", engine: e))
        XCTAssertTrue(h.ended(usage: usageLeft))
        XCTAssertTrue(h.began(usage: usageF5, modifiers: [], charactersIgnoringModifiers: "", engine: e))
        XCTAssertTrue(h.ended(usage: usageF5))
        XCTAssertEqual(r.events, [down(123, arrow), up(123, arrow), down(53, 0), up(53, 0),
                                  down(123, arrow | cmdF), up(123, arrow | cmdF), down(96, fn), up(96, fn)])
    }

    func testCancelledPressSendsItsUp() {
        let (e, r, h) = glassAct()
        XCTAssertTrue(h.began(usage: usageC, modifiers: .command, charactersIgnoringModifiers: "c", engine: e))
        XCTAssertTrue(h.cancelled(usage: usageC))
        XCTAssertFalse(h.isHoldingKeys)
        XCTAssertFalse(h.ended(usage: usageC), "a cancelled press is not sent up twice")
        XCTAssertEqual(r.events, [down(8, cmdF, -99), up(8, cmdF, -99)])
    }

    /// ⌘ let go before C: the up still carries ⌘ and −99. The up takes nothing but the usage, so it cannot re-read.
    func testModifiersReleasedFirstStillSendStoredKey() {
        let (e, r, h) = glassAct()
        XCTAssertTrue(h.began(usage: usageC, modifiers: [.command, .shift], charactersIgnoringModifiers: "C",
                              engine: e))
        XCTAssertTrue(h.ended(usage: usageC))
        XCTAssertEqual(r.events, [down(8, cmdF | shiftF, -99), up(8, cmdF | shiftF, -99)])
    }

    func testOptionOnlyLetterGoesToUIKit() {
        let (e, r, h) = glassAct()
        XCTAssertFalse(h.began(usage: usageE, modifiers: .alternate, charactersIgnoringModifiers: "e", engine: e))
        XCTAssertFalse(h.began(usage: usageE, modifiers: [.alternate, .shift], charactersIgnoringModifiers: "E",
                               engine: e))
        XCTAssertFalse(h.ended(usage: usageE))
        XCTAssertEqual(r.events, [])
    }

    func testPlainTypingGoesToUIKit() {
        let (e, r, h) = glassAct()
        XCTAssertFalse(h.began(usage: usageA, modifiers: [], charactersIgnoringModifiers: "a", engine: e))
        XCTAssertFalse(h.began(usage: usageA, modifiers: .shift, charactersIgnoringModifiers: "a", engine: e))
        XCTAssertFalse(h.began(usage: usageA, modifiers: .alphaShift, charactersIgnoringModifiers: "a", engine: e))
        XCTAssertFalse(h.began(usage: 0x2C, modifiers: [], charactersIgnoringModifiers: " ", engine: e))
        XCTAssertFalse(h.began(usage: 0x28, modifiers: [], charactersIgnoringModifiers: "\r", engine: e))
        XCTAssertFalse(h.ended(usage: usageA))
        XCTAssertEqual(r.events, [])
    }

    /// JetKVM and Remote Desktop: their engines have `sendsCharacters` off, so nothing is handled and every press
    /// goes to UIKit exactly as before this change (the view had no press handling).
    func testJetKVMAndRemoteDesktopUnchanged() {
        let r = Recorder()
        let off = MacKeyboardEngine(sink: r)
        let h = HardwareKeys()
        XCTAssertFalse(h.began(usage: usageC, modifiers: .command, charactersIgnoringModifiers: "c", engine: off))
        XCTAssertFalse(h.began(usage: usageEsc, modifiers: [], charactersIgnoringModifiers: "", engine: off))
        XCTAssertFalse(h.ended(usage: usageC))
        XCTAssertEqual(r.events, [])
        XCTAssertFalse(h.began(usage: usageC, modifiers: .command, charactersIgnoringModifiers: "c",
                               engine: SessionParts(sink: RDPInput()).keyboard.engine))
        #if DUO_JETKVM
        XCTAssertFalse(h.began(usage: usageC, modifiers: .command, charactersIgnoringModifiers: "c",
                               engine: SessionParts(sink: JetKVMInput()).keyboard.engine))
        #endif
        XCTAssertFalse(h.began(usage: usageC, modifiers: .command, charactersIgnoringModifiers: "c", engine: nil))
    }

    /// The typing view starts with nothing held and keeps the handler for its life.
    func testViewOwnsHandler() {
        let v = MacTypingView(frame: .zero)
        XCTAssertFalse(v.hardware.isHoldingKeys)
    }

    // MARK: - the session's release-all lets hardware presses go

    /// A Glass Act session as the session screen makes it: the model's own gate open to the Mac (a recorder), one
    /// `SessionParts` on that gate, its release wired to the model as `Screens` does, and the typing view on the
    /// parts' engine. Presses go through the view's own handler with the view's engine, as `pressesBegan` does.
    private func session() -> (SessionModel, SessionParts, MacTypingView, Recorder) {
        let mac = Recorder()
        let model = SessionModel()
        model.input.open(to: mac)
        let parts = SessionParts(sink: model.input)
        model.releaseHeldInput = { [weak parts] in parts?.releaseAll() }
        let view = MacTypingView(frame: .zero)
        view.engine = parts.keyboard.engine
        return (model, parts, view, mac)
    }

    /// Held ⌘C and held left arrow, through the view's handler and the parts' engine.
    private func holdBoth(_ v: MacTypingView) {
        XCTAssertTrue(v.hardware.began(usage: usageC, modifiers: .command, charactersIgnoringModifiers: "c",
                                       engine: v.engine))
        XCTAssertTrue(v.hardware.began(usage: usageLeft, modifiers: [], charactersIgnoringModifiers: "",
                                       engine: v.engine))
        XCTAssertTrue(v.hardware.isHoldingKeys)
    }

    private var bothDown: [InputEvent] { [down(8, cmdF, -99), down(123, arrow)] }
    private var bothUp: [InputEvent] { [up(8, cmdF, -99), up(123, arrow)] } // release order: by HID usage

    /// `SessionParts.releaseAll` with the gate open: exactly one up each for the chord and the named key, state
    /// cleared; the late UIKit end and cancel are still the handler's (not UIKit's) but send nothing.
    func testReleaseAllSendsEachHardwareUpOnce() {
        let (_, parts, v, mac) = session()
        holdBoth(v)
        parts.releaseAll()
        XCTAssertFalse(v.hardware.isHoldingKeys)
        XCTAssertTrue(parts.keyboard.engine.hardwareHeld.isEmpty)
        XCTAssertEqual(mac.events, bothDown + bothUp)
        parts.releaseAll()
        XCTAssertTrue(v.hardware.ended(usage: usageC), "the late end is still taken from UIKit")
        XCTAssertTrue(v.hardware.cancelled(usage: usageLeft), "the late cancel is still taken from UIKit")
        XCTAssertFalse(v.hardware.ended(usage: usageC))
        XCTAssertEqual(mac.events, bothDown + bothUp, "a second release-all, late end and cancel send nothing")
    }

    /// Rotation (`layoutChanged`) is the same release-all.
    func testRotationReleasesHardwarePresses() {
        let (_, parts, v, mac) = session()
        holdBoth(v)
        parts.layoutChanged()
        XCTAssertFalse(v.hardware.isHoldingKeys)
        XCTAssertEqual(mac.events, bothDown + bothUp)
    }

    /// A real `SessionModel` close point (`disconnect` → `endSession`: `releaseHeldInput`, then `input.close`): the
    /// ups reach the Mac before the gate shuts; a late end/cancel after it sends nothing.
    func testSessionEndReleasesBeforeGateCloses() {
        let (model, parts, v, mac) = session()
        defer { withExtendedLifetime(parts) {} } // the screen holds its parts; the model's release is weak
        var openAtEachUp: [Bool] = []
        model.input.onSent = { [weak model] kind in
            if kind == InputKind.keyUp { openAtEachUp.append(model?.input.isOpen ?? false) }
        }
        holdBoth(v)
        model.phase = .inSession
        model.disconnect()
        XCTAssertFalse(model.input.isOpen)
        XCTAssertEqual(mac.events, bothDown + bothUp)
        XCTAssertEqual(openAtEachUp, [true, true], "each up went out while the gate was still open")
        XCTAssertFalse(v.hardware.isHoldingKeys)
        XCTAssertTrue(v.hardware.ended(usage: usageC))
        XCTAssertTrue(v.hardware.cancelled(usage: usageLeft))
        XCTAssertEqual(mac.events, bothDown + bothUp)
    }

    /// Cleanup, gate closed, then the same gate reopened to a new session: the old presses' late end and cancel
    /// send nothing to the new target (no stored sink reaches the reopened gate).
    func testReopenedGateGetsNothingFromOldPress() {
        let (model, parts, v, mac) = session()
        defer { withExtendedLifetime(parts) {} } // the screen holds its parts; the model's release is weak
        holdBoth(v)
        model.releaseHeldInput?()
        model.input.close()
        let next = Recorder()
        model.input.open(to: next)
        XCTAssertTrue(v.hardware.ended(usage: usageC))
        XCTAssertTrue(v.hardware.cancelled(usage: usageLeft))
        XCTAssertEqual(next.events, [], "the replacement session gets nothing from the old presses")
        XCTAssertEqual(mac.events, bothDown + bothUp)
        // A fresh press in the new session works normally.
        XCTAssertTrue(v.hardware.began(usage: usageC, modifiers: .command, charactersIgnoringModifiers: "c",
                                       engine: v.engine))
        XCTAssertTrue(v.hardware.ended(usage: usageC))
        XCTAssertEqual(next.events, [down(8, cmdF, -99), up(8, cmdF, -99)])
    }

    // MARK: - a held hardware press repeats, as the band's keys do

    /// A clock the test moves by hand: `schedule` is the engine's `scheduleHardwareRepeat`. `advance` fires every
    /// pending tick that falls due, in time order (a tick may schedule the next). Every tick ever scheduled is kept
    /// in `all`, so a test can fire one late, after it was cancelled.
    private final class Clock {
        var now: TimeInterval = 0
        private var next = 0
        private var pending: [(id: Int, due: TimeInterval, fire: () -> Void)] = []
        private(set) var all: [() -> Void] = []
        var pendingCount: Int { pending.count }
        func schedule(_ delay: TimeInterval, _ fire: @escaping () -> Void) -> () -> Void {
            next += 1
            let id = next
            pending.append((id, now + delay, fire))
            all.append(fire)
            return { [weak self] in self?.pending.removeAll { $0.id == id } }
        }
        func advance(by dt: TimeInterval) {
            let end = now + dt
            while let i = pending.indices.filter({ pending[$0].due <= end + 1e-9 })
                .min(by: { pending[$0].due < pending[$1].due }) {
                let t = pending.remove(at: i)
                now = t.due
                t.fire()
            }
            now = end
        }
    }

    private func glassActClock() -> (MacKeyboardEngine, Recorder, HardwareKeys, Clock) {
        let (e, r, h) = glassAct()
        let c = Clock()
        e.scheduleHardwareRepeat = c.schedule
        return (e, r, h, c)
    }

    /// Held 0.775 s: past the 0.5 s delay by 5.5 intervals of 0.05 s. By hand: repeats at 0.50, 0.55, 0.60, 0.65,
    /// 0.70, 0.75 = 6, and `repeatCount(heldFor: 0.775)` = floor(0.275 / 0.05) + 1 = 6.
    private let held = 0.775, heldRepeats = 6

    func testRepeatCountByHand() {
        XCTAssertEqual(MacKeyboardEngine.repeatCount(heldFor: held), heldRepeats)
        XCTAssertEqual(MacKeyboardEngine.repeatCount(heldFor: 0.49), 0)
    }

    func testHeldArrowRepeatsTheStoredDown() {
        let (e, r, h, c) = glassActClock()
        XCTAssertTrue(h.began(usage: usageLeft, modifiers: [], charactersIgnoringModifiers: "", engine: e))
        c.advance(by: 0.49)
        XCTAssertEqual(r.events, [down(123, arrow)], "nothing repeats before the delay")
        c.advance(by: held - 0.49)
        XCTAssertTrue(h.ended(usage: usageLeft))
        c.advance(by: 1)
        XCTAssertEqual(r.events, Array(repeating: down(123, arrow), count: 1 + heldRepeats) + [up(123, arrow)])
        XCTAssertEqual(c.pendingCount, 0)
    }

    func testHeldCommandZRepeatsWithCommandAndBase() {
        let (e, r, h, c) = glassActClock()
        XCTAssertTrue(h.began(usage: usageZ, modifiers: .command, charactersIgnoringModifiers: "z", engine: e))
        c.advance(by: held)
        XCTAssertTrue(h.ended(usage: usageZ))
        XCTAssertEqual(r.events, Array(repeating: down(6, cmdF, -122), count: 1 + heldRepeats) + [up(6, cmdF, -122)])
    }

    /// The band's flags: esc and the F-keys do not repeat (`MacKeyboardLayout.escape`, `functionKeys`).
    func testEscapeAndFunctionKeyFollowTheBandsFlag() {
        XCTAssertFalse(MacKeyboardLayout.escape.repeats)
        XCTAssertFalse(MacKeyboardLayout.functionKeys[4].repeats)
        let (e, r, h, c) = glassActClock()
        XCTAssertTrue(h.began(usage: usageEsc, modifiers: [], charactersIgnoringModifiers: "", engine: e))
        c.advance(by: held)
        XCTAssertTrue(h.ended(usage: usageEsc))
        XCTAssertTrue(h.began(usage: usageF5, modifiers: [], charactersIgnoringModifiers: "", engine: e))
        c.advance(by: held)
        XCTAssertTrue(h.ended(usage: usageF5))
        XCTAssertEqual(r.events, [down(53, 0), up(53, 0), down(96, fn), up(96, fn)])
        XCTAssertEqual(c.all.count, 0, "no repeat was ever scheduled")
    }

    /// ⌘ is let go before C: the repeats and the up are still the stored ⌘C (nothing re-read).
    func testModifiersReleasedFirstDoNotChangeRepeatsOrUp() {
        let (e, r, h, c) = glassActClock()
        XCTAssertTrue(h.began(usage: usageC, modifiers: .command, charactersIgnoringModifiers: "c", engine: e))
        c.advance(by: 0.3) // ⌘ goes up here: UIKit sends no press for this handler, and nothing is re-read
        c.advance(by: held - 0.3)
        XCTAssertTrue(h.ended(usage: usageC))
        XCTAssertEqual(r.events, Array(repeating: down(8, cmdF, -99), count: 1 + heldRepeats) + [up(8, cmdF, -99)])
    }

    /// Up, cancel and release-all each stop the repeat: no down after them, however long the clock runs.
    func testUpCancelAndReleaseAllStopTheRepeat() {
        for stop in ["up", "cancel", "releaseAll"] {
            let (e, r, h, c) = glassActClock()
            XCTAssertTrue(h.began(usage: usageLeft, modifiers: [], charactersIgnoringModifiers: "", engine: e))
            c.advance(by: 0.575) // repeats at 0.50 and 0.55 (0.6 was a hand-count error: 0.60 itself repeats)
            switch stop {
            case "up": XCTAssertTrue(h.ended(usage: usageLeft))
            case "cancel": XCTAssertTrue(h.cancelled(usage: usageLeft))
            default: e.releaseAll()
            }
            c.advance(by: 5)
            XCTAssertEqual(r.events, [down(123, arrow), down(123, arrow), down(123, arrow), up(123, arrow)], stop)
            XCTAssertEqual(c.pendingCount, 0, stop)
        }
    }

    /// ⌘⇧, sends base "," whether Apple gives "<" or ","; a symbol the US keyboard has only with Shift, typed without
    /// it (another hardware layout), goes by position.
    func testCommandPunctuation() {
        for chars in ["<", ","] {
            let (e, r, h) = glassAct()
            XCTAssertTrue(h.began(usage: 0x36, modifiers: [.command, .shift], charactersIgnoringModifiers: chars, engine: e))
            XCTAssertTrue(h.ended(usage: 0x36))
            XCTAssertEqual(r.events, [down(43, cmdF | shiftF, -44), up(43, cmdF | shiftF, -44)])
        }
        let (e, r, h) = glassAct()
        XCTAssertTrue(h.began(usage: 0x1E, modifiers: .command, charactersIgnoringModifiers: "&", engine: e))
        XCTAssertTrue(h.ended(usage: 0x1E))
        XCTAssertEqual(r.events, [down(18, cmdF), up(18, cmdF)])
    }

    /// A chord on a key with no letter or digit base does not repeat; a digit chord does (band digits do).
    func testChordRepeatsOnlyOnLetterOrDigit() {
        let (e, r, h, c) = glassActClock()
        XCTAssertTrue(h.began(usage: 0x36, modifiers: .command, charactersIgnoringModifiers: ",", engine: e))
        c.advance(by: held)
        XCTAssertTrue(h.ended(usage: 0x36))
        XCTAssertEqual(r.events, [down(43, cmdF, -44), up(43, cmdF, -44)])
        XCTAssertTrue(h.began(usage: 0x1E, modifiers: .command, charactersIgnoringModifiers: "1", engine: e))
        c.advance(by: 0.5)
        XCTAssertTrue(h.ended(usage: 0x1E))
        XCTAssertEqual(Array(r.events.suffix(3)), [down(18, cmdF, -49), down(18, cmdF, -49), up(18, cmdF, -49)])
    }

    /// A tick that fires late, after release-all (the timer was cancelled but still runs once), sends nothing; and
    /// after the session's gate is closed and reopened to a new Mac, old ticks reach nothing either.
    func testLateTickAfterReleaseAllAndReopenedGateSendsNothing() {
        let (model, parts, v, mac) = session()
        defer { withExtendedLifetime(parts) {} }
        let c = Clock()
        parts.keyboard.engine.scheduleHardwareRepeat = c.schedule
        XCTAssertTrue(v.hardware.began(usage: usageLeft, modifiers: [], charactersIgnoringModifiers: "",
                                       engine: v.engine))
        c.advance(by: 0.5) // one repeat
        parts.releaseAll()
        let afterRelease = mac.events
        XCTAssertEqual(afterRelease, [down(123, arrow), down(123, arrow), up(123, arrow)])
        for fire in c.all { fire() } // every tick ever made, late
        XCTAssertEqual(mac.events, afterRelease, "a late tick after release-all sends nothing")
        model.input.close()
        let next = Recorder()
        model.input.open(to: next)
        for fire in c.all { fire() }
        c.advance(by: 5)
        XCTAssertEqual(next.events, [], "the reopened gate gets nothing from the old press's ticks")
        XCTAssertEqual(mac.events, afterRelease)
        // A new press of the same key in the new session repeats normally; the old ticks still send nothing.
        let oldTicks = c.all.count
        XCTAssertTrue(v.hardware.began(usage: usageLeft, modifiers: [], charactersIgnoringModifiers: "",
                                       engine: v.engine))
        for fire in c.all.prefix(oldTicks) { fire() }
        XCTAssertEqual(next.events, [down(123, arrow)], "old ticks do not repeat the new press")
        c.advance(by: 0.5)
        XCTAssertTrue(v.hardware.ended(usage: usageLeft))
        XCTAssertEqual(next.events, [down(123, arrow), down(123, arrow), up(123, arrow)])
    }
}
