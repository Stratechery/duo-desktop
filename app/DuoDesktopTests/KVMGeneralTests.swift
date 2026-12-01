import GlassActTransport
import Network
import SwiftUI
import WebKit
import XCTest
@testable import DuoDesktop

/// The KVM as a kind with types (JetKVM, web console). One test per claim.
@MainActor
final class KVMGeneralTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("KVMGeneral-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func store(_ json: String) throws -> MacStore {
        let url = dir.appendingPathComponent("macs.json")
        try Data(json.utf8).write(to: url)
        return MacStore(url: url, defaults: UserDefaults(suiteName: "KVMGeneral-\(UUID().uuidString)")!,
                        knownHosts: KnownHosts(url: dir.appendingPathComponent("known_hosts")))
    }

    // MARK: Migration: saved JetKVMs keep working with no action

    /// Real saved shapes (as earlier builds wrote them: a Mac with a JetKVM, a JetKVM-only computer from Add Computer,
    /// a JetKVM switched off): they read as JetKVM, open exactly as before, and are written back without a type.
    func testSavedJetKVMShapesReadAsJetKVMUnchanged() throws {
        let s = try store(#"""
        [{"id":"M1","name":"Mac","tailscale":"mac","port":4433,"key":"AB12","layout":"standard","jetkvm":true,"jetkvmAddress":"kvm-one.local"},
         {"id":"K1","name":"Box","port":4433,"layout":"standard","screenSharing":false,"terminal":false,"jetkvm":true,"jetkvmAddress":"http://10.0.0.9/","jetkvmPassword":true,"opensIn":"jetkvm"},
         {"id":"M2","name":"Off","home":"off.local","port":4433,"layout":"standard","jetkvm":false,"jetkvmAddress":"kvm-two.local"}]
        """#)
        let mac = try XCTUnwrap(s.entry("M1")), box = try XCTUnwrap(s.entry("K1")), off = try XCTUnwrap(s.entry("M2"))
        XCTAssertNil(mac.kvmType)
        XCTAssertEqual(mac.kvm, .jetkvm)
        XCTAssertTrue(mac.hasJetKVM && mac.hasKVM)
        XCTAssertEqual(box.jetkvmHost, "10.0.0.9")
        XCTAssertEqual(box.waysIn, [.jetkvm])
        XCTAssertEqual(box.defaultWay, .jetkvm)
        XCTAssertEqual(box.symbol(.jetkvm), "mediastick")
        XCTAssertFalse(off.hasKVM)
        XCTAssertEqual(ComputerReach.target(box, .jetkvm)?.port, 80)
        // Written back: no new keys for a computer whose KVM type was never chosen.
        s.update("M1") { $0.name = "Mac 2" }
        let saved = try String(contentsOf: dir.appendingPathComponent("macs.json"), encoding: .utf8)
        XCTAssertFalse(saved.contains("kvmType"))
        XCTAssertFalse(saved.contains("kvmWeb"))
    }

    /// Sync of a JetKVM saved before types sends exactly today's fields: no `kvm` record field (a new CloudKit field
    /// needs the production schema; today's records must not need it).
    func testSyncOfSavedJetKVMHasNoNewField() throws {
        var e = MacEntry(name: "Box")
        e.jetkvm = true
        e.jetkvmAddress = "kvm.local"
        let c = SyncedComputer(e)
        XCTAssertNil(c.kvm)
        let fields = try XCTUnwrap(CloudComputerSync.fields(CloudComputer(editedAt: Date(), computer: c)))
        XCTAssertNil(fields[CloudComputerSync.kvmField])
        // And a record an older build made (no kvm field) leaves this iPhone's web console as it is.
        var mine = MacEntry(name: "Box")
        mine.kvmType = .webConsole
        mine.kvmWebAddress = "https://console.local"
        c.apply(to: &mine)
        XCTAssertEqual(mine.kvm, .webConsole)
        XCTAssertEqual(mine.kvmWebAddress, "https://console.local")
    }

    // MARK: Web console

    func testWebConsoleAddressRules() {
        XCTAssertEqual(MacEntry.webConsoleURL("console.local")?.absoluteString, "https://console.local")
        XCTAssertEqual(MacEntry.webConsoleURL(" http://pilot.local:8080 ")?.port, 8080)
        XCTAssertNil(MacEntry.webConsoleURL(""))
        XCTAssertNil(MacEntry.webConsoleURL("ftp://x.local"))
        XCTAssertNil(MacEntry.webConsoleURL("a b"))
        XCTAssertNotNil(WebConsoleFields.problem(""))
        XCTAssertNil(WebConsoleFields.problem("console.local"))
    }

    func testWebConsoleIsTheKVMWayInWithItsOwnTargetAndIcon() {
        var e = MacEntry(name: "Server")
        e.screenSharing = false
        e.jetkvm = true
        e.kvmType = .webConsole
        e.kvmWebAddress = "https://console.local:8443/ui"
        e.kvmWebKind = .tinyPilot
        XCTAssertTrue(e.hasKVM)
        XCTAssertFalse(e.hasJetKVM, "a web console is never opened as a JetKVM")
        XCTAssertEqual(e.waysIn, [.jetkvm])
        XCTAssertEqual(ComputerReach.target(e, .jetkvm)?.host, "console.local")
        XCTAssertEqual(ComputerReach.target(e, .jetkvm)?.port, 8443)
        XCTAssertEqual(e.symbol(.jetkvm), KVMType.webConsole.symbol)
        XCTAssertEqual(e.kvmWords, "TinyPilot")
        XCTAssertFalse(JetKVMSettings.offered(e), "the session's view switch offers a JetKVM only")
        e.kvmWebAddress = "http://console.local"
        XCTAssertEqual(ComputerReach.target(e, .jetkvm)?.port, 80)
    }

    /// Switching type keeps both types' fields; Remove KVM keeps the typed fields too, as the JetKVM's always did.
    func testTypeSwitchKeepsFields() {
        var e = MacEntry(name: "Both")
        e.jetkvm = true
        e.jetkvmAddress = "kvm.local"
        e.kvmType = .webConsole
        e.kvmWebAddress = "console.local"
        e.kvmType = .jetkvm
        XCTAssertTrue(e.hasJetKVM)
        XCTAssertEqual(e.kvmWebAddress, "console.local")
        let r = e.removing(.jetkvm)
        XCTAssertFalse(r.hasKVM)
        XCTAssertEqual(r.kvmWebAddress, "console.local")
    }

    /// The web console's type and fields sync in their own field; the user name and password never do, only the yes/no.
    func testWebConsoleSyncRoundTrip() throws {
        var e = MacEntry(name: "Server")
        e.jetkvm = true
        e.kvmType = .webConsole
        e.kvmWebAddress = "https://console.local"
        e.kvmWebKind = .builtIn
        e.kvmWebSignIn = true
        let c = SyncedComputer(e)
        let fields = try XCTUnwrap(CloudComputerSync.fields(CloudComputer(editedAt: Date(), computer: c)))
        let payload = String(decoding: try XCTUnwrap(fields[CloudComputerSync.payloadField]), as: UTF8.self)
        XCTAssertFalse(payload.contains("console.local"), "only in its own field, so older builds leave it")
        let kvm = String(decoding: try XCTUnwrap(fields[CloudComputerSync.kvmField]), as: UTF8.self)
        XCTAssertFalse(kvm.lowercased().contains("password\""))
        let back = try XCTUnwrap(CloudComputerSync.decode(fields.mapValues { Optional($0) }))
        var other = MacEntry(name: "")
        try XCTUnwrap(back.computer).apply(to: &other)
        XCTAssertEqual(other.kvm, .webConsole)
        XCTAssertEqual(other.kvmWebKind, .builtIn)
        XCTAssertEqual(other.kvmWebSignIn, true)
        XCTAssertTrue(other.hasKVM)
    }

    // MARK: No user name or password in an address (review finding 1)

    private let fakeCredAddress = "https://example-user:example-password@console.invalid/"

    /// Add and the ⓘ page refuse it, and the words never repeat it.
    func testAddressWithSignInIsRefusedWithoutEcho() {
        XCTAssertNil(MacEntry.webConsoleURL(fakeCredAddress))
        XCTAssertNil(MacEntry.webConsoleURL("example-user@console.invalid"))
        XCTAssertTrue(MacEntry.webAddressHasSignIn("example-user:example-password@console.invalid"))
        XCTAssertFalse(MacEntry.webAddressHasSignIn("https://console.invalid:8443/ui?next=a@b"))
        let p = try? XCTUnwrap(WebConsoleFields.problem(fakeCredAddress))
        XCTAssertNotNil(p)
        XCTAssertFalse(p!.contains("example-password") || p!.contains("example-user") || p!.contains("console.invalid"))
        var e = MacEntry(name: "Server")
        e.jetkvm = true
        e.kvmType = .webConsole
        e.kvmWebAddress = fakeCredAddress
        XCTAssertFalse(e.hasKVM, "never opened")
    }

    /// A saved list (an older build or a hand-made import) with such an address loads without it and is written back
    /// without it; a change through the store cannot put one back.
    func testSavedAddressWithSignInIsStrippedOnDisk() throws {
        let s = try store(#"""
        [{"id":"W1","name":"Server","port":4433,"layout":"standard","screenSharing":false,"terminal":false,"jetkvm":true,"kvmType":"webConsole","kvmWebAddress":"https://example-user:example-password@console.invalid/ui"}]
        """#)
        let file = dir.appendingPathComponent("macs.json")
        XCTAssertEqual(s.entry("W1")?.kvmWebAddress, "https://console.invalid/ui")
        var saved = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(saved.contains("example-password") || saved.contains("example-user"))
        s.update("W1") { $0.kvmWebAddress = self.fakeCredAddress }
        saved = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(saved.contains("example-password") || saved.contains("example-user"))
        XCTAssertEqual(s.entry("W1")?.kvmWebAddress, "https://console.invalid/")
    }

    /// Never sent, and never taken from a record that carries one.
    func testAddressWithSignInNeverSyncs() throws {
        var e = MacEntry(name: "Server")
        e.jetkvm = true
        e.kvmType = .webConsole
        e.kvmWebAddress = fakeCredAddress
        let fields = try XCTUnwrap(CloudComputerSync.fields(CloudComputer(editedAt: Date(), computer: SyncedComputer(e))))
        for (_, v) in fields {
            let text = String(decoding: v, as: UTF8.self)
            XCTAssertFalse(text.contains("example-password") || text.contains("example-user"))
        }
        // A record from elsewhere carrying one.
        let incoming = try JSONDecoder().decode(SyncedKVM.self, from: Data(#"{"type":"webConsole","address":"https://example-user:example-password@console.invalid/","kind":"other"}"#.utf8))
        var mine = MacEntry(name: "Server")
        incoming.apply(to: &mine)
        XCTAssertEqual(mine.kvmWebAddress, "https://console.invalid/")
    }

    // MARK: The web console screen stays on the typed origin (review finding 2)

    func testOriginRules() throws {
        let o = try XCTUnwrap(WebConsoleOrigin(URL(string: "https://console.invalid/ui")!))
        XCTAssertTrue(o.allows(URL(string: "https://console.invalid/other/path?x=1")!))
        XCTAssertTrue(o.allows(URL(string: "https://CONSOLE.invalid:443/")!))
        XCTAssertFalse(o.allows(URL(string: "https://console.invalid:8443/")!))
        XCTAssertFalse(o.allows(URL(string: "http://console.invalid/")!), "never down to http")
        XCTAssertFalse(o.allows(URL(string: "https://elsewhere.invalid/")!))
        XCTAssertFalse(o.allows(URL(string: "javascript:alert(1)")!))
        let h = try XCTUnwrap(WebConsoleOrigin(URL(string: "http://pilot.invalid/")!))
        XCTAssertTrue(h.allows(URL(string: "https://pilot.invalid/")!), "the http-to-https upgrade")
        XCTAssertFalse(h.allows(URL(string: "https://other.invalid/")!))
        XCTAssertEqual(WebConsoleOrigin.shown(URL(string: "https://u:p@away.invalid/x?token=1")!), "https://away.invalid/x")
    }

    #if DUO_JETKVM
    /// Against two local servers (two origins): a same-origin path opens; a redirect to the other origin is stopped,
    /// named, and the other server is never asked.
    func testWebViewStaysOnOriginAgainstLocalFixtures() async throws {
        let away = try await LocalPages.start { _ in (200, [:], "<html><body>away</body></html>") }
        let awayURL = "http://127.0.0.1:\(away.port)/landing"
        let home = try await LocalPages.start { path in
            switch path {
            case "/redirect": (302, ["Location": awayURL], "")
            default: (200, [:], "<html><body>home \(path)</body></html>")
            }
        }
        defer { home.stop(); away.stop() }

        // Same-origin path.
        let start = URL(string: "http://127.0.0.1:\(home.port)/ui/start")!
        let page = WebPageDriver(url: start)
        try await page.load(start)
        XCTAssertEqual(page.state, .loaded)
        try await page.load(URL(string: "http://127.0.0.1:\(home.port)/ui/second")!)
        XCTAssertEqual(page.state, .loaded)
        XCTAssertEqual(page.web.url?.path, "/ui/second")
        XCTAssertTrue(page.coordinator.stops.isEmpty)

        // Cross-origin redirect: stopped, shown, never reached.
        try await page.load(URL(string: "http://127.0.0.1:\(home.port)/redirect")!)
        XCTAssertEqual(page.coordinator.stops.last?.absoluteString, awayURL)
        XCTAssertEqual(page.stopped?.absoluteString, awayURL, "the screen is told the real destination")
        XCTAssertEqual(page.web.url?.path, "/ui/second", "the console page stays")
        XCTAssertEqual(away.hits, 0, "the other origin was never asked")
    }
    #endif

    /// Set up on another iPhone with a sign-in this one lacks: gray, "needs setting up here", as a JetKVM password.
    func testWebConsoleSignInMissingHereNeedsSetUp() {
        final class NoSecrets: DeviceSecretKeeping {
            func hasJetKVMPassword(_ id: String) -> Bool { false }
            func deleteJetKVMPassword(_ id: String) {}
        }
        var e = MacEntry(name: "Server")
        e.screenSharing = false
        e.jetkvm = true
        e.kvmType = .webConsole
        e.kvmWebAddress = "console.local"
        e.kvmWebSignIn = true
        guard WayIn.inThisBuild.contains(.jetkvm) else { return }
        XCTAssertEqual(WayLook.of(e, .jetkvm, mac: nil, reach: ComputerReach(), secrets: NoSecrets()), .needsSetUpHere)
        e.kvmWebSignIn = false
        XCTAssertNotEqual(WayLook.of(e, .jetkvm, mac: nil, reach: ComputerReach(), secrets: NoSecrets()), .needsSetUpHere)
    }

    // MARK: Wording

    /// The button, the connection kind, Add Computer's choice, the view and the removal words say KVM; "JetKVM" is
    /// only the type's own name.
    func testWordingSaysKVM() {
        XCTAssertEqual(WayIn.jetkvm.label, "KVM")
        XCTAssertEqual(AddWay.jetkvm.label, "KVM")
        XCTAssertEqual(WayIn.jetkvm.openLabel("Box"), "Open Box in KVM")
        XCTAssertEqual(WayIn.jetkvm.insteadTitle, "Open in KVM Instead")
        XCTAssertTrue(AddComputerSheet.footer(.jetkvm).hasPrefix("KVM:"))
        XCTAssertFalse(ComputerSettingsScreen.removeWayMessage(.jetkvm, name: "Box").contains("JetKVM"))
        XCTAssertEqual(KVMType.jetkvm.label, "JetKVM")
        XCTAssertEqual(KVMType.webConsole.label, "Web Console")
        XCTAssertEqual(WebConsoleKind.allCases.map(\.label), ["Built-in console", "TinyPilot", "Other"])
        #if DUO_JETKVM
        XCTAssertEqual(SessionView.jetkvm.title, "KVM")
        #endif
    }
}

#if DUO_JETKVM
/// A tiny local web server for the origin tests: one fixed answer per path, counted.
final class LocalPages: @unchecked Sendable {
    typealias Answer = (status: Int, headers: [String: String], body: String)
    private let listener: NWListener
    private let answer: (String) -> Answer
    private let lock = NSLock()
    private var count = 0
    var hits: Int { lock.withLock { count } }
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    private init(answer: @escaping (String) -> Answer) throws {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
        self.answer = answer
    }

    static func start(_ answer: @escaping (String) -> Answer) async throws -> LocalPages {
        let s = try LocalPages(answer: answer)
        s.listener.newConnectionHandler = { [weak s] c in s?.serve(c) }
        let q = DispatchQueue(label: "LocalPages")
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
            var done = false
            s.listener.stateUpdateHandler = { st in
                guard !done else { return }
                switch st {
                case .ready: done = true; k.resume()
                case let .failed(e): done = true; k.resume(throwing: e)
                default: break
                }
            }
            s.listener.start(queue: q)
        }
        return s
    }

    func stop() { listener.cancel() }

    private func serve(_ c: NWConnection) {
        c.start(queue: DispatchQueue(label: "LocalPages.c"))
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, _, _ in
            let req = String(decoding: data ?? Data(), as: UTF8.self)
            let path = req.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            if path != "/favicon.ico" { lock.withLock { count += 1 } }
            let a = answer(path)
            var head = "HTTP/1.1 \(a.status) X\r\nContent-Type: text/html\r\nContent-Length: \(a.body.utf8.count)\r\nConnection: close\r\n"
            for (k, v) in a.headers { head += "\(k): \(v)\r\n" }
            c.send(content: Data((head + "\r\n" + a.body).utf8), completion: .contentProcessed { _ in c.cancel() })
        }
    }
}

/// The web console page's own navigation rules (`WebConsolePage.Coordinator`) on a real web view.
@MainActor
final class WebPageDriver {
    var state: WebConsolePage.LoadState = .loading
    var stopped: URL?
    let web: WKWebView
    let coordinator: WebConsolePage.Coordinator
    private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))

    init(url: URL) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: window.bounds, configuration: config)
        var me: WebPageDriver?
        coordinator = WebConsolePage.Coordinator(
            url: url, id: "test-\(UUID().uuidString)", pins: WebConsolePinMemory(), signIn: { _ in nil },
            state: Binding(get: { me?.state ?? .loading }, set: { me?.state = $0 }),
            stopped: Binding(get: { me?.stopped }, set: { me?.stopped = $0 }),
            question: .constant(nil))
        me = self
        web.navigationDelegate = coordinator
        window.addSubview(web)
        window.isHidden = false
    }

    /// Loads `url` and waits until it has loaded, failed, or been stopped.
    func load(_ url: URL) async throws {
        state = .loading
        let before = coordinator.stops.count
        web.load(URLRequest(url: url))
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
            if state != .loading && !web.isLoading { return }
            if coordinator.stops.count > before && !web.isLoading { return }
        }
        XCTFail("page did not settle: \(url)")
    }
}
#endif
