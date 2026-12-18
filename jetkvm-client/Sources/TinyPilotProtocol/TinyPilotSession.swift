import Foundation
import JetKVMProtocol

// A TinyPilot session: sign-in, the Socket.IO control channel and the MJPEG picture, all on one origin.
//
// Facts (TinyPilot's MIT source, read for pass 1; see the result file for paths):
// - Sign-in: `GET /login` gives the session cookie and a CSRF token (`<meta name="csrf-token" content="…">`);
//   `POST /api/auth` with `{"username","password"}` and the header `X-CSRFToken` signs the session in.
// - The socket: Engine.IO 4 over WebSocket at `/socket.io/?EIO=4&transport=websocket`, carrying the cookie. The
//   server refuses the namespace ("44") when the session is not signed in, and checks it again every 10 seconds.
// - The picture: `/stream`, multipart MJPEG.
//
// Rules kept here: one origin only (scheme, host, port of the address); no redirect is followed; the sign-in is sent
// only after the origin's certificate passed the caller's check (`trust`), so only to the pinned origin; the cookie
// lives in this session's memory only (an ephemeral URLSession), never on disk.
public final class TinyPilotSession: NSObject, URLSessionDataDelegate, URLSessionWebSocketDelegate, @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case idle, connecting, connected
        case reconnecting(attempt: Int)
        /// Stopped for good: the device refused the session (sign-in wrong or missing) or the caller stopped it.
        case stopped(String)
    }

    public struct SignIn: Sendable { public var user: String; public var password: String
        public init(user: String, password: String) { self.user = user; self.password = password } }

    /// The address's origin. Everything this session asks for is on it.
    public let origin: URL
    private let signIn: SignIn?
    /// The caller's certificate decision for this origin (the app's pin, before the system's trust). Called only
    /// for https.
    private let trust: (SecTrust) -> Bool

    public var onState: ((State) -> Void)?
    public var onPicture: ((Data) -> Void)?

    private let queue = DispatchQueue(label: "tinypilot.session")
    private var url: URLSession!
    private var socket: URLSessionWebSocketTask?
    private var stream: URLSessionDataTask?
    private var splitter = MJPEGSplitter()
    private var state: State = .idle { didSet { if state != oldValue { let s = state; onState?(s) } } }
    private var attempt = 0
    private var stopped = false
    private var namespaceOpen = false

    /// `address`: what the person typed (scheme, host, optional port). A sign-in or path in it is ignored.
    public init?(address: URL, signIn: SignIn?, trust: @escaping (SecTrust) -> Bool) {
        guard var c = URLComponents(url: address, resolvingAgainstBaseURL: false),
              let s = c.scheme?.lowercased(), s == "http" || s == "https", c.host?.isEmpty == false else { return nil }
        c.user = nil; c.password = nil; c.path = ""; c.query = nil; c.fragment = nil; c.scheme = s
        guard let o = c.url else { return nil }
        origin = o
        self.signIn = signIn
        self.trust = trust
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieAcceptPolicy = .always
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let q = OperationQueue(); q.underlyingQueue = queue; q.maxConcurrentOperationCount = 1
        url = URLSession(configuration: cfg, delegate: self, delegateQueue: q)
    }

    public func start() { queue.async { self.stopped = false; self.attempt = 0; self.connect() } }

    public func stop() {
        queue.async {
            self.stopped = true
            self.socket?.cancel(with: .normalClosure, reason: nil); self.socket = nil
            self.stream?.cancel(); self.stream = nil
            self.state = .stopped("Stopped")
        }
    }

    /// Sends one control message, only while the channel is open (dropped otherwise, as the page does).
    public func send(_ m: TinyPilotWire.Message) {
        queue.async {
            guard self.namespaceOpen, let s = self.socket else { return }
            s.send(.string(m.frame)) { _ in }
        }
    }

    public func send(_ ms: [TinyPilotWire.Message]) { ms.forEach(send) }

    // MARK: - Connecting

    private func endpoint(_ path: String, query: String? = nil, ws: Bool = false) -> URL {
        var c = URLComponents(url: origin, resolvingAgainstBaseURL: false)!
        c.path = path
        c.percentEncodedQuery = query
        if ws { c.scheme = c.scheme == "https" ? "wss" : "ws" }
        return c.url!
    }

    private func connect() {
        guard !stopped else { return }
        state = attempt == 0 ? .connecting : .reconnecting(attempt: attempt)
        namespaceOpen = false
        if let signIn { signInThenOpen(signIn) } else { openSocket() }
    }

    private func signInThenOpen(_ s: SignIn) {
        url.dataTask(with: endpoint("/login")) { [weak self] data, resp, err in
            guard let self, !self.stopped else { return }
            guard err == nil, (resp as? HTTPURLResponse)?.statusCode == 200, let data,
                  let token = Self.csrfToken(String(decoding: data, as: UTF8.self)) else { return self.retry() }
            var r = URLRequest(url: self.endpoint("/api/auth"))
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.setValue(token, forHTTPHeaderField: "X-CSRFToken")
            r.setValue(self.origin.absoluteString, forHTTPHeaderField: "Origin")
            r.httpBody = try? JSONSerialization.data(withJSONObject: ["username": s.user, "password": s.password])
            self.url.dataTask(with: r) { [weak self] _, resp, err in
                guard let self, !self.stopped else { return }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200 { self.openSocket() }
                else if code == 401 || code == 400 { self.end("The TinyPilot refused the sign-in.") }
                else { self.retry() }
            }.resume()
        }.resume()
    }

    /// The CSRF token in the sign-in page's `<meta name="csrf-token" content="…">`.
    public static func csrfToken(_ html: String) -> String? {
        guard let m = html.range(of: #"name=['"]csrf-token['"][^>]*content=['"]([^'"]+)['"]"#, options: .regularExpression)
        else { return nil }
        let tag = String(html[m])
        guard let c = tag.range(of: #"content=['"]"#, options: .regularExpression) else { return nil }
        return String(tag[c.upperBound...].prefix { $0 != "\"" && $0 != "'" })
    }

    private func openSocket() {
        guard !stopped else { return }
        var r = URLRequest(url: endpoint("/socket.io/", query: "EIO=4&transport=websocket", ws: true))
        r.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
        if let cookies = url.configuration.httpCookieStorage?.cookies(for: origin), !cookies.isEmpty {
            HTTPCookie.requestHeaderFields(with: cookies).forEach { r.setValue($1, forHTTPHeaderField: $0) }
        }
        let t = url.webSocketTask(with: r)
        socket = t
        t.resume()
        receive(t)
        if stream == nil { openPicture() }
    }

    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            guard let self, t === self.socket else { return }
            switch result {
            case .failure: self.dropped()
            case .success(let m):
                if case .string(let s) = m { self.handle(s, t) }
                if t === self.socket { self.receive(t) }
            }
        }
    }

    private func handle(_ frame: String, _ t: URLSessionWebSocketTask) {
        switch TinyPilotWire.parse(frame) {
        case .open: t.send(.string(TinyPilotWire.namespaceConnect)) { _ in }
        case .connected: namespaceOpen = true; attempt = 0; state = .connected
        case .refused: end(signIn == nil ? "The TinyPilot needs a sign-in." : "The TinyPilot refused the session.")
        case .ping: t.send(.string(TinyPilotWire.pong)) { _ in }
        case .close: dropped()
        case .other: break
        }
    }

    private func dropped() {
        socket?.cancel(); socket = nil; namespaceOpen = false
        retry()
    }

    private func retry() {
        guard !stopped else { return }
        attempt += 1
        state = .reconnecting(attempt: attempt)
        let wait = min(10.0, pow(2.0, Double(min(attempt, 4) - 1)))
        queue.asyncAfter(deadline: .now() + wait) { [weak self] in self?.connect() }
    }

    private func end(_ why: String) {
        stopped = true
        socket?.cancel(with: .normalClosure, reason: nil); socket = nil
        stream?.cancel(); stream = nil
        namespaceOpen = false
        state = .stopped(why)
    }

    // MARK: - The picture

    private func openPicture() {
        splitter = MJPEGSplitter()
        let t = url.dataTask(with: endpoint("/stream"))
        stream = t
        t.resume()
    }

    public func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive d: Data) {
        guard t === stream else { return }
        for f in splitter.append(d) { onPicture?(f) }
    }

    public func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError e: Error?) {
        guard t === stream else { return }
        stream = nil
        guard !stopped else { return }
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !self.stopped, self.stream == nil else { return }
            self.openPicture()
        }
    }

    // MARK: - The origin boundary

    /// No redirect is followed: everything stays on the typed origin.
    public func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse,
                           newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    /// A certificate is accepted only for this origin's host and port, and only when the caller's check passes.
    /// Any other challenge (HTTP sign-in prompts included) is refused: the sign-in goes only in `POST /api/auth`.
    public func urlSession(_ s: URLSession, task: URLSessionTask, didReceive c: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let p = c.protectionSpace
        let port = origin.port ?? (origin.scheme == "https" ? 443 : 80)
        guard p.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              p.host.lowercased() == origin.host?.lowercased(), p.port == port,
              let t = p.serverTrust, trust(t)
        else { return completionHandler(.cancelAuthenticationChallenge, nil) }
        completionHandler(.useCredential, URLCredential(trust: t))
    }
}
