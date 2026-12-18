#if DUO_TERMINAL
import CryptoKit
import GlassActTransport
import GlassActWire
@testable import DuoTerminalKit
import Security
import XCTest
@testable import DuoDesktop

/// one focused test per named claim, injected outcomes, shared fixtures.
@MainActor
final class NewPhoneTests: XCTestCase {
    // MARK: fixtures

    final class FakeMarker: MarkerStore {
        var id: String?
        var readFailure: OSStatus?
        var writeStatus: OSStatus = errSecSuccess
        var writes = 0
        func read() -> MarkerRead {
            if let f = readFailure { return .failure(f) }
            return id.map { .found($0) } ?? .notFound
        }
        func write(_ id: String) -> OSStatus {
            writes += 1
            guard writeStatus == errSecSuccess else { return writeStatus }
            self.id = id; return errSecSuccess
        }
    }

    private func defaults() -> UserDefaults { UserDefaults(suiteName: "NewPhoneTests.\(UUID().uuidString)")! }

    private func key() -> PhoneKey { PhoneKey(software: P256.Signing.PrivateKey(), kind: "file") }

    private func store(_ json: String = #"[{"id":"M1","name":"Test Mac","tailscale":"test-mac","port":4433,"layout":"standard","terminal":true,"sshUser":"tester"}]"#) throws -> MacStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: dir.appendingPathComponent("macs.json"))
        return MacStore(url: dir.appendingPathComponent("macs.json"), defaults: defaults(),
                        knownHosts: KnownHosts(url: dir.appendingPathComponent("known_hosts")))
    }

    private var states = TerminalKeyStates(defaults: UserDefaults(suiteName: "NPS.\(UUID().uuidString)")!)
    private var savedAccess = AppAccess.State.open

    override func setUp() {
        states = TerminalKeyStates(defaults: defaults())
        savedAccess = AppAccess.state
        AppAccess.set(.open)
        TerminalKeyCheck.resetForTests()
    }
    override func tearDown() {
        AppAccess.set(savedAccess)
        TerminalComputerCheck.deadlineSeconds = 25
        TerminalKeyCheck.resetForTests()
    }

    /// An old installed record (no fingerprint), the Host running as `tester`.
    private func legacyRecord(_ mac: String = "M1") {
        states.set(TerminalKeyState(answer: .installed, user: "tester"), for: mac)
    }

    // MARK: fingerprints and old records

    func testFingerprintCompareDecidesTheStatus() {
        var s = TerminalKeyState(answer: .installed)
        s.keyFingerprint = "SHA256:A"
        XCTAssertEqual(TerminalKeyByHost.keyStatus(s, currentKey: "SHA256:A"), .installed)
        XCTAssertEqual(TerminalKeyByHost.keyStatus(s, currentKey: "SHA256:B"), .notOnMac)
        XCTAssertEqual(TerminalKeyByHost.settingsLine(s, currentKey: "SHA256:B"), "This phone's key is not on this Mac yet")
        s.keyFingerprint = nil
        guard case .notChecked? = TerminalKeyByHost.keyStatus(s, currentKey: "SHA256:A") else { return XCTFail() }
        XCTAssertFalse(TerminalKeyByHost.settingsLine(s, currentKey: "SHA256:A")!.contains("installed"))
        s.keyFingerprint = "SHA256:A"; s.notOnMac = true
        XCTAssertEqual(TerminalKeyByHost.keyStatus(s, currentKey: "SHA256:A"), .notOnMac)
    }

