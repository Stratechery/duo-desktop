import Foundation
import JetKVMProtocol

/// TinyPilot's control channel and picture, as facts read from its published source (tiny-pilot/tinypilot, MIT:
/// app/socket_api.py, app/request_parsers/keystroke.py, app/request_parsers/mouse_event.py, app/hid/keyboard.py,
/// app/static/js/app.js) and checked against the scripts a 3.1.1 device serves. This code is our own.
///
/// - Control: Socket.IO (Engine.IO 4) over a WebSocket at `/socket.io/?EIO=4&transport=websocket`.
/// - `keystroke` {code, key, ctrlLeft…metaRight}: the device presses the key with those modifiers and releases it
///   at once (auto-release); a modifier code alone is pressed and held until `keyRelease`.
/// - `mouse-event` {buttons, relativeX, relativeY, verticalWheelDelta, horizontalWheelDelta}: an absolute pointer,
///   positions 0…1, wheel −1, 0 or 1 per event.
/// - Picture: MJPEG at `/stream` (multipart/x-mixed-replace), or H.264 over WebRTC (Janus at `/janus/ws`).
/// - Sign-in (when a password is set): POST `/api/auth` {username, password} sets a session cookie; the socket,
///   `/stream` and `/janus/ws` need it.
public enum TinyPilotWire {
    public static let socketPath = "/socket.io/?EIO=4&transport=websocket"
    public static let streamPath = "/stream"
    public static let authPath = "/api/auth"

    // MARK: Engine.IO / Socket.IO framing (text frames)

    /// Client → server: open the default namespace once the server's Engine.IO "0{…}" open packet arrives.
    public static let namespaceConnect = "40"
    /// Server ping "2" → client pong "3".
    public static let pong = "3"

    public enum Incoming: Equatable {
        case open        // "0{…}"
        case connected   // "40{…}"
        case refused     // "44{…}": the server refused the namespace (no sign-in)
        case ping        // "2"
        case close       // "1"
        case other(String)
    }

    public static func parse(_ frame: String) -> Incoming {
        if frame == "2" { return .ping }
        if frame == "1" { return .close }
        if frame.hasPrefix("40") { return .connected }
        if frame.hasPrefix("44") { return .refused }
        if frame.hasPrefix("0") { return .open }
        return .other(frame)
    }

    /// A Socket.IO event frame: `42["name",{…}]`, or `42["name"]` with no payload.
    public static func event(_ name: String, _ payload: [String: Any]? = nil) -> String {
        var items: [Any] = [name]
        if let payload { items.append(payload) }
        let d = try! JSONSerialization.data(withJSONObject: items, options: [.sortedKeys, .withoutEscapingSlashes])
        return "42" + String(decoding: d, as: UTF8.self)
    }

    // MARK: Messages

    public enum Message: Equatable {
        case keystroke(code: String, modifiers: HIDRPC.Modifiers)
        case keyRelease
        case mouse(buttons: UInt8, x: Double, y: Double, wheelY: Int, wheelX: Int)

        public var frame: String {
            switch self {
            case let .keystroke(code, m):
                return TinyPilotWire.event("keystroke", [
                    "code": code, "key": "",
                    "ctrlLeft": m.contains(.leftControl), "ctrlRight": m.contains(.rightControl),
                    "shiftLeft": m.contains(.leftShift), "shiftRight": m.contains(.rightShift),
                    "altLeft": m.contains(.leftOption), "altRight": m.contains(.rightOption),
                    "metaLeft": m.contains(.leftCommand), "metaRight": m.contains(.rightCommand),
                ])
            case .keyRelease:
                return TinyPilotWire.event("keyRelease")
            case let .mouse(b, x, y, wy, wx):
                return TinyPilotWire.event("mouse-event", [
                    "buttons": Int(b), "relativeX": x, "relativeY": y,
                    "verticalWheelDelta": wy, "horizontalWheelDelta": wx,
                ])
            }
        }
    }

    /// Modifier bits to the KeyboardEvent.code TinyPilot expects for that key alone.
    public static let modifierCodes: [(HIDRPC.Modifiers, String)] = [
        (.leftControl, "ControlLeft"), (.leftShift, "ShiftLeft"), (.leftOption, "AltLeft"), (.leftCommand, "MetaLeft"),
        (.rightControl, "ControlRight"), (.rightShift, "ShiftRight"), (.rightOption, "AltRight"),
        (.rightCommand, "MetaRight"),
    ]

