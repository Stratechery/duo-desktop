#if DUO_TERMINAL
import CryptoKit
import DuoTerminalKit
import GlassActTransport
import GlassActWire
import XCTest
@testable import DuoDesktop

/// the recheck's two probes
///  as tests, plus the
/// temporary-link branch's end state. A lock retires the pending Add for good; the unlock does not revive it.
@MainActor final class NewPhoneFix2Tests: XCTestCase {
    private var saved: (TerminalKeyStates, TerminalKeyByHost.Live?, AppAccess.State, Double)!

    override func setUp() async throws {
        saved = (TerminalKeyByHost.states, TerminalKeyByHost.live, AppAccess.state, TerminalKeyByHost.waitSeconds)
    }
    override func tearDown() async throws {
        TerminalKeyByHost.states = saved.0
        TerminalKeyByHost.live = saved.1
        AppAccess.set(saved.2)
        TerminalKeyByHost.waitSeconds = saved.3
    }

    /// One Mac whose record says installed with no fingerprint (stale/unchecked), so any recording shows.
    private func fixture(address: String = "test-mac", port: Int = 4433) throws -> (MacStore, TerminalKeyStates) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"[{"id":"M1","name":"Test Mac","tailscale":"\#(address)","port":\#(port),"layout":"standard","terminal":true,"sshUser":"tester"}]"#.utf8)
            .write(to: dir.appendingPathComponent("macs.json"))
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let store = MacStore(url: dir.appendingPathComponent("macs.json"), defaults: defaults,
                             knownHosts: KnownHosts(url: dir.appendingPathComponent("known_hosts")))
        let states = TerminalKeyStates(defaults: defaults)
        states.set(TerminalKeyState(answer: .installed, user: "tester"), for: "M1")
        TerminalKeyByHost.states = states
        return (store, states)
    }

    final class Channel: TerminalKeyChannel {
        var onTerminalKeyResult: ((WireTerminalKeyResult) -> Void)?
        var requestID: UInt32?
        func installTerminalKey(requestID: UInt32, keyLine: String, sent: @escaping @Sendable (Bool) -> Void) {
            self.requestID = requestID
            sent(true)
        }
        /// The Host's installed answer, delivered straight to whatever callback the request left installed.
        func answer(_ id: UInt32) {
            onTerminalKeyResult?(WireTerminalKeyResult(requestID: id, status: .installed, remoteLoginOn: true,
                                                       tmuxPresent: true, userName: "tester"))
        }
    }

    /// Review probe 1, real channel path: lock then unlock before the Host's installed answer; the answer then
    /// records nothing and completes nothing, and its deadline later writes nothing either.
    func testPendingLiveAddDoesNotSurviveLockUnlock() async throws {
        let (store, states) = try fixture()
        TerminalKeyByHost.waitSeconds = 0.1
        let channel = Channel()
        TerminalKeyByHost.live = .init(macID: "M1", controller: channel)
        AppAccess.set(.open)
        var delivered = false
        let cancel = TerminalKeyByHost.askOpening(entry: store.entry("M1")!, store: store, identity: nil) { _ in delivered = true }
        defer { cancel() }
        let id = try XCTUnwrap(channel.requestID)
        AppAccess.set(.locked)
        AppAccess.set(.open)
        channel.answer(id)
        XCTAssertFalse(delivered, "a request interrupted by app lock is retired, even after unlock")
        XCTAssertNil(states.state(for: "M1")?.keyFingerprint, "late success from before the lock marks nothing installed")
        XCTAssertNil(channel.onTerminalKeyResult, "the retired request's own callback is detached; the session stays")
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertFalse(delivered)
        XCTAssertEqual(states.state(for: "M1")?.answer, .installed, "the retired deadline writes no olderHost")
        XCTAssertFalse(TerminalKeyByHost.states.askingOnMac.contains("M1"))
    }

    /// probe 1 again, from the Add Computer sheet (`liveLockNotice: true`). The
    /// one change from probe 1: the caller may hear exactly one outcome, the "app locked" notice, at the lock. Every
    /// other claim of probe 1 stands: no success completion, nothing recorded, callback detached, deadline inert.
    func testAddSheetLiveAddSaysLockedOnceAndRecordsNothing() async throws {
        let (store, states) = try fixture()
        TerminalKeyByHost.waitSeconds = 0.1
        let channel = Channel()
        TerminalKeyByHost.live = .init(macID: "M1", controller: channel)
        AppAccess.set(.open)
        var outcomes: [TerminalKeyByHost.LinkOutcome] = []
        let cancel = TerminalKeyByHost.askOpening(entry: store.entry("M1")!, store: store, identity: nil,
                                                  liveLockNotice: true) { outcomes.append($0) }
        defer { cancel() }
        let id = try XCTUnwrap(channel.requestID)
        XCTAssertEqual(outcomes, [], "nothing before the lock")
        AppAccess.set(.locked)
        XCTAssertEqual(outcomes, [.noLink(TerminalComputerCheck.lockedText)], "the lock is told once, as the temporary link does")
        XCTAssertNil(channel.onTerminalKeyResult, "the retired request's own callback is detached; the session stays")
        AppAccess.set(.open)
        channel.answer(id)
        XCTAssertEqual(outcomes, [.noLink(TerminalComputerCheck.lockedText)], "the late installed answer adds no second outcome")
        XCTAssertNil(states.state(for: "M1")?.keyFingerprint, "late success from before the lock marks nothing installed")
        cancel()
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(outcomes.count, 1, "neither the deadline nor a later cancel adds an outcome")
        XCTAssertEqual(states.state(for: "M1")?.answer, .installed, "the retired deadline writes no olderHost")
        XCTAssertFalse(TerminalKeyByHost.states.askingOnMac.contains("M1"))
    }

    /// once the Host has answered on the live branch, a later lock tells the sheet nothing more.
    func testAddSheetLiveAnswerThenLockGivesNoSecondOutcome() throws {
        let (store, _) = try fixture()
        let channel = Channel()
        TerminalKeyByHost.live = .init(macID: "M1", controller: channel)
        AppAccess.set(.open)
        var outcomes: [TerminalKeyByHost.LinkOutcome] = []
        let cancel = TerminalKeyByHost.askOpening(entry: store.entry("M1")!, store: store, identity: nil,
                                                  liveLockNotice: true) { outcomes.append($0) }
        defer { cancel() }
        channel.answer(try XCTUnwrap(channel.requestID))
        XCTAssertEqual(outcomes.count, 1)
        guard case .answered(.answered) = outcomes.first else { return XCTFail("the Host's answer first: \(outcomes)") }
        AppAccess.set(.locked)
        XCTAssertEqual(outcomes.count, 1, "no \"app locked\" after the answer")
    }

    /// Review probe 2, Terminal's owner path: a lock calls and clears the owned cancel.
    func testTerminalOwnerCancelsPendingAddOnLock() {
        let session = TerminalSession()
        var cancelled = false
        session.keyRequestCancel = { cancelled = true }
        defer { session.disconnect() }
        session.accessChanged(.locked)
        XCTAssertTrue(cancelled, "the Terminal owner retires its pending Host Add on lock")
        XCTAssertNil(session.keyRequestCancel)
    }

    /// Both together: the Terminal's own Add over the live session, lock and unlock, then the old answer arrives.
    func testTerminalOwnedLiveAddRetiredByLock() throws {
        let (store, states) = try fixture()
        let channel = Channel()
        TerminalKeyByHost.live = .init(macID: "M1", controller: channel)
        AppAccess.set(.open)
        let session = TerminalSession()
        defer { session.disconnect() }
        TerminalKeyByHost.thenConnect(session, entry: store.entry("M1")!, store: store)
        let id = try XCTUnwrap(channel.requestID)
        XCTAssertNotNil(session.keyRequestCancel)
        session.accessChanged(.locked)
        AppAccess.set(.locked)
        XCTAssertNil(session.keyRequestCancel, "the owned cancel was called and cleared")
        channel.requestID = nil
        // Hold the fresh ask the unlock would start, so only the old request's answer is in play.
        let savedOpen = TerminalKeyByHost.openHost
        defer { TerminalKeyByHost.openHost = savedOpen }
        var askedAgain = 0
        TerminalKeyByHost.openHost = { _, _, _, _ in askedAgain += 1; return {} }
        TerminalKeyByHost.live = nil
        AppAccess.set(.open)
        session.accessChanged(.open)
        channel.answer(id)
        XCTAssertNil(states.state(for: "M1")?.keyFingerprint, "the old request's answer records nothing")
        XCTAssertEqual(askedAgain, 1, "the unlock asks again with a fresh request")
    }

    /// Temporary-link branch: after `finish` (here the lock) the request is over. The caller hears once that the
    /// app locked; after unlock, the link's later deadline reaches nothing and nothing is recorded. The link is to
    /// this simulator's own loopback (nothing listens there; no other Mac is contacted).
    func testTemporaryLinkFinishRetiresRequest() async throws {
        let (store, states) = try fixture(address: "127.0.0.1", port: 9)
        TerminalKeyByHost.live = nil
        AppAccess.set(.open)
        var outcomes: [TerminalKeyByHost.LinkOutcome] = []
        let cancel = TerminalKeyByHost.askOpening(entry: store.entry("M1")!, store: store, identity: nil,
                                                  connectSeconds: 0.2) { outcomes.append($0) }
        defer { cancel() }
        AppAccess.set(.locked)
        AppAccess.set(.open)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(outcomes, [.noLink(TerminalComputerCheck.lockedText)], "one end only; the deadline is retired")
        XCTAssertNil(states.state(for: "M1")?.keyFingerprint)
        XCTAssertEqual(states.state(for: "M1")?.answer, .installed)
    }

    /// Temporary-link branch, the send's side: `finish` cancels the request, so a send answer or a send deadline that
    /// arrives afterwards records nothing (the same `send` and `record` the link uses, with the fake channel).
    func testLateSendAnswerAndDeadlineAfterFinishRecordNothing() async throws {
        let (store, states) = try fixture()
        AppAccess.set(.open)
        TerminalKeyByHost.waitSeconds = 0.1
        let request = TerminalKeyByHost.Request(entry: store.entry("M1")!, keyFingerprint: TerminalKeyByHost.currentKeyFingerprint() ?? "k")
        let channel = Channel()
        var recorded = 0
        TerminalKeyByHost.send(controller: channel, keyLine: "ssh-ed25519 AAAA test", request: request) { o in
            recorded += 1
            TerminalKeyByHost.record(o, request: request, store: store)
        }
        let id = try XCTUnwrap(channel.requestID)
        request.cancel() // what the link's `finish` now does on a lock or link failure
        channel.answer(id)
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(recorded, 0, "neither the late answer nor the late deadline completes")
        XCTAssertNil(states.state(for: "M1")?.keyFingerprint)
        XCTAssertEqual(states.state(for: "M1")?.answer, .installed)
    }

    /// The lock alone (no caller cancel) makes `stillCurrent` false for good.
    func testLockMakesRequestNotCurrentAfterUnlock() throws {
        let (store, _) = try fixture()
        AppAccess.set(.open)
        let request = TerminalKeyByHost.Request(entry: store.entry("M1")!, keyFingerprint: TerminalKeyByHost.currentKeyFingerprint() ?? "k")
        AppAccess.set(.locked)
        AppAccess.set(.open)
        XCTAssertTrue(request.cancelled)
        XCTAssertFalse(request.stillCurrent(store: store))
    }
}
#endif
