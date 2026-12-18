// Drives TinyPilotSession against the local stand-in (a test tool): connects, signs in when given one, then sends a
// fixed set of keys and pointer events through the same translator the app uses. Never point it at a real device:
// it refuses any host but 127.0.0.1 / localhost.
//
// Usage: tinypilot-drive http://127.0.0.1:8411 [user password]
import Foundation
import JetKVMProtocol
import TinyPilotProtocol

let a = CommandLine.arguments
guard a.count >= 2, let u = URL(string: a[1]), ["127.0.0.1", "localhost"].contains(u.host() ?? "") else {
    print("usage: tinypilot-drive http://127.0.0.1:PORT [user password]  (local stand-in only)"); exit(2)
}
let signIn = a.count >= 4 ? TinyPilotSession.SignIn(user: a[2], password: a[3]) : nil
let s = TinyPilotSession(address: u, signIn: signIn, trust: { _ in false })!
let tr = TinyPilotTranslator()
var pictures = 0
s.onPicture = { _ in pictures += 1 }
let done = DispatchSemaphore(value: 0)
var sent = false
s.onState = { st in
    print("state: \(st)")
    if case .stopped = st { done.signal() }
    guard st == .connected, !sent else { return }
    sent = true
    DispatchQueue.global().async {
        func kb(_ m: HIDRPC.Modifiers, _ k: [UInt8]) { s.send(tr.keyboard(modifiers: m, keys: k)) }
        // plain a, shifted A, Control+C, Command+Shift+Q, F5, arrows; each key let go after.
        kb([], [0x04]); kb([], [])
        kb([.leftShift], []); kb([.leftShift], [0x04]); kb([.leftShift], []); kb([], [])
        kb([.leftControl], []); kb([.leftControl], [0x06]); kb([.leftControl], []); kb([], [])
        kb([.leftCommand], []); kb([.leftCommand, .leftShift], []); kb([.leftCommand, .leftShift], [0x14]); kb([], [])
        kb([], [0x3E]); kb([], [])
        for k: UInt8 in [0x52, 0x51, 0x50, 0x4F] { kb([], [k]); kb([], []) }
        // pointer: move, click, drag, scroll, then far past the edge (clamped).
        tr.screen = (640, 360)
        s.send(tr.pointer(dx: 64, dy: 36, buttons: nil))
        s.send(tr.pointer(dx: 0, dy: 0, buttons: .primary)); s.send(tr.pointer(dx: 0, dy: 0, buttons: []))
        s.send(tr.pointer(dx: 0, dy: 0, buttons: .primary)); s.send(tr.pointer(dx: 32, dy: 18, buttons: nil))
        s.send(tr.pointer(dx: 32, dy: 18, buttons: nil)); s.send(tr.pointer(dx: 0, dy: 0, buttons: []))
        s.send(tr.scroll(dy: -2, dx: 0)); s.send(tr.scroll(dy: 0, dx: 1))
        s.send(tr.pointer(dx: 5000, dy: 5000, buttons: nil))
        Thread.sleep(forTimeInterval: 2)
        print("pictures received: \(pictures)")
        s.stop()
    }
}
s.start()
_ = done.wait(timeout: .now() + 30)
print("pictures received: \(pictures)")
