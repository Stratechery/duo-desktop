// A local TinyPilot stand-in (a test tool, never shipped): speaks the device's channel as its MIT source describes,
// and logs every control event that arrives. No real device is involved.
//
//   GET  /login           the sign-in page: sets a session cookie, carries <meta name="csrf-token">
//   POST /api/auth        {"username","password"} + X-CSRFToken: signs the session in (401 if wrong)
//   GET  /socket.io/?EIO=4&transport=websocket   Engine.IO 4; namespace refused ("44") unless signed in (or no
//                         password set); pings every 5 s; logs keystroke, mouse-event, keyRelease
//   GET  /stream          multipart MJPEG (boundary "boundarydonotcross"), a numbered test picture twice a second
//
// Usage: tinypilot-standin [--port 8411] [--user admin --password secret] [--refuse]
import CoreGraphics
import Foundation
import ImageIO
import Network
import UniformTypeIdentifiers

var port: UInt16 = 8411
var user: String?, password: String?
var refuseAll = false
var args = CommandLine.arguments.dropFirst().makeIterator()
while let a = args.next() {
    switch a {
    case "--port": port = UInt16(args.next() ?? "") ?? port
    case "--user": user = args.next()
    case "--password": password = args.next()
    case "--refuse": refuseAll = true
    default: print("unknown option \(a)"); exit(2)
    }
}

let start = Date()
func log(_ s: String) {
    print(String(format: "[%7.3f] ", Date().timeIntervalSince(start)) + s)
    fflush(stdout)
}

// Sessions: cookie value → (csrf token, signed in).
var sessions: [String: (csrf: String, signedIn: Bool)] = [:]
let q = DispatchQueue(label: "standin")

func cookie(_ headers: [String: String]) -> String? {
    guard let c = headers["cookie"] else { return nil }
    for part in c.split(separator: ";") {
        let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
        if kv.count == 2, kv[0] == "session" { return String(kv[1]) }
    }
    return nil
}

func signedIn(_ headers: [String: String]) -> Bool {
    if refuseAll { return false }
    if password == nil { return true } // TinyPilot with no password: every session is valid
    return cookie(headers).flatMap { sessions[$0]?.signedIn } ?? false
}

// MARK: - A test picture

func picture(_ n: Int) -> Data {
    let w = 640, h = 360
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let bars: [(CGFloat, CGFloat, CGFloat)] = [(1, 1, 1), (1, 1, 0), (0, 1, 1), (0, 1, 0), (1, 0, 1), (1, 0, 0), (0, 0, 1)]
    for (i, c) in bars.enumerated() {
        ctx.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        ctx.fill(CGRect(x: i * w / bars.count, y: 0, width: w / bars.count + 1, height: h))
    }
    // A moving block shows the stream is live; its position counts the frames.
    ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    ctx.fill(CGRect(x: (n * 16) % (w - 40), y: h / 2 - 20, width: 40, height: 40))
    let out = NSMutableData()
    let dst = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
    CGImageDestinationFinalize(dst)
    return out as Data
}

// MARK: - WebSocket framing (server side: frames from the client are masked; ours are not)

func wsFrame(_ text: String, opcode: UInt8 = 1) -> Data {
    let p = Data(text.utf8)
    var d = Data([0x80 | opcode])
    if p.count < 126 { d.append(UInt8(p.count)) }
    else if p.count < 65536 { d.append(126); d.append(UInt8(p.count >> 8)); d.append(UInt8(p.count & 0xFF)) }
    else { d.append(127); for i in (0..<8).reversed() { d.append(UInt8((p.count >> (i * 8)) & 0xFF)) } }
    d.append(p)
    return d
}

/// One whole frame from the front of `buf` (removed), or nil when more bytes are needed.
func takeFrame(_ buf: inout Data) -> (opcode: UInt8, payload: Data)? {
    let b = [UInt8](buf.prefix(14))
    guard b.count >= 2 else { return nil }
    let opcode = b[0] & 0x0F, masked = b[1] & 0x80 != 0
    var len = Int(b[1] & 0x7F), i = 2
    if len == 126 { guard b.count >= 4 else { return nil }; len = Int(b[2]) << 8 | Int(b[3]); i = 4 }
    else if len == 127 { guard b.count >= 10 else { return nil }; len = (2..<10).reduce(0) { $0 << 8 | Int(b[$1]) }; i = 10 }
    let maskLen = masked ? 4 : 0
    guard buf.count >= i + maskLen + len else { return nil }
    let all = [UInt8](buf.prefix(i + maskLen + len))
    var payload = Array(all[(i + maskLen)...])
    if masked { let m = Array(all[i..<(i + 4)]); for j in payload.indices { payload[j] ^= m[j % 4] } }
    buf.removeFirst(i + maskLen + len)
    return (opcode, Data(payload))
}