    /// USB HID keyboard usages (page 7) to KeyboardEvent.code, the names TinyPilot's app/js_to_hid.py accepts.
    /// Both are public standards (USB HID Usage Tables; W3C UI Events KeyboardEvent code values).
    public static let code: [UInt8: String] = {
        var m: [UInt8: String] = [:]
        for (i, c) in "ABCDEFGHIJKLMNOPQRSTUVWXYZ".enumerated() { m[0x04 + UInt8(i)] = "Key\(c)" }
        for (i, d) in "1234567890".enumerated() { m[0x1E + UInt8(i)] = "Digit\(d)" }
        for i in 0..<12 { m[0x3A + UInt8(i)] = "F\(i + 1)" }
        for i in 0..<11 { m[0x68 + UInt8(i)] = "F\(i + 13)" } // F13…F23: TinyPilot has no F24
        let rest: [UInt8: String] = [
            0x28: "Enter", 0x29: "Escape", 0x2A: "Backspace", 0x2B: "Tab", 0x2C: "Space", 0x2D: "Minus",
            0x2E: "Equal", 0x2F: "BracketLeft", 0x30: "BracketRight", 0x31: "Backslash", 0x33: "Semicolon",
            0x34: "Quote", 0x35: "Backquote", 0x36: "Comma", 0x37: "Period", 0x38: "Slash", 0x39: "CapsLock",
            0x46: "PrintScreen", 0x47: "ScrollLock", 0x48: "Pause", 0x49: "Insert", 0x4A: "Home", 0x4B: "PageUp",
            0x4C: "Delete", 0x4D: "End", 0x4E: "PageDown", 0x4F: "ArrowRight", 0x50: "ArrowLeft",
            0x51: "ArrowDown", 0x52: "ArrowUp", 0x53: "NumLock", 0x54: "NumpadDivide", 0x55: "NumpadMultiply",
            0x56: "NumpadSubtract", 0x57: "NumpadAdd", 0x58: "NumpadEnter", 0x59: "Numpad1", 0x5A: "Numpad2",
            0x5B: "Numpad3", 0x5C: "Numpad4", 0x5D: "Numpad5", 0x5E: "Numpad6", 0x5F: "Numpad7",
            0x60: "Numpad8", 0x61: "Numpad9", 0x62: "Numpad0", 0x63: "NumpadDecimal", 0x64: "IntlBackslash",
            
        ]
        m.merge(rest) { a, _ in a }
        return m
    }()
}

/// Turns the reports the shared input adapter (the app's `JetKVMInput`, the same path the JetKVM uses) produces
/// into TinyPilot messages. A keyboard report is a held state; TinyPilot takes one press per key (released by the
/// device) and holds a modifier only when it is pressed alone. The pointer arrives as deltas (our trackpad is
/// relative) and TinyPilot's is absolute, so this keeps its own position, 0…1 on each axis.
public final class TinyPilotTranslator {
    /// Remote screen size in pixels, for turning deltas into fractions (the picture's size once one has arrived).
    public var screen: (width: Double, height: Double) = (1920, 1080)
    public private(set) var x = 0.5, y = 0.5
    private var modifiers: HIDRPC.Modifiers = []
    private var keys: [UInt8] = []
    private var buttons: UInt8 = 0

    public init() {}

    public func keyboard(modifiers m: HIDRPC.Modifiers, keys k: [UInt8]) -> [TinyPilotWire.Message] {
        var out: [TinyPilotWire.Message] = []
        let added = HIDRPC.Modifiers(rawValue: m.rawValue & ~modifiers.rawValue)
        let removed = HIDRPC.Modifiers(rawValue: modifiers.rawValue & ~m.rawValue)
        // A newly pressed modifier with no new key in this report: pressed alone (held by the device), as the
        // page does on a modifier's keydown.
        let newKeys = k.filter { !keys.contains($0) }
        if !added.isEmpty && newKeys.isEmpty {
            for (bit, code) in TinyPilotWire.modifierCodes where added.contains(bit) {
                out.append(.keystroke(code: code, modifiers: m))
            }
        }
        for u in newKeys {
            if let c = TinyPilotWire.code[u] { out.append(.keystroke(code: c, modifiers: m)) }
        }
        // A modifier let go: the page sends keyRelease on a modifier's keyup (everything up on the device).
        if !removed.isEmpty { out.append(.keyRelease) }
        modifiers = m; keys = k
        return out
    }

    public func pointer(dx: Int, dy: Int, buttons b: HIDRPC.Buttons?) -> TinyPilotWire.Message {
        x = min(1, max(0, x + Double(dx) / screen.width))
        y = min(1, max(0, y + Double(dy) / screen.height))
        if let b { buttons = b.rawValue }
        return .mouse(buttons: buttons, x: x, y: y, wheelY: 0, wheelX: 0)
    }

    /// Wheel steps (the shared adapter's signs): one event per step, each −1 or 1, at the current position.
    public func scroll(dy: Int, dx: Int) -> [TinyPilotWire.Message] {
        var out: [TinyPilotWire.Message] = []
        for i in 0..<max(abs(dy), abs(dx)) {
            let wy = i < abs(dy) ? dy.signum() : 0, wx = i < abs(dx) ? dx.signum() : 0
            out.append(.mouse(buttons: buttons, x: x, y: y, wheelY: wy, wheelX: wx))
        }
        return out
    }
}

/// Splits TinyPilot's MJPEG stream (multipart/x-mixed-replace) into whole JPEG pictures by their start (FF D8) and
/// end (FF D9) markers, whatever the part headers say.
public struct MJPEGSplitter {
    private var buffer = Data()
    public init() {}

    public mutating func append(_ d: Data) -> [Data] {
        buffer.append(d)
        var frames: [Data] = []
        while let s = buffer.range(of: Data([0xFF, 0xD8])),
              let e = buffer.range(of: Data([0xFF, 0xD9]), in: s.upperBound..<buffer.endIndex) {
            frames.append(buffer.subdata(in: s.lowerBound..<e.upperBound))
            buffer.removeSubrange(buffer.startIndex..<e.upperBound)
        }
        if buffer.count > 8_000_000 { buffer.removeAll() } // a broken stream never grows without end
        return frames
    }
}