    func testOldRecordShapesStillDecode() throws {
        let d = Data(#"{"answer":"installed","remoteLoginOn":true,"tmuxPresent":true,"user":"tester","reason":""}"#.utf8)
        let s = try JSONDecoder().decode(TerminalKeyState.self, from: d)
        XCTAssertEqual(s.answer, .installed)
        XCTAssertNil(s.keyFingerprint)
        let older = Data(#"{"answer":"olderHost","remoteLoginOn":true,"tmuxPresent":true,"user":"","reason":""}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(TerminalKeyState.self, from: older).answer, .olderHost)
    }

    func testHostAnswerStampsTheKeySentNotALaterOne() throws {
        let s = try store()
        let r = WireTerminalKeyResult(requestID: 1, status: .installed, remoteLoginOn: true, tmuxPresent: true, userName: "tester")
        TerminalKeyByHost.states = states
        TerminalKeyByHost.record(.answered(r), macID: "M1", store: s, keyFingerprint: "SHA256:sent")
        XCTAssertEqual(states.state(for: "M1")?.keyFingerprint, "SHA256:sent")
        // A Mac removed meanwhile records nothing.
        TerminalKeyByHost.record(.answered(r), macID: "GONE", store: s, keyFingerprint: "SHA256:sent")
        XCTAssertNil(states.state(for: "GONE"))
    }

    func testRefusedSignInMarksAnInstalledRecordStale() {
        var s = TerminalKeyState(answer: .installed); s.keyFingerprint = "SHA256:A"
        states.set(s, for: "M1")
        states.markNotOnMac("M1")
        XCTAssertEqual(TerminalKeyByHost.keyStatus(states.state(for: "M1"), currentKey: "SHA256:A"), .notOnMac)
        // A wrong user name is told apart before this and never marks the record (Terminal.swift diagnose).
        XCTAssertEqual(TerminalProblem.diagnose(.signInRefused, user: "other", host: "h", keyState: TerminalKeyState(answer: .installed, user: "tester")),
                       .wrongUser(typed: "other", hostUser: "tester"))
    }

    // MARK: R2: the marker

    func testMarkerEqualIsTheSamePhone() {
        let m = FakeMarker(); m.id = "X"
        let d = defaults(); d.set("X", forKey: PhoneMarker.settingsKey)
        XCTAssertEqual(PhoneMarker.evaluate(store: m, defaults: d, hasPriorData: true), .samePhone)
        XCTAssertEqual(m.writes, 0)
    }

    func testMarkerUnequalMeansSettingsFromAnotherPhone() {
        let m = FakeMarker(); m.id = "MINE"
        let d = defaults(); d.set("OLD", forKey: PhoneMarker.settingsKey)
        XCTAssertEqual(PhoneMarker.evaluate(store: m, defaults: d, hasPriorData: true), .fromAnotherPhone)
        XCTAssertEqual(d.string(forKey: PhoneMarker.settingsKey), "MINE")
        // Until acknowledged, a second launch still shows it (resumes); after, it does not.
        XCTAssertEqual(PhoneMarker.evaluate(store: m, defaults: d, hasPriorData: true), .fromAnotherPhone)
        PhoneMarker.acknowledge(d)
        XCTAssertEqual(PhoneMarker.evaluate(store: m, defaults: d, hasPriorData: true), .samePhone)
    }

    func testSettingsOnlyMeansAnotherPhone() {
        let m = FakeMarker()
        let d = defaults(); d.set("OLD", forKey: PhoneMarker.settingsKey)
        XCTAssertEqual(PhoneMarker.evaluate(store: m, defaults: d, hasPriorData: true, newID: { "NEW" }), .fromAnotherPhone)
        XCTAssertEqual(m.id, "NEW")
        XCTAssertEqual(d.string(forKey: PhoneMarker.settingsKey), "NEW")
    }

    func testKeychainOnlyRewritesSettingsWithoutPrompt() {
        let m = FakeMarker(); m.id = "MINE"
        let d = defaults()
        XCTAssertEqual(PhoneMarker.evaluate(store: m, defaults: d, hasPriorData: true), .settingsRestored)
        XCTAssertEqual(d.string(forKey: PhoneMarker.settingsKey), "MINE")
        XCTAssertFalse(PhoneMarker.promptPending(d))
    }

    func testCleanInstallAndLegacyUpgradeDoNotPrompt() {
        let d1 = defaults()
        XCTAssertEqual(PhoneMarker.evaluate(store: FakeMarker(), defaults: d1, hasPriorData: false), .freshInstall)
        XCTAssertFalse(PhoneMarker.promptPending(d1))
        let d2 = defaults()
        XCTAssertEqual(PhoneMarker.evaluate(store: FakeMarker(), defaults: d2, hasPriorData: true), .legacyBaseline)
        XCTAssertFalse(PhoneMarker.promptPending(d2))
    }

    func testKeychainReadOrWriteFailureDecidesNothing() {
        let m = FakeMarker(); m.readFailure = errSecInteractionNotAllowed
        let d = defaults(); d.set("OLD", forKey: PhoneMarker.settingsKey)
        XCTAssertEqual(PhoneMarker.evaluate(store: m, defaults: d, hasPriorData: true), .undecided(errSecInteractionNotAllowed))
        XCTAssertEqual(m.writes, 0)
        let w = FakeMarker(); w.writeStatus = errSecIO
        XCTAssertEqual(PhoneMarker.evaluate(store: w, defaults: d, hasPriorData: true), .undecided(errSecIO))
        XCTAssertEqual(d.string(forKey: PhoneMarker.settingsKey), "OLD", "a failed write changes no setting")
        XCTAssertFalse(PhoneMarker.promptPending(d))
    }

    func testInterruptedSetupThenSecondLaunch() {
        // Fresh install interrupted after the Keychain write, before the settings copy: no prompt next time.
        let m = FakeMarker(); m.id = "NEW"
        let d = defaults()
        XCTAssertEqual(PhoneMarker.evaluate(store: m, defaults: d, hasPriorData: false), .settingsRestored)
        XCTAssertEqual(PhoneMarker.evaluate(store: m, defaults: d, hasPriorData: false), .samePhone)
        // New phone interrupted after the Keychain write, before the pending flag: still told once.
        let m2 = FakeMarker(); m2.id = "NEW"
        let d2 = defaults(); d2.set("OLD", forKey: PhoneMarker.settingsKey)
        XCTAssertEqual(PhoneMarker.evaluate(store: m2, defaults: d2, hasPriorData: true), .fromAnotherPhone)
    }

    func testSameKeyRestoreKeepsInstalled() {
        // Marker equal and the key the same: the record stays installed, nothing prompts.
        let m = FakeMarker(); m.id = "X"
        let d = defaults(); d.set("X", forKey: PhoneMarker.settingsKey)
        XCTAssertEqual(PhoneMarker.evaluate(store: m, defaults: d, hasPriorData: true), .samePhone)
        var s = TerminalKeyState(answer: .alreadyThere); s.keyFingerprint = "SHA256:A"
        XCTAssertEqual(TerminalKeyByHost.keyStatus(s, currentKey: "SHA256:A"), .installed)
    }

    func testPredecessorPairKeptAcrossLaunchesAndInterruption() {
        let d = defaults()
        DeviceIdentity.update(ssh: "S1", viewer: "V1", defaults: d)
        DeviceIdentity.update(ssh: "S2", viewer: "V2", defaults: d)      // replacement 1
        DeviceIdentity.update(ssh: "S2", viewer: "V2", defaults: d)      // second launch: unchanged
        XCTAssertEqual(DeviceIdentity.load(d).predecessors, [.init(ssh: "S1", viewer: "V1")])
        DeviceIdentity.update(ssh: "S3", viewer: "V3", defaults: d)      // replacement 2 keeps the first
        XCTAssertEqual(DeviceIdentity.load(d).predecessors.map(\.ssh), ["S1", "S2"])
        XCTAssertEqual(DeviceIdentity.load(d).current?.ssh, "S3")
        // An interrupted migration (old pair already in the list, current not yet rewritten) adds no duplicate.
        var r = DeviceIdentityRecord(current: .init(ssh: "S3", viewer: "V3"),
                                     predecessors: [.init(ssh: "S1", viewer: "V1"), .init(ssh: "S2", viewer: "V2"), .init(ssh: "S3", viewer: "V3")])
        d.set(try! JSONEncoder().encode(r), forKey: DeviceIdentity.key)
        DeviceIdentity.update(ssh: "S4", viewer: "V4", defaults: d)
        r = DeviceIdentity.load(d)
        XCTAssertEqual(r.predecessors.map(\.ssh), ["S1", "S2", "S3"])
        XCTAssertEqual(r.current?.ssh, "S4")
    }

    func testSheetWordsMatchWhatIsKnown() {
        XCTAssertEqual(NewPhoneWords.title(fromAnotherPhone: true, device: "iPhone"), "This Is a New iPhone")
        XCTAssertEqual(NewPhoneWords.message(fromAnotherPhone: true, device: "iPad"), "Add its key to your Macs.")
        XCTAssertEqual(NewPhoneWords.title(fromAnotherPhone: false, device: "iPad"), "Add This iPad’s Key")
        XCTAssertEqual(NewPhoneWords.message(fromAnotherPhone: false, device: "iPhone"), "Add this iPhone’s key to your Macs.")
        XCTAssertTrue(NewPhoneWords.row(.notChecked("offline."), device: "iPhone").hasPrefix("Key not checked yet"))
        XCTAssertEqual(NewPhoneWords.row(.notOnMac, device: "iPhone"), "This iPhone’s key is not on this Mac yet")
    }

    /// The word comes from the hardware model, not the idiom (an iPhone app on an iPad has the phone idiom).
    func testDeviceWordFromTheHardwareModel() {
        XCTAssertEqual(NewPhoneWords.device(model: "iPad16,3"), "iPad")
        XCTAssertEqual(NewPhoneWords.device(model: "iPad14,8"), "iPad")
        XCTAssertEqual(NewPhoneWords.device(model: "iPhone19,4"), "iPhone")
        XCTAssertEqual(NewPhoneWords.device(model: "iPhone17,1"), "iPhone")
        XCTAssertEqual(NewPhoneWords.device(model: "arm64"), "iPhone")
    }

    // MARK: R3: the check proves the exact key

    func testKeySuccessStampsTheKeyUsed() async throws {
        let s = try store(); legacyRecord()
        let k = key()
        var used: String?
        let r = await TerminalKeyCheck.runOnce(store: s, states: states, prover: { _, _, user, key, _, _ in
            XCTAssertEqual(user, "tester"); used = key.fingerprint
        }, key: { k }, currentKey: { k.fingerprint })
        XCTAssertEqual(r["M1"], .proven(k.fingerprint))
        XCTAssertEqual(used, k.fingerprint)
        XCTAssertEqual(states.state(for: "M1")?.keyFingerprint, k.fingerprint)
    }

    func testTailscaleSignInIsNeverCheckedOrStamped() async throws {
        let s = try store(#"[{"id":"M1","name":"T","tailscale":"t","port":4433,"layout":"standard","terminal":true,"sshUser":"tester","terminalSignIn":"tailscale"}]"#)
        legacyRecord()
        XCTAssertTrue(TerminalKeyCheck.candidates(s, states: states).isEmpty)
        let r = await TerminalKeyCheck.runOnce(store: s, states: states, prover: { _, _, _, _, _, _ in XCTFail("no check") },
                                               key: { self.key() }, currentKey: { "x" })
        XCTAssertTrue(r.isEmpty)
        XCTAssertNil(states.state(for: "M1")?.keyFingerprint)
    }

    func testRefusedKeyIsNotOnMacAndWrongUserIsNotChecked() async throws {
        let s = try store(); legacyRecord()
        let k = key()
        let r = await TerminalKeyCheck.verify(s.entry("M1")!, key: k, store: s, states: states,
                                              prover: { _, _, _, _, _, _ in throw SSHSignInRefused() }, currentKey: { k.fingerprint })
        XCTAssertEqual(r, .refused)
        s.update("M1") { $0.sshUser = "someoneelse" }
        let w = await TerminalKeyCheck.verify(s.entry("M1")!, key: k, store: s, states: states,
                                              prover: { _, _, _, _, _, _ in throw SSHSignInRefused() }, currentKey: { k.fingerprint })
        guard case .notChecked = w else { return XCTFail("\(w)") }
    }

    func testChangedHostKeyTimeoutAndOfflineStayNotChecked() async throws {
        let s = try store(); legacyRecord()
        let k = key()
        let e = s.entry("M1")!
        let changed = await TerminalKeyCheck.verify(e, key: k, store: s, states: states, prover: { _, _, _, _, _, _ in
            throw HostKeyChanged(id: "M1", storedFingerprint: "a", offeredFingerprint: "b")
        }, currentKey: { k.fingerprint })
        guard case let .notChecked(why) = changed else { return XCTFail() }
        XCTAssertTrue(why.contains("changed"))
        let offline = await TerminalKeyCheck.verify(e, key: k, store: s, states: states, prover: { _, _, _, _, _, _ in
            throw URLError(.notConnectedToInternet)
        }, currentKey: { k.fingerprint })
        guard case .notChecked = offline else { return XCTFail() }
        TerminalComputerCheck.deadlineSeconds = 0.2
        let slow = await TerminalKeyCheck.verify(e, key: k, store: s, states: states, prover: { _, _, _, _, _, a in
            while !a.isCancelled { try await Task.sleep(for: .milliseconds(20)) }
            throw CancellationError()
        }, currentKey: { k.fingerprint })
        guard case .notChecked = slow else { return XCTFail("\(slow)") }
        TerminalKeyCheck.apply(slow, macID: "M1", states: states)
        XCTAssertNotEqual(TerminalKeyByHost.keyStatus(states.state(for: "M1"), currentKey: k.fingerprint), .installed)
    }

    func testLockKeyChangeOrRemovalDuringTheCheckDiscards() async throws {
        let s = try store(); legacyRecord()
        let k = key()
        let e = s.entry("M1")!
        let locked = await TerminalKeyCheck.verify(e, key: k, store: s, states: states, prover: { _, _, _, _, _, _ in
            await MainActor.run { AppAccess.set(.locked) }
        }, currentKey: { k.fingerprint })
        XCTAssertEqual(locked, .discarded)
        AppAccess.set(.open)
        let rekeyed = await TerminalKeyCheck.verify(e, key: k, store: s, states: states, prover: { _, _, _, _, _, _ in },
                                                    currentKey: { "SHA256:other" })
        XCTAssertEqual(rekeyed, .discarded)
        let moved = await TerminalKeyCheck.verify(e, key: k, store: s, states: states, prover: { _, _, _, _, _, _ in
            await MainActor.run { s.update("M1") { $0.tailscale = "elsewhere" } }
        }, currentKey: { k.fingerprint })
        XCTAssertEqual(moved, .discarded)
        TerminalKeyCheck.apply(.discarded, macID: "M1", states: states)
        XCTAssertNil(states.state(for: "M1")?.keyFingerprint)
    }

    func testRepeatedLaunchesDoNotPileUpChecks() async throws {
        let s = try store(); legacyRecord()
        let k = key()
        var calls = 0
        let p: TerminalKeyCheck.Prover = { _, _, _, _, _, _ in throw URLError(.timedOut) }
        _ = await TerminalKeyCheck.runOnce(store: s, states: states, prover: { a, b, c, d, e, f in
            calls += 1; try await p(a, b, c, d, e, f)
        }, key: { k }, currentKey: { k.fingerprint })
        _ = await TerminalKeyCheck.runOnce(store: s, states: states, prover: { _, _, _, _, _, _ in calls += 1 },
                                           key: { k }, currentKey: { k.fingerprint })
        XCTAssertEqual(calls, 1, "once per app run; the unchecked Mac is tried again at the next launch")
    }

    // MARK: R3: Add Key queue

    final class Runs {
        var started: [String] = []
        var done: [String: @MainActor (String) -> Void] = [:]
        var cancelled: [String] = []
    }

    private func queue(_ runs: Runs) -> TerminalKeyAddQueue {
        TerminalKeyAddQueue { id, done in
            runs.started.append(id); runs.done[id] = done
            return { runs.cancelled.append(id) }
        }
    }

    func testTwoSimultaneousAddsRunOneAtATime() {
        let runs = Runs(); let q = queue(runs)
        XCTAssertTrue(q.add("A"))
        XCTAssertFalse(q.add("A"), "the same Mac twice is one request")
        XCTAssertTrue(q.add("B"))
        XCTAssertEqual(runs.started, ["A"], "one Host request at a time")
        runs.done["A"]?("Key added")
        XCTAssertEqual(runs.started, ["A", "B"])
        XCTAssertEqual(q.results["A"], "Key added")
    }

    func testQueueIsBounded() {
        let runs = Runs(); let q = queue(runs)
        for i in 0..<TerminalKeyAddQueue.limit { XCTAssertTrue(q.add("M\(i)")) }
        XCTAssertFalse(q.add("one too many"))
    }

    func testNothingLeftRunningAfterDismissal() {
        let runs = Runs(); let q = queue(runs)
        q.addAll(["A", "B", "C"])
        q.cancelAll()
        XCTAssertEqual(runs.cancelled, ["A"])
        XCTAssertFalse(q.busy)
        runs.done["A"]?("Key added")   // a late answer is ignored
        XCTAssertNil(q.results["A"])
        XCTAssertEqual(runs.started, ["A"])
    }
}
#endif
