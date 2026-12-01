import GlassActTransport
import Security
import SwiftUI
import WebKit
import XCTest
@testable import DuoDesktop

/// KVM step 2: a web console's own certificate (trusted one at a time, per computer, on this
/// iPhone only) and its standard sign-in challenge. One test per claim. The two certificates are made-up,
/// self-signed for 127.0.0.1 (public parts only; no keys here).
@MainActor
final class KVMTrustSignInTests: XCTestCase {
    static let certA = "MIICPTCCAeOgAwIBAgIJAJS6aNcXH2NKMAoGCCqGSM49BAMCMBoxGDAWBgNVBAMMD2NvbnNvbGUuaW52YWxpZDAeFw0yNjExMzAyMzI2NTBaFw0zNjExMjcyMzI2NTBaMBoxGDAWBgNVBAMMD2NvbnNvbGUuaW52YWxpZDCCAUswggEDBgcqhkjOPQIBMIH3AgEBMCwGByqGSM49AQECIQD/////AAAAAQAAAAAAAAAAAAAAAP///////////////zBbBCD/////AAAAAQAAAAAAAAAAAAAAAP///////////////AQgWsY12Ko6k+ez671VdpiGvGUdBrDMU7D2O848PifSYEsDFQDEnTYIhucEk2pmeOETnSa3gZ9+kARBBGsX0fLhLEJH+Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT+NC4v4af5uO5+tKfA+eFivOM1drMV7Oy7ZAaDe/UfUCIQD/////AAAAAP//////////vOb6racXnoTzucrC/GMlUQIBAQNCAATOIKbvmMzbOZCamznjdoCwyB++8w+2sPX5/ddgs+bWDwVWCLI4y0lp5ysAXHBKFcupKylzLQKFo0TTAIJemVE6ox4wHDAaBgNVHREEEzARhwR/AAABgglsb2NhbGhvc3QwCgYIKoZIzj0EAwIDSAAwRQIgWsgfNPIFolOulx8R4LoUj3Sb/MyKcoZ0AW65Fc+CSnUCIQCSwkEDX6uAuz6pIxG/AAR6HO5xcwptxdIAue1IAOkfcQ=="
    static let certB = "MIICPjCCAeOgAwIBAgIJALQewsfLYH0MMAoGCCqGSM49BAMCMBoxGDAWBgNVBAMMD2NvbnNvbGUuaW52YWxpZDAeFw0yNjExMzAyMzI2NTBaFw0zNjExMjcyMzI2NTBaMBoxGDAWBgNVBAMMD2NvbnNvbGUuaW52YWxpZDCCAUswggEDBgcqhkjOPQIBMIH3AgEBMCwGByqGSM49AQECIQD/////AAAAAQAAAAAAAAAAAAAAAP///////////////zBbBCD/////AAAAAQAAAAAAAAAAAAAAAP///////////////AQgWsY12Ko6k+ez671VdpiGvGUdBrDMU7D2O848PifSYEsDFQDEnTYIhucEk2pmeOETnSa3gZ9+kARBBGsX0fLhLEJH+Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT+NC4v4af5uO5+tKfA+eFivOM1drMV7Oy7ZAaDe/UfUCIQD/////AAAAAP//////////vOb6racXnoTzucrC/GMlUQIBAQNCAARp02CtLGzUfeUYDPY82WGiwejERJ6CyRGZBrtn8YgRwZxieqMtd1PuVnkQ//f4btz6J1eBMup9qQg4Yze4mO9cox4wHDAaBgNVHREEEzARhwR/AAABgglsb2NhbGhvc3QwCgYIKoZIzj0EAwIDSQAwRgIhAPnN/qabzH0yQ/HOrGBzHdifP6ge2MRGTsu8q9FxDqJDAiEA/o9c0N4CSlNY73ejrMoDtm9dwB37kyRuvwXtZcfUulc="

    private var defaults: UserDefaults!
    private var pins: WebConsolePinMemory!
    private var suite: String!
    private var dir: URL!