// MARK: - Connections

final class Client {
    let c: NWConnection
    let id: Int
    var buf = Data()
    var ws = false
    var timer: DispatchSourceTimer?
    init(_ c: NWConnection, id: Int) { self.c = c; self.id = id }

    func send(_ d: Data, then: (() -> Void)? = nil) {
        c.send(content: d, completion: .contentProcessed { _ in then?() })
    }
    func reply(_ status: String, _ headers: [String: String] = [:], _ body: Data = Data()) {
        var h = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        for (k, v) in headers { h += "\(k): \(v)\r\n" }
        send(Data((h + "\r\n").utf8) + body) { self.c.cancel() }
    }

    func start() {
        c.stateUpdateHandler = { [weak self] s in
            if case .cancelled = s { self?.timer?.cancel() }
            if case .failed = s { self?.timer?.cancel() }
        }
        c.start(queue: q)
        read()
    }

    func read() {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] d, _, done, err in
            if let d { buf.append(d) }
            if ws { readFrames() } else { readRequest() }
            if done || err != nil {
                if ws { log("#\(id) socket closed") }
                timer?.cancel(); c.cancel(); return
            }
            read()
        }
    }

    func readRequest() {
        guard let end = buf.range(of: Data("\r\n\r\n".utf8)) else { return }
        let head = String(decoding: buf[..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        var headers: [String: String] = [:]
        for l in lines { if let i = l.firstIndex(of: ":") {
            headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
        let bodyLen = Int(headers["content-length"] ?? "0") ?? 0
        guard buf.count >= end.upperBound + bodyLen - buf.startIndex else { return }
        let body = buf.subdata(in: end.upperBound..<(end.upperBound + bodyLen))
        buf.removeSubrange(buf.startIndex..<(end.upperBound + bodyLen))
        guard first.count >= 2 else { return reply("400 Bad Request") }
        route(String(first[0]), String(first[1]), headers, body)
    }

    func route(_ method: String, _ target: String, _ h: [String: String], _ body: Data) {
        let path = String(target.split(separator: "?", maxSplits: 1).first ?? "")
        switch (method, path) {
        case ("GET", "/login"):
            let s = UUID().uuidString, t = UUID().uuidString
            sessions[s] = (t, false)
            log("#\(id) GET /login (new session)")
            reply("200 OK", ["Content-Type": "text/html", "Set-Cookie": "session=\(s); Path=/; HttpOnly"],
                  Data("<html><head><meta name=\"csrf-token\" content=\"\(t)\" /></head><body>stand-in</body></html>".utf8))
        case ("POST", "/api/auth"):
            guard let s = cookie(h), let known = sessions[s], h["x-csrftoken"] == known.csrf else {
                log("#\(id) POST /api/auth refused: CSRF session token is missing or wrong")
                return reply("400 Bad Request", ["Content-Type": "application/json"], Data(#"{"message":"CSRF"}"#.utf8))
            }
            let j = (try? JSONSerialization.jsonObject(with: body)) as? [String: String]
            let ok = j?["username"] == (user ?? j?["username"]) && j?["password"] == password && password != nil
            log("#\(id) POST /api/auth user=\(j?["username"] ?? "?") password=\(j?["password"] == nil ? "missing" : "(given)") -> \(ok ? "signed in" : "refused")")
            if ok { sessions[s]?.signedIn = true; reply("200 OK", ["Content-Type": "application/json"], Data("{}".utf8)) }
            else { reply("401 Unauthorized", ["Content-Type": "application/json"], Data(#"{"message":"Invalid username and password"}"#.utf8)) }
        case ("GET", "/stream"):
            guard signedIn(h) else { log("#\(id) GET /stream refused (no sign-in)"); return reply("401 Unauthorized") }
            log("#\(id) GET /stream (MJPEG)")
            send(Data("HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace;boundary=boundarydonotcross\r\nCache-Control: no-store\r\n\r\n".utf8))
            var n = 0
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now(), repeating: 0.5)
            t.setEventHandler { [weak self] in
                guard let self else { return }
                let j = picture(n); n += 1
                self.send(Data("--boundarydonotcross\r\nContent-Type: image/jpeg\r\nContent-Length: \(j.count)\r\n\r\n".utf8) + j + Data("\r\n".utf8))
            }
            timer = t; t.resume()
        case ("GET", "/socket.io/"):
            guard h["upgrade"]?.lowercased() == "websocket", let key = h["sec-websocket-key"] else {
                return reply("400 Bad Request")
            }
            let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
            send(Data("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n".utf8))
            ws = true
            let ok = signedIn(h)
            log("#\(id) socket opened (\(cookie(h) == nil ? "no cookie" : "with session cookie"); \(ok ? "signed in" : "not signed in"))")
            send(wsFrame(#"0{"sid":"standin\#(id)","upgrades":[],"pingInterval":5000,"pingTimeout":20000,"maxPayload":1000000}"#))
            authorised = ok
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now() + 5, repeating: 5)
            t.setEventHandler { [weak self] in self?.send(wsFrame("2")) }
            timer = t; t.resume()
            readFrames()
        default:
            log("#\(id) \(method) \(path) -> 404")
            reply("404 Not Found")
        }
    }

    var authorised = false

    func readFrames() {
        while let f = takeFrame(&buf) {
            switch f.opcode {
            case 8: log("#\(id) socket close frame"); c.cancel(); return
            case 9: send(wsFrame(String(decoding: f.payload, as: UTF8.self), opcode: 10))
            case 1: text(String(decoding: f.payload, as: UTF8.self))
            default: break
            }
        }
    }

    func text(_ s: String) {
        if s == "3" { return } // pong
        if s.hasPrefix("40") {
            if authorised { log("#\(id) namespace connect -> accepted"); send(wsFrame(#"40{"sid":"ns\#(id)"}"#)) }
            else { log("#\(id) namespace connect -> refused (44)"); send(wsFrame(#"44{"message":"Connection rejected by server"}"#)) }
            return
        }
        guard s.hasPrefix("42"), let a = try? JSONSerialization.jsonObject(with: Data(s.dropFirst(2).utf8)) as? [Any],
              let name = a.first as? String else { return log("#\(id) frame \(s)") }
        guard authorised else { return log("#\(id) event \(name) ignored: not signed in") }
        let p = a.count > 1 ? a[1] as? [String: Any] : nil
        switch name {
        case "keystroke":
            let mods = ["ctrlLeft", "ctrlRight", "shiftLeft", "shiftRight", "altLeft", "altRight", "metaLeft", "metaRight"]
                .filter { p?[$0] as? Bool == true }
            log("#\(id) keystroke code=\(p?["code"] ?? "?") mods=[\(mods.joined(separator: ","))]")
        case "mouse-event":
            let x = p?["relativeX"] as? Double ?? -1, y = p?["relativeY"] as? Double ?? -1
            let inRange = (0...1).contains(x) && (0...1).contains(y)
            log("#\(id) mouse-event buttons=\(p?["buttons"] ?? "?") x=\(String(format: "%.4f", x)) y=\(String(format: "%.4f", y)) wheelV=\(p?["verticalWheelDelta"] ?? "?") wheelH=\(p?["horizontalWheelDelta"] ?? "?")\(inRange ? "" : " OUT OF RANGE (device would refuse)")")
        case "keyRelease":
            log("#\(id) keyRelease")
        default:
            log("#\(id) event \(name) \(p ?? [:])")
        }
    }
}

import CryptoKit

var next = 0
var clients: [Int: Client] = [:]
let params = NWParameters.tcp
let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
listener.newConnectionHandler = { c in
    next += 1
    let cl = Client(c, id: next)
    clients[next] = cl
    cl.start()
}
listener.stateUpdateHandler = { s in if case .ready = s { log("stand-in listening on 127.0.0.1:\(port)\(password == nil ? " (no password)" : " (password set)")\(refuseAll ? " (refusing every session)" : "")") } }
listener.start(queue: q)
dispatchMain()
