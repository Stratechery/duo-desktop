import UIKit

/// A hardware keyboard on the phone or iPad, in a Glass Act session only (plan Dvorak). The typing view hands
/// each press here first (`MacTypingView.pressesBegan`); what this returns false for goes on to UIKit, which commits
/// text through `insertText` (one path for committed text, so Option and dead-key composition keep working).
///
/// Handled here:
/// - Command or Control chords: the key by position (`x`), the chord's flags, and INPUT's `b` = minus the base
///   character from `charactersIgnoringModifiers` (lowercase for a Latin letter, a digit, or punctuation; 0 for
///   anything else, as `MacKeyboardEngine.characterField`), so a patched Host finds the shortcut on the Mac's own layout.
/// - Named keys (esc, arrows, F1-F12, forward delete, home, end) by position, `b` = 0, with any held modifiers.
///
/// Each handled press is kept as it was sent on its down, and its up (or cancellation) sends that same key, code,
/// flags and `b`, even if the modifiers were let go first. Nothing is re-read at the up. The engine keeps the press,
/// so the session's release-all (rotation, leaving the front, pause, connection end) sends its up exactly once.
///
/// A held press repeats as the band's keys do: the named keys by the band's own `MacKey.repeats` (arrows and
/// forward delete yes; esc, home, end and the F-keys no) and a chord when its base is a letter or digit.
///
/// Outside a Glass Act session (`MacKeyboardEngine.sendsCharacters` off: JetKVM, Remote Desktop) nothing is handled,
/// so those keep today's behaviour exactly.
final class HardwareKeys {
    /// A press this handler took on its down: its up and cancellation are this handler's too (never UIKit's). The
    /// press itself (key, flags, `b`) is held by the session's keyboard engine (`MacKeyboardEngine.hardwareHeld`),
    /// so the session's release-all (`SessionParts.releaseAll`, before any gate close) lets it go once; a later up
    /// then finds nothing held and sends nothing, into this session or a reopened one.
    private struct Claim { weak var engine: MacKeyboardEngine? }

    /// Presses handled on their down, by HID usage (a key cannot be down twice).
    private var claimed: [Int: Claim] = [:]

    /// A handled press is still down on the Mac (not yet up, cancelled or released by the session).
    var isHoldingKeys: Bool {
        claimed.contains { usage, claim in claim.engine?.hardwareHeld[usage] != nil }
    }

    /// A press went down. True: it was sent to the Mac and must not go to UIKit.
    func began(usage: Int, modifiers: UIKeyModifierFlags, charactersIgnoringModifiers: String,
               engine: MacKeyboardEngine?) -> Bool {
        guard let engine, engine.sendsCharacters, engine.hardwareHeld[usage] == nil else { return false }
        let chordFlags = Self.eventFlags(modifiers)
        let code: UInt16, ownFlags: UInt32, b: Int, repeats: Bool
        if let named = Self.namedKeys[usage] {
            code = named.code
            ownFlags = named.ownFlags
            b = 0
            repeats = named.repeats
        } else if modifiers.contains(.command) || modifiers.contains(.control), let c = Self.macCode[usage] {
            code = c
            ownFlags = 0
            let base = Self.chordBase(charactersIgnoringModifiers)
            repeats = base < 0 // a chord on a letter or digit, as the band's letters and digits repeat
            b = base < 0 || charactersIgnoringModifiers.count != 1 ? base
                : MacKeyboardEngine.shortcutPunctuation(charactersIgnoringModifiers.first!, shift: modifiers.contains(.shift))
        } else {
            return false
        }
        guard engine.hardwareDown(usage: usage, code: code, flags: chordFlags | ownFlags, b: b, repeats: repeats)
        else { return false }
        claimed[usage] = Claim(engine: engine)
        return true
    }

    /// A press went up. True: it was handled on its down; its stored key is sent up unless the session already let
    /// it go (then nothing is sent).
    func ended(usage: Int) -> Bool {
        guard let claim = claimed.removeValue(forKey: usage) else { return false }
        claim.engine?.hardwareUp(usage: usage)
        return true
    }

    /// A press was cancelled (the view lost focus, the app left the front): the same up as `ended`.
    func cancelled(usage: Int) -> Bool { ended(usage: usage) }

    /// `b` for a chord: minus the base character for a Latin letter (lowercase) or a digit, else 0.
    static func chordBase(_ characters: String) -> Int {
        guard characters.unicodeScalars.count == 1, let s = characters.unicodeScalars.first, s.isASCII else {
            return 0
        }
        if ("a"..."z").contains(s) || ("0"..."9").contains(s) { return -Int(s.value) }
        if ("A"..."Z").contains(s) { return -Int(s.value + 32) }
        return 0
    }

    /// UIKit's modifier flags as Mac CGEventFlags bits (Caps Lock and numeric pad left out).
    static func eventFlags(_ m: UIKeyModifierFlags) -> UInt32 {
        var f: UInt32 = 0
        if m.contains(.shift) { f |= 0x0002_0000 }
        if m.contains(.control) { f |= 0x0004_0000 }
        if m.contains(.alternate) { f |= 0x0008_0000 }
        if m.contains(.command) { f |= 0x0010_0000 }
        return f
    }

    /// The named keys, by HID usage, as the app's own Mac keys (code and own flags: an arrow carries fn and numeric
    /// pad, forward delete, home, end and the F-keys carry fn).
    static let namedKeys: [Int: MacKey] = {
        var m: [Int: MacKey] = [
            0x29: MacKeyboardLayout.escape,
            0x4F: MacKeyboardLayout.right, 0x50: MacKeyboardLayout.left,
            0x51: MacKeyboardLayout.down, 0x52: MacKeyboardLayout.up,
            0x4C: SpecialKeysLayout.forwardDelete, 0x4A: SpecialKeysLayout.home, 0x4D: SpecialKeysLayout.end,
        ]
        for (i, key) in MacKeyboardLayout.functionKeys.enumerated() { m[0x3A + i] = key }
        return m
    }()

    /// HID keyboard usage (page 7, `UIKeyboardHIDUsage.rawValue`) → Mac virtual key code, for the main block: the key
    /// a chord is sent on, by position. Public facts (USB HID Usage Tables; Apple's kVK_ constants), the inverse of
    /// `JetKVMKeys.usage` for these keys.
    static let macCode: [Int: UInt16] = [
        0x04: 0, 0x05: 11, 0x06: 8, 0x07: 2, 0x08: 14, 0x09: 3, 0x0A: 5, 0x0B: 4, 0x0C: 34, 0x0D: 38,
        0x0E: 40, 0x0F: 37, 0x10: 46, 0x11: 45, 0x12: 31, 0x13: 35, 0x14: 12, 0x15: 15, 0x16: 1, 0x17: 17,
        0x18: 32, 0x19: 9, 0x1A: 13, 0x1B: 7, 0x1C: 16, 0x1D: 6,
        0x1E: 18, 0x1F: 19, 0x20: 20, 0x21: 21, 0x22: 23, 0x23: 22, 0x24: 26, 0x25: 28, 0x26: 25, 0x27: 29,
        0x28: 36, 0x2A: 51, 0x2B: 48, 0x2C: 49, 0x2D: 27, 0x2E: 24, 0x2F: 33, 0x30: 30, 0x31: 42,
        0x33: 41, 0x34: 39, 0x35: 50, 0x36: 43, 0x37: 47, 0x38: 44, 0x64: 10,
    ]
}
