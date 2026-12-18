#if DUO_TERMINAL
import CryptoKit
import DuoTerminalKit
import GlassActTransport
import GlassActWire
import XCTest
@testable import DuoDesktop

/// the review's probes as tests on the real callback path
/// , with the fake `TerminalKeyChannel`.
@MainActor final class NewPhoneFix1Tests: XCTestCase {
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

    private func fixture() throws -> (MacStore, TerminalKeyStates, PhoneKey) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"[{"id":"M1","name":"Test Mac","tailscale":"test-mac","port":4433,"layout":"standard","terminal":true,"sshUser":"tester"}]"#.utf8).write(to: dir.appendingPathComponent("macs.json"))
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let store = MacStore(url: dir.appendingPathComponent("macs.json"), defaults: defaults,
                             knownHosts: KnownHosts(url: dir.appendingPathComponent("known_hosts")))
        let states = TerminalKeyStates(defaults: defaults)
        states.set(TerminalKeyState(answer: .installed, user: "tester"), for: "M1")
        TerminalKeyByHost.states = states
        return (store, states, PhoneKey(software: P256.Signing.PrivateKey(), kind: "file"))
    }

    final class DelayedChannel: TerminalKeyChannel {
        var onTerminalKeyResult: ((WireTerminalKeyResult) -> Void)?
        var requestID: UInt32?
        func installTerminalKey(requestID: UInt32, keyLine: String, sent: @escaping @Sendable (Bool) -> Void) {
            self.requestID = requestID
            sent(true)
        }
        func answer() {
            guard let requestID else { return }
            onTerminalKeyResult?(WireTerminalKeyResult(requestID: requestID, status: .installed, remoteLoginOn: true,
                                                       tmuxPresent: true, userName: "tester"))
        }
    }

    // MARK: Finding 1

    func testLateSuccessAfterCancelSavesNothing() throws {
        let (store, states, _) = try fixture()
        AppAccess.set(.open)
        let channel = DelayedChannel()
        TerminalKeyByHost.live = .init(macID: "M1", controller: channel)
        var delivered = false
        let cancel = TerminalKeyByHost.askOpening(entry: store.entry("M1")!, store: store, identity: nil) { _ in delivered = true }
        XCTAssertNotNil(channel.requestID)
        cancel()
        channel.answer()
        XCTAssertFalse(delivered)
        XCTAssertNil(states.state(for: "M1")?.keyFingerprint, "a cancelled request saves no late success")
        XCTAssertNil(channel.onTerminalKeyResult, "the cancelled request's own callback is detached")
    }

    func testCancelledRequestTimeoutSavesNothing() async throws {
        let (store, states, _) = try fixture()
        AppAccess.set(.open)
        TerminalKeyByHost.waitSeconds = 0.05
        let channel = DelayedChannel()
        TerminalKeyByHost.live = .init(macID: "M1", controller: channel)
        var delivered = false
        let cancel = TerminalKeyByHost.askOpening(entry: store.entry("M1")!, store: store, identity: nil) { _ in delivered = true }
        cancel()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(delivered)
        XCTAssertEqual(states.state(for: "M1")?.answer, .installed, "no olderHost written by the retired deadline")
    }

    func testLockedLiveSessionSendsNothing() throws {
        let (store, _, _) = try fixture()
        AppAccess.set(.locked)
        let channel = DelayedChannel()
        TerminalKeyByHost.live = .init(macID: "M1", controller: channel)
        var got: TerminalKeyByHost.LinkOutcome?
        TerminalKeyByHost.askOpening(entry: store.entry("M1")!, store: store, identity: nil) { got = $0 }
        XCTAssertNil(channel.requestID, "the shared live session obeys the lock")
        XCTAssertEqual(got, .noLink(TerminalComputerCheck.lockedText))
    }

    func testEditedAddressAndAccountBeforeAnswerSavesNothing() throws {
        let (store, states, _) = try fixture()
        AppAccess.set(.open)
        let channel = DelayedChannel()
        TerminalKeyByHost.live = .init(macID: "M1", controller: channel)
        TerminalKeyByHost.askOpening(entry: store.entry("M1")!, store: store, identity: nil) { _ in }
        store.update("M1") { $0.tailscale = "different-host"; $0.sshUser = "different-account" }
        channel.answer()
        XCTAssertNil(states.state(for: "M1")?.keyFingerprint, "an answer for the old address/account is not saved")
    }

    func testUnchangedRequestStillSaves() throws {
        let (store, states, _) = try fixture()
        AppAccess.set(.open)
        let channel = DelayedChannel()
        TerminalKeyByHost.live = .init(macID: "M1", controller: channel)
        TerminalKeyByHost.askOpening(entry: store.entry("M1")!, store: store, identity: nil) { _ in }
        channel.answer()
        XCTAssertEqual(states.state(for: "M1")?.keyFingerprint, TerminalKeyByHost.currentKeyFingerprint())
    }

    // MARK: Finding 2

    func testCancelledVerificationIsDiscarded() async throws {
        let (store, states, key) = try fixture()
        AppAccess.set(.open)
        let task = Task { @MainActor in
            await TerminalKeyCheck.verify(store.entry("M1")!, key: key, store: store, states: states, prover: { _, _, _, _, _, attempt in
                withUnsafeCurrentTask { $0?.cancel() }
                XCTAssertTrue(attempt.isCancelled, "task cancellation reaches the sign-in attempt")
            }, currentKey: { key.fingerprint })
        }
        let result = await task.value
        XCTAssertEqual(result, .discarded)
    }

    func testSwitchToTailscaleDuringProofIsDiscarded() async throws {
        let (store, states, key) = try fixture()
        AppAccess.set(.open)
        let result = await TerminalKeyCheck.verify(store.entry("M1")!, key: key, store: store, states: states, prover: { _, _, _, _, _, _ in
            await MainActor.run { store.update("M1") { $0.terminalSignIn = .tailscale } }
        }, currentKey: { key.fingerprint })
        XCTAssertEqual(result, .discarded)
    }

    // MARK: Finding 3

    func testLockHidesSheetWithoutAcknowledgingAndUnlockShowsIt() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let center = NewPhoneCenter()
        center.defaults = defaults
        defaults.set(true, forKey: PhoneMarker.pendingKey)
        center.showing = true
        XCTAssertTrue(center.presented(locked: false))
        // The lock hides it: SwiftUI writes false and then reports the dismissal.
        center.lockChanged(locked: true)
        XCTAssertFalse(center.presented(locked: true))
        center.setPresented(false, locked: true)
        center.sheetGone(locked: true)
        XCTAssertTrue(PhoneMarker.promptPending(defaults), "the prompt stays pending")
        XCTAssertNil(defaults.string(forKey: NewPhoneCenter.ackKey))
        XCTAssertTrue(center.presented(locked: false), "it shows again after the unlock")
        // Close, unlocked: acknowledged.
        center.setPresented(false, locked: false)
        center.sheetGone(locked: false)
        XCTAssertFalse(PhoneMarker.promptPending(defaults))
        XCTAssertFalse(center.presented(locked: false))
    }

    // MARK: Finding 4

    func testStaleDirectListOpeningAsksTheHost() throws {
        let (store, _, _) = try fixture()
        AppAccess.set(.open)
        TerminalKeyByHost.live = nil
        let savedOpen = TerminalKeyByHost.openHost
        defer { TerminalKeyByHost.openHost = savedOpen }
        var asked: String?
        var cancelled = false
        TerminalKeyByHost.openHost = { entry, _, _, _ in
            asked = entry.id
            return { cancelled = true }
        }
        let session = TerminalSession()
        // The record is installed with no fingerprint (unchecked): the Terminal from the list asks the Host first.
        TerminalKeyByHost.thenConnect(session, entry: store.entry("M1")!, store: store)
        XCTAssertEqual(asked, "M1", "with no live session the bounded Host-opening path is used")
        XCTAssertEqual(session.status, "Asking Test Mac to add this phone's key…")
        session.disconnect()
        XCTAssertTrue(cancelled, "closing the Terminal cancels the Host request")
    }
}
#endif