    override func setUp() async throws {
        suite = "KVMTrust-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        pins = WebConsolePinMemory()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }

    private func trust(_ b64: String) throws -> SecTrust {
        let cert = try XCTUnwrap(SecCertificateCreateWithData(nil, Data(base64Encoded: b64)! as CFData))
        var t: SecTrust?
        XCTAssertEqual(SecTrustCreateWithCertificates(cert, SecPolicyCreateSSL(true, "127.0.0.1" as CFString), &t), errSecSuccess)
        return try XCTUnwrap(t)
    }

    private final class Box {
        var state: WebConsolePage.LoadState = .loading
        var question: WebConsoleTrustQuestion?
    }

    private func coordinator(_ url: String = "https://127.0.0.1:8443/", id: String = "pc-1",
                             signIn: WebConsoleSignIn? = nil) -> (WebConsolePage.Coordinator, Box) {
        let box = Box()
        let c = WebConsolePage.Coordinator(
            url: URL(string: url)!, id: id, pins: pins, signIn: { _ in signIn },
            state: Binding(get: { box.state }, set: { box.state = $0 }), stopped: .constant(nil),
            question: Binding(get: { box.question }, set: { box.question = $0 }))
        return (c, box)
    }

    private final class Sender: NSObject, URLAuthenticationChallengeSender {
        func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
        func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
        func cancel(_ challenge: URLAuthenticationChallenge) {}
    }

    private func challenge(_ space: URLProtectionSpace, failures: Int = 0) -> URLAuthenticationChallenge {
        URLAuthenticationChallenge(protectionSpace: space, proposedCredential: nil, previousFailureCount: failures,
                                   failureResponse: nil, error: nil, sender: Sender())
    }

    /// First visit asks (not "changed"); trusting stores the pin; the same certificate then passes with no question.
    func testPinStoredAndSameCertificatePasses() throws {
        let t = try trust(Self.certA)
        let (c, box) = coordinator()
        let (d1, _) = c.serverTrustAnswer(t, systemTrusts: false)
        XCTAssertEqual(d1, .cancelAuthenticationChallenge)
        let q = try XCTUnwrap(box.question)
        XCTAssertFalse(q.changed)
        XCTAssertEqual(q.fingerprint.count, 64)
        XCTAssertEqual(q.subject, "console.invalid")
        // The screen's Trust button does exactly this.
        XCTAssertEqual(q.origin, "https://127.0.0.1:8443")
        pins.set(q.fingerprint, origin: q.origin, id: "pc-1")
        XCTAssertEqual(WebConsolePins.pin("pc-1", at: "https://127.0.0.1:8443", in: pins), q.fingerprint)

        let (c2, box2) = coordinator()
        let (d2, cred) = c2.serverTrustAnswer(t, systemTrusts: false)
        XCTAssertEqual(d2, .useCredential)
        XCTAssertNotNil(cred)
        XCTAssertNil(box2.question)
        // The pin is per computer: another computer at the same address still asks.
        let (c3, box3) = coordinator(id: "pc-2")
        XCTAssertEqual(c3.serverTrustAnswer(t, systemTrusts: false).0, .cancelAuthenticationChallenge)
        XCTAssertEqual(box3.question?.changed, false)
    }

    /// A different certificate after a pin stops and asks again, saying it changed; the old pin is not replaced until
    /// the person trusts the new one.
    func testChangedCertificateAsks() throws {
        let a = try trust(Self.certA), b = try trust(Self.certB)
        pins.set(WebConsolePins.fingerprint(a), origin: "https://127.0.0.1:8443", id: "pc-1")
        let (c, box) = coordinator()
        XCTAssertEqual(c.serverTrustAnswer(b, systemTrusts: false).0, .cancelAuthenticationChallenge)
        XCTAssertEqual(box.question?.changed, true)
        XCTAssertEqual(box.question?.fingerprint, WebConsolePins.fingerprint(b))
        XCTAssertEqual(pins.pin("pc-1")?.fingerprint, WebConsolePins.fingerprint(a))
        // Even a certificate the system would trust: with a pin saved, a different one asks (it changed).
        let (c2, box2) = coordinator()
        XCTAssertEqual(c2.serverTrustAnswer(b, systemTrusts: true).0, .cancelAuthenticationChallenge)
        XCTAssertEqual(box2.question?.changed, true)
    }

    /// Never a blanket accept: no pin and no system trust is never `.useCredential`. A saved pin wins over system
    /// trust: a different certificate asks even when the system trusts it. With no pin, system trust is the system's.
    func testNoBlanketAccept() {
        XCTAssertEqual(WebConsolePins.decide(systemTrusts: false, fingerprint: "AA", pin: nil), .ask(changed: false))
        XCTAssertEqual(WebConsolePins.decide(systemTrusts: false, fingerprint: nil, pin: "AA"), .system)
        XCTAssertEqual(WebConsolePins.decide(systemTrusts: true, fingerprint: "BB", pin: "AA"), .ask(changed: true))
        XCTAssertEqual(WebConsolePins.decide(systemTrusts: true, fingerprint: "BB", pin: nil), .system)
        XCTAssertEqual(WebConsolePins.decide(systemTrusts: false, fingerprint: "AA", pin: "AA"), .pinned)
        XCTAssertEqual(WebConsolePins.decide(systemTrusts: false, fingerprint: "BB", pin: "AA"), .ask(changed: true))
    }

    /// The origin rule holds through the trust and sign-in steps: a challenge from another host, port or scheme gets
    /// neither the pin nor the sign-in, only the system's handling.
    func testChallengesOffOriginGetNothing() throws {
        let t = try trust(Self.certA)
        pins.set(WebConsolePins.fingerprint(t), origin: "https://127.0.0.1:8443", id: "pc-1")
        let (c, box) = coordinator(signIn: WebConsoleSignIn(user: "example-user", password: "example-password"))
        for (host, port) in [("127.0.0.2", 8443), ("127.0.0.1", 9443)] {
            let s = URLProtectionSpace(host: host, port: port, protocol: "https", realm: "r",
                                       authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
            var got: (URLSession.AuthChallengeDisposition, URLCredential?)?
            c.webView(WKWebView(), didReceive: challenge(s)) { got = ($0, $1) }
            XCTAssertEqual(got?.0, .performDefaultHandling, "\(host):\(port)")
            XCTAssertNil(got?.1)
        }
        XCTAssertFalse(c.onOrigin(URLProtectionSpace(host: "127.0.0.1", port: 8443, protocol: "http", realm: nil,
                                                     authenticationMethod: NSURLAuthenticationMethodHTTPDigest)))
        XCTAssertTrue(c.onOrigin(URLProtectionSpace(host: "127.0.0.1", port: 8443, protocol: "https", realm: nil,
                                                    authenticationMethod: NSURLAuthenticationMethodServerTrust)))
        XCTAssertNil(box.question)
    }

    /// A Basic challenge on the console's origin is answered from the saved sign-in (the Keychain item's contents),
    /// once, for this load only; a second try is not answered again, and plain http is refused.
    func testBasicChallengeAnsweredFromSavedSignIn() throws {
        let saved = WebConsoleSignIn(user: "example-user", password: "example-password")
        let (c, box) = coordinator(signIn: saved)
        let s = URLProtectionSpace(host: "127.0.0.1", port: 8443, protocol: "https", realm: "console",
                                   authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        var got: (URLSession.AuthChallengeDisposition, URLCredential?)?
        c.webView(WKWebView(), didReceive: challenge(s)) { got = ($0, $1) }
        XCTAssertEqual(got?.0, .useCredential)
        XCTAssertEqual(got?.1?.user, "example-user")
        XCTAssertEqual(got?.1?.password, "example-password")
        XCTAssertEqual(got?.1?.persistence, URLCredential.Persistence.none)

        c.webView(WKWebView(), didReceive: challenge(s, failures: 1)) { got = ($0, $1) }
        XCTAssertEqual(got?.0, .cancelAuthenticationChallenge)
        guard case let .failed(why) = box.state else { return XCTFail("no words") }
        XCTAssertFalse(why.contains("example-password"))

        let (h, _) = coordinator("http://127.0.0.1:8080/", signIn: saved)
        let hs = URLProtectionSpace(host: "127.0.0.1", port: 8080, protocol: "http", realm: "console",
                                    authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        h.webView(WKWebView(), didReceive: challenge(hs)) { got = ($0, $1) }
        XCTAssertEqual(got?.0, .cancelAuthenticationChallenge)
        XCTAssertNil(got?.1)
    }

    /// The real Keychain item is what answers: saved with `WebConsoleSignIns`, read back by the screen's closure.
    func testSignInComesFromTheKeychainItem() throws {
        let id = "kvm-test-\(UUID().uuidString)"
        let here = "https://127.0.0.1:8443"
        WebConsoleSignIns.shared.set(WebConsoleSignIn(user: "example-user", password: "example-password"), id: id, origin: here)
        defer { WebConsoleSignIns.shared.set(nil, id: id, origin: nil) }
        try XCTSkipIf(WebConsoleSignIns.shared.stored(id) == nil,
                      "this unsigned simulator build has no Keychain access (errSecMissingEntitlement)")
        XCTAssertNil(WebConsoleSignIns.shared.signIn(id, at: "https://127.0.0.2:8443"))
        let (c, _) = coordinator(id: id, signIn: WebConsoleSignIns.shared.signIn(id, at: here))
        let s = URLProtectionSpace(host: "127.0.0.1", port: 8443, protocol: "https", realm: nil,
                                   authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        XCTAssertEqual(c.signInAnswer(s, failures: 0).1?.password, "example-password")
    }

    /// Removing the KVM, or the computer, forgets the pin; so does another iPhone taking the KVM away.
    func testPinForgottenOnRemoval() throws {
        let store = MacStore(url: dir.appendingPathComponent("list.json"), defaults: defaults,
                             knownHosts: KnownHosts(url: dir.appendingPathComponent("kh")), pins: pins)
        for (id, port) in [("pc-1", 8443), ("pc-2", 9443)] {
            var e = MacEntry(name: id)
            e.id = id
            e.set(.tailscale, "\(id).example.invalid")
            e.terminal = true
            e.sshUser = "me"
            e.jetkvm = true
            e.kvmType = .webConsole
            e.kvmWebAddress = "https://127.0.0.1:\(port)/"
            store.add(e)
        }
        XCTAssertNotNil(store.entry("pc-1")); XCTAssertNotNil(store.entry("pc-2"))
        pins.set("AA", origin: "https://127.0.0.1:8443", id: "pc-1")
        pins.set("BB", origin: "https://127.0.0.1:9443", id: "pc-2")
        _ = store.removeWay(.jetkvm, from: "pc-1")
        XCTAssertNil(pins.pin("pc-1"))
        XCTAssertNotNil(store.entry("pc-1"), "the computer stays with its Terminal")
        store.remove("pc-2")
        XCTAssertNil(pins.pin("pc-2"))
    }

    /// The pin is never on the computer's entry, its saved list or its sync record.
    func testPinNeverInSync() throws {
        var e = MacEntry(name: "Rack")
        e.jetkvm = true
        e.kvmType = .webConsole
        e.kvmWebAddress = "https://127.0.0.1:8443/"
        let fp = WebConsolePins.fingerprint(Data(base64Encoded: Self.certA)!)
        pins.set(fp, origin: e.kvmWebOrigin, id: e.id)
        let blobs = [try JSONEncoder().encode(e), try JSONEncoder().encode(SyncedKVM(e)),
                     try JSONEncoder().encode(SyncedComputer(e))]
        for b in blobs {
            let text = String(decoding: b, as: UTF8.self)
            XCTAssertFalse(text.contains(fp), text)
            XCTAssertFalse(text.localizedCaseInsensitiveContains("pin"), text)
        }
    }

    /// Changing the console's address to another origin, here or by sync, carries neither the saved sign-in nor the
    /// pin to it: through the store and the screen's own challenge path. A path-only change keeps both.
    func testChangedOriginGetsNeitherSignInNorPin() throws {
        let store = MacStore(url: dir.appendingPathComponent("list.json"), defaults: defaults,
                             knownHosts: KnownHosts(url: dir.appendingPathComponent("kh")), pins: pins)
        var e = MacEntry(name: "Rack")
        e.jetkvm = true
        e.kvmType = .webConsole
        e.kvmWebAddress = "https://127.0.0.1:8443/"
        store.add(e)
        let a = try trust(Self.certA)
        let old = try XCTUnwrap(store.entry(e.id)?.kvmWebOrigin)
        XCTAssertEqual(old, "https://127.0.0.1:8443")
        // Trusted and signed in at the old origin (as the Trust button and the settings page save them).
        store.pins.set(WebConsolePins.fingerprint(a), origin: old, id: e.id)
        let saved = WebConsoleSignIns.Stored(user: "example-user", password: "example-password", origin: old)

        // What the screen builds from the entry as it is now.
        func screen() throws -> (WebConsolePage.Coordinator, Box, URLProtectionSpace) {
            let cur = try XCTUnwrap(store.entry(e.id))
            let url = try XCTUnwrap(cur.kvmWebURL)
            let box = Box()
            let c = WebConsolePage.Coordinator(
                url: url, id: e.id, pins: store.pins, signIn: { WebConsoleSignIns.signIn(saved, at: $0) },
                state: Binding(get: { box.state }, set: { box.state = $0 }), stopped: .constant(nil),
                question: Binding(get: { box.question }, set: { box.question = $0 }))
            let s = URLProtectionSpace(host: url.host()!, port: url.port ?? 443, protocol: "https", realm: "console",
                                       authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
            return (c, box, s)
        }

        // Path only: both still used.
        store.update(e.id) { $0.kvmWebAddress = "https://127.0.0.1:8443/console/" }
        var (c, box, s) = try screen()
        var got: (URLSession.AuthChallengeDisposition, URLCredential?)?
        c.webView(WKWebView(), didReceive: challenge(s)) { got = ($0, $1) }
        XCTAssertEqual(got?.1?.password, "example-password")
        XCTAssertEqual(c.serverTrustAnswer(a, systemTrusts: false).0, .useCredential)

        // Another origin, edited here: no sign-in sent, and even the same certificate asks again (not "changed").
        store.update(e.id) { $0.kvmWebAddress = "https://127.0.0.2:8443/" }
        (c, box, s) = try screen()
        got = nil
        c.webView(WKWebView(), didReceive: challenge(s)) { got = ($0, $1) }
        XCTAssertEqual(got?.0, .cancelAuthenticationChallenge)
        XCTAssertNil(got?.1)
        XCTAssertEqual(c.serverTrustAnswer(a, systemTrusts: false).0, .cancelAuthenticationChallenge)
        XCTAssertEqual(box.question?.changed, false)
        XCTAssertEqual(box.question?.origin, "https://127.0.0.2:8443")

        // Another origin, arriving by sync: the same.
        var remote = try XCTUnwrap(store.entry(e.id))
        remote.kvmWebAddress = "https://127.0.0.3:8443/"
        store.applyRemote(e.id, SyncedComputer(remote), editedAt: Date())
        XCTAssertEqual(store.entry(e.id)?.kvmWebAddress, "https://127.0.0.3:8443/")
        (c, box, s) = try screen()
        got = nil
        c.webView(WKWebView(), didReceive: challenge(s)) { got = ($0, $1) }
        XCTAssertNil(got?.1)
        XCTAssertEqual(c.serverTrustAnswer(a, systemTrusts: false).0, .cancelAuthenticationChallenge)

        // Back at the approved origin, both are used again: they were kept for it, never moved.
        store.update(e.id) { $0.kvmWebAddress = "https://127.0.0.1:8443/" }
        (c, box, s) = try screen()
        c.webView(WKWebView(), didReceive: challenge(s)) { got = ($0, $1) }
        XCTAssertEqual(got?.1?.user, "example-user")
        XCTAssertEqual(c.serverTrustAnswer(a, systemTrusts: false).0, .useCredential)
    }

    /// A pin kept in UserDefaults by an earlier build moves to the pin store once, bound to the computer's address
    /// then, and is removed from UserDefaults.
    func testOldPinMovesOutOfUserDefaults() throws {
        let list = dir.appendingPathComponent("list.json")
        var e = MacEntry(name: "Rack")
        e.jetkvm = true
        e.kvmType = .webConsole
        e.kvmWebAddress = "https://127.0.0.1:8443/"
        try JSONEncoder().encode([e]).write(to: list)
        defaults.set("AA", forKey: WebConsolePins.legacyKey(e.id))
        defaults.set("BB", forKey: WebConsolePins.legacyKey("gone"))
        let store = MacStore(url: list, defaults: defaults, knownHosts: KnownHosts(url: dir.appendingPathComponent("kh")),
                             pins: pins)
        XCTAssertEqual(WebConsolePins.pin(e.id, at: "https://127.0.0.1:8443", in: store.pins), "AA")
        XCTAssertNil(defaults.object(forKey: WebConsolePins.legacyKey(e.id)))
        XCTAssertNil(defaults.object(forKey: WebConsolePins.legacyKey("gone")))
        XCTAssertNil(pins.pin("gone"))
    }

    /// The session's view switch offers a web console where it offers a JetKVM.
    func testViewSwitchOffersWebConsole() {
        var e = MacEntry(name: "Rack")
        e.jetkvm = true
        e.kvmType = .webConsole
        e.kvmWebAddress = "https://127.0.0.1:8443/"
        #if DUO_JETKVM
        XCTAssertTrue(SessionView.choices(for: e, normalPhone: false).contains(.jetkvm))
        #endif
        XCTAssertTrue(ComputerNav.others(e, than: .screenSharing).contains(.jetkvm) || !WayIn.inThisBuild.contains(.jetkvm))
    }

    /// Fit: laid out as on a computer, fitted, pinch to zoom always on.
    func testFitConfiguration() {
        let c = WebConsolePage.configuration()
        XCTAssertEqual(c.defaultWebpagePreferences.preferredContentMode, .desktop)
        XCTAssertTrue(c.ignoresViewportScaleLimits)
        XCTAssertFalse(c.websiteDataStore.isPersistent)
    }
}
