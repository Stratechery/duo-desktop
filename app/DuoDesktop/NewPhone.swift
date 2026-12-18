#if DUO_TERMINAL
// recognize a new phone and prompt to add its key to the Macs.
import DuoTerminalKit
import Foundation
import Security
import SwiftUI

// MARK: - What a Mac's key record means for this phone's current key

enum TerminalKeyStatus: Equatable {
    case installed
    /// Known different key, or refused: "This phone's key is not on this Mac yet".
    case notOnMac
    /// Not proven either way (a record from before fingerprints, offline, locked…), with the reason.
    case notChecked(String)
    case refused
    case olderHost
}

extension TerminalKeyByHost {
    static let notOnMacText = "This phone's key is not on this Mac yet"
    static let notCheckedYetText = "not checked with this phone's key yet."

    /// The current key's fingerprint, nil when the key cannot be read right now (never made here for that).
    static func currentKeyFingerprint() -> String? { (try? TerminalKeys.phoneKey())?.fingerprint }

    static func keyStatus(_ s: TerminalKeyState?, currentKey: String?) -> TerminalKeyStatus? {
        guard let s else { return nil }
        switch s.answer {
        case .refused: return .refused
        case .olderHost: return .olderHost
        case .installed, .alreadyThere:
            if s.notOnMac == true { return .notOnMac }
            guard let current = currentKey else { return .notChecked("this phone's key could not be read right now.") }
            if let fp = s.keyFingerprint { return fp == current ? .installed : .notOnMac }
            return .notChecked(s.notCheckedReason ?? notCheckedYetText)
        }
    }
}

// MARK: - The "this phone" marker

enum MarkerRead: Equatable { case found(String), notFound, failure(OSStatus) }

/// The this-device-only half of the marker.
protocol MarkerStore {
    func read() -> MarkerRead
    func write(_ id: String) -> OSStatus
}

/// Keychain, this device only, not synchronized: it never moves to another phone.
/// Also keeps this phone's typed name (`PhoneName`), under its own service.
struct KeychainMarkerStore: MarkerStore {
    var service = "com.example.duodesktop.this-phone"
    func read() -> MarkerRead {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        let s = SecItemCopyMatching(q as CFDictionary, &out)
        switch s {
        case errSecSuccess:
            guard let d = out as? Data, let id = String(data: d, encoding: .utf8) else { return .failure(errSecDecode) }
            return .found(id)
        case errSecItemNotFound: return .notFound
        default: return .failure(s)
        }
    }
    func write(_ id: String) -> OSStatus {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        var add = base
        add[kSecValueData as String] = Data(id.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecAttrSynchronizable as String] = false
        let s = SecItemAdd(add as CFDictionary, nil)
        guard s == errSecDuplicateItem else { return s }
        return SecItemUpdate(base as CFDictionary, [kSecValueData as String: Data(id.utf8)] as CFDictionary)
    }
}

/// The simulator build is unsigned (no Keychain access group, like `TerminalKeys.phoneKey`): a file stands in.
struct FileMarkerStore: MarkerStore {
    let url: URL
    func read() -> MarkerRead {
        guard FileManager.default.fileExists(atPath: url.path) else { return .notFound }
        guard let d = try? Data(contentsOf: url), let id = String(data: d, encoding: .utf8) else { return .failure(errSecIO) }
        return .found(id)
    }
    func write(_ id: String) -> OSStatus {
        do { try Data(id.utf8).write(to: url, options: .atomic); return errSecSuccess } catch { return errSecIO }
    }
}

enum PhoneMarker {
    enum Verdict: Equatable {
        case samePhone
        /// The settings came from another phone (copy present, this-device copy missing or different).
        case fromAnotherPhone
        case freshInstall
        /// An update from a build before the marker: baseline set, no sheet from the marker.
        case legacyBaseline
        /// Keychain copy only (settings lost or reset): settings copy written, no sheet.
        case settingsRestored
        /// The Keychain could not be read or written: decide nothing, try at the next launch.
        case undecided(OSStatus)
    }

    static let settingsKey = "thisPhone.marker"
    /// Set before the marker is rewritten, cleared only when the sheet is acknowledged: an interruption resumes.
    static let pendingKey = "thisPhone.newPhonePending"

    /// Order of writes: the this-device copy first (a failure changes nothing), then the pending flag, then the
    /// settings copy. Any interruption leaves a state the next launch reads the same way.
    static func evaluate(store: MarkerStore, defaults: UserDefaults, hasPriorData: Bool,
                         newID: () -> String = { UUID().uuidString }) -> Verdict {
        let local = store.read()
        let copy = defaults.string(forKey: settingsKey)
        let pending = defaults.bool(forKey: pendingKey)
        switch local {
        case let .failure(s):
            return .undecided(s)
        case let .found(id):
            if copy == id { return pending ? .fromAnotherPhone : .samePhone }
            if copy != nil {
                defaults.set(true, forKey: pendingKey)
                defaults.set(id, forKey: settingsKey)
                return .fromAnotherPhone
            }
            defaults.set(id, forKey: settingsKey)
            return pending ? .fromAnotherPhone : .settingsRestored
        case .notFound:
            let id = newID()
            let s = store.write(id)
            guard s == errSecSuccess else { return .undecided(s) }
            if copy != nil {
                defaults.set(true, forKey: pendingKey)
                defaults.set(id, forKey: settingsKey)
                return .fromAnotherPhone
            }
            defaults.set(id, forKey: settingsKey)
            return hasPriorData ? .legacyBaseline : .freshInstall
        }
    }

    static func promptPending(_ defaults: UserDefaults) -> Bool { defaults.bool(forKey: pendingKey) }
    static func acknowledge(_ defaults: UserDefaults) { defaults.removeObject(forKey: pendingKey) }
}

// MARK: - This phone's own fingerprints, for the next replacement

struct DeviceIdentityRecord: Codable, Equatable {
    struct Pair: Codable, Equatable {
        var ssh: String
        var viewer: String
    }
    var current: Pair?
    /// Earlier pairs of this phone's line (a restore onto a new phone), oldest first; never dropped.
    var predecessors: [Pair] = []
}

enum DeviceIdentity {
    static let key = "thisPhone.identity"

    static func load(_ defaults: UserDefaults) -> DeviceIdentityRecord {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(DeviceIdentityRecord.self, from: $0) } ?? .init()
    }

    /// Saves the pair; a different saved pair goes to the predecessors first. One write of one value, so an
    /// interruption leaves either the old record or the new one; a pair already kept is not added twice.
    static func update(ssh: String, viewer: String, defaults: UserDefaults) {
        var r = load(defaults)
        let now = DeviceIdentityRecord.Pair(ssh: ssh, viewer: viewer)
        guard r.current != now else { return }
        if let old = r.current, r.predecessors.last != old { r.predecessors.append(old) }
        r.current = now
        if let d = try? JSONEncoder().encode(r) { defaults.set(d, forKey: key) }
    }
}

// MARK: - Old records are checked with the exact key

@MainActor enum TerminalKeyCheck {
    /// Key-only sign-in with this key, user, address and stored host key, then close. No password, no command.
    typealias Prover = @Sendable (_ host: String, _ port: Int, _ user: String, _ key: PhoneKey, _ hostKeyID: String,
                                  _ attempt: SSHConnectAttempt) async throws -> Void

    static let keyOnly: Prover = { host, port, user, key, hostKeyID, attempt in
        let c = try await SSHConnection.connect(host: host, port: port, user: user, signIn: .key(key),
                                                hostKeys: TerminalKeys.hostKeys, hostKeyID: hostKeyID,
                                                timeout: .seconds(5), attempt: attempt, signInTimeout: .seconds(15))
        c.closeTransport()
    }

    enum Result: Equatable {
        case proven(String)
        case refused
        case notChecked(String)
        /// The Mac, account, address, key or lock changed meanwhile: nothing recorded.
        case discarded
    }

    /// Macs whose record says installed but carries no fingerprint, signing in with this phone's key.
    static func candidates(_ store: MacStore, states: TerminalKeyStates) -> [MacEntry] {
        store.entries.filter { e in
            guard eligible(e),
                  let s = states.state(for: e.id) else { return false }
            return s.keyOnMac && s.keyFingerprint == nil && s.notOnMac != true
        }
    }

    /// A Terminal Mac with Glass Act Host whose Terminal signs in with this phone's key (not Tailscale).
    static func eligible(_ e: MacEntry) -> Bool {
        e.terminal == true && e.hasScreenSharing && (e.terminalSignIn ?? .phoneKey) == .phoneKey
    }

    struct Target: Equatable { var host: String; var port: Int; var user: String }
    static func target(_ e: MacEntry, state: TerminalKeyState?) -> Target? {
        let hostUser = state?.user ?? ""
        guard let user = e.sshUser ?? (hostUser.isEmpty ? nil : hostUser),
              let host = e.address(.tailscale) ?? e.address(.home) else { return nil }
        return Target(host: host, port: Int(e.sshPortValue), user: user)
    }

    static func verify(_ e: MacEntry, key: PhoneKey, store: MacStore, states: TerminalKeyStates,
                       prover: Prover = keyOnly, currentKey: @escaping @MainActor () -> String?) async -> Result {
        guard AppAccess.isOpen else { return .notChecked(TerminalComputerCheck.lockedText) }
        let state = states.state(for: e.id)
        guard let t = target(e, state: state) else { return .notChecked("no address or user name.") }
        if let h = state?.user, !h.isEmpty, h != t.user {
            // A refusal would only say the user is wrong, not that the key is: not checked.
            return .notChecked("the SSH user name differs from the account the Host runs as (\(h)).")
        }
        let attempt = SSHConnectAttempt()
        let watch = NotificationCenter.default.addObserver(forName: AppAccess.changed, object: nil, queue: nil) { n in
            if (n.object as? AppAccess.State) == .locked { attempt.cancel() }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        let timedOut = DeadlineFlag()
        let deadline = Task { @MainActor in
            try? await Task.sleep(for: .seconds(TerminalComputerCheck.deadlineSeconds))
            if !Task.isCancelled { timedOut.passed = true; attempt.cancel() }
        }
        defer { deadline.cancel() }
        var r: Result
        do {
            // cancelling the task cancels the sign-in attempt.
            let hostKeyID = sshHostKeyID(mac: e.id, port: t.port)
            try await withTaskCancellationHandler {
                try await prover(t.host, t.port, t.user, key, hostKeyID, attempt)
            } onCancel: { attempt.cancel() }
            r = .proven(key.fingerprint)
        } catch let changed as HostKeyChanged {
            r = .notChecked(changed.description)
        } catch is SSHSignInRefused {
            r = .refused
        } catch {
            r = .notChecked("\(error)")
        }
        if timedOut.passed { r = .notChecked("no answer within \(Int(TerminalComputerCheck.deadlineSeconds)) seconds.") }
        if Task.isCancelled || attempt.isCancelled && !timedOut.passed || !AppAccess.isOpen { return .discarded }
        // Still an eligible key-sign-in Terminal Mac, same account and endpoint, same key.
        guard let now = store.entry(e.id), eligible(now), target(now, state: states.state(for: e.id)) == t,
              currentKey() == key.fingerprint else { return .discarded }
        return r
    }

    static func apply(_ r: Result, macID: String, states: TerminalKeyStates) {
        guard var s = states.state(for: macID), s.keyOnMac else { return }
        switch r {
        case let .proven(fp): s.keyFingerprint = fp; s.notOnMac = nil; s.notCheckedReason = nil
        case .refused: s.notOnMac = true; s.notCheckedReason = nil
        case let .notChecked(why): s.notCheckedReason = why
        case .discarded: return
        }
        states.set(s, for: macID)
    }

    /// One pass per app run, one Mac at a time, each under the check's deadline: launches never pile up checks.
    static private(set) var ranThisLaunch = false
    static private(set) var running = false

    @discardableResult
    static func runOnce(store: MacStore, states: TerminalKeyStates? = nil, prover: Prover = keyOnly,
                        key: (@MainActor () throws -> PhoneKey)? = nil,
                        currentKey: (@MainActor () -> String?)? = nil) async -> [String: Result] {
        let states = states ?? TerminalKeyByHost.states
        let currentKey = currentKey ?? { TerminalKeyByHost.currentKeyFingerprint() }
        guard !ranThisLaunch, !running, AppAccess.isOpen,
              let k = try? (key ?? { try TerminalKeys.phoneKey() })() else { return [:] }
        running = true
        defer { running = false }
        var out: [String: Result] = [:]
        for e in candidates(store, states: states) {
            guard AppAccess.isOpen, !Task.isCancelled else { break }
            let r = await verify(e, key: k, store: store, states: states, prover: prover, currentKey: currentKey)
            // A cancelled pass stops here: its result is discarded and no other Mac is tried.
            if Task.isCancelled { break }
            apply(r, macID: e.id, states: states)
            out[e.id] = r
        }
        // A pass cut short by the lock runs again after the unlock; otherwise not again until the next launch.
        if AppAccess.isOpen, !Task.isCancelled { ranThisLaunch = true }
        return out
    }

    #if DEBUG
    static func resetForTests() { ranThisLaunch = false; running = false }
    #endif
}

// MARK: - Add Key, one Host request at a time

@MainActor @Observable final class TerminalKeyAddQueue {
    static let limit = 32
    /// Starts one Add, calls back once with words for the row, returns a cancel.
    typealias Runner = @MainActor (_ id: String, _ done: @escaping @MainActor (String) -> Void) -> @MainActor () -> Void

    private(set) var waiting: [String] = []
    private(set) var current: String?
    private(set) var results: [String: String] = [:]
    @ObservationIgnored private var cancelCurrent: (@MainActor () -> Void)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored var runner: Runner

    init(runner: @escaping Runner) { self.runner = runner }

    /// False when it is already waiting or running, or the queue is full.
    @discardableResult func add(_ id: String) -> Bool {
        guard current != id, !waiting.contains(id), waiting.count + (current == nil ? 0 : 1) < Self.limit else { return false }
        waiting.append(id)
        results[id] = nil
        next()
        return true
    }

    func addAll(_ ids: [String]) { ids.forEach { add($0) } }

    /// The sheet closed: nothing waits, the running request's link closes, and its late answer is ignored.
    func cancelAll() {
        generation += 1
        waiting.removeAll()
        cancelCurrent?()
        cancelCurrent = nil
        current = nil
    }

    var busy: Bool { current != nil || !waiting.isEmpty }

    private func next() {
        guard current == nil, !waiting.isEmpty else { return }
        let id = waiting.removeFirst()
        current = id
        let mine = generation
        var finished = false
        let cancel = runner(id) { [weak self] words in
            guard let self, !finished, mine == self.generation, self.current == id else { return }
            finished = true
            self.results[id] = words
            self.current = nil
            self.cancelCurrent = nil
            self.next()
        }
        if !finished && current == id && mine == generation { cancelCurrent = cancel }
    }
}

// MARK: - The sheet's words

enum NewPhoneWords {
    /// The word for this device, from its hardware model ("iPad16,3", or the simulator's model identifier), never
    /// from the interface idiom: this iPhone-only app (TARGETED_DEVICE_FAMILY 1) runs on an iPad with the phone
    /// idiom, so the idiom would call an iPad an iPhone.
    static var device: String { device(model: PhoneKind.modelIdentifier) }
    static func device(model: String) -> String { model.hasPrefix("iPad") ? "iPad" : "iPhone" }

    /// Truthful to what is known: "new" only when the marker says the settings came from another one.
    static func title(fromAnotherPhone: Bool, device: String) -> String {
        fromAnotherPhone ? "This Is a New \(device)" : "Add This \(device)’s Key"
    }
    static func message(fromAnotherPhone: Bool, device: String) -> String {
        fromAnotherPhone ? "Add its key to your Macs." : "Add this \(device)’s key to your Macs."
    }
    static func reopen(device: String) -> String { "Add This \(device)’s Key to Your Macs…" }

    static func row(_ status: TerminalKeyStatus?, device: String) -> String {
        switch status {
        case .installed?: "Key added"
        case .notOnMac?: "This \(device)’s key is not on this Mac yet"
        case let .notChecked(why)?: "Key not checked yet: \(why)"
        case .refused?: "The Mac did not add the key"
        case .olderHost?: "This Mac’s Host can’t add the key"
        case nil: "Key not added yet"
        }
    }

    static func addResult(_ o: TerminalKeyByHost.LinkOutcome, name: String) -> String {
        switch o {
        case let .noLink(why): "Can’t reach \(name): \(why)"
        case .answered(.noSession): "Can’t reach \(name)."
        case .answered(.olderHost): "\(name)’s Host can’t add the key."
        case let .answered(.answered(r)):
            switch r.status {
            case .installed, .alreadyThere: "Key added"
            case .refused, .askingOnMac: "\(name) did not add the key: \(r.reason)."
            }
        }
    }
}

// MARK: - The name on this phone's new key lines 

/// iOS gives apps only "iPhone"/"iPad" for the device's name, so the person types one, prefilled with that word. It
/// names every key line this device writes from then on (`TerminalKeys.comment`); lines already on a Mac keep theirs
/// (never remove keys). Kept like the "this phone" marker: in this device's Keychain, this
/// device only and never synchronized, not in the settings, so a backup restored onto a replacement phone does not
/// bring the old phone's name (the new phone starts from the prefill).
@MainActor @Observable final class PhoneName {
    static let shared: PhoneName = {
        let p = PhoneName(store: PhoneName.store())
        #if targetEnvironment(simulator)
        if let typed = SimulatorSwitches.typePhoneName { p.set(typed) }
        #endif
        return p
    }()
    static let keychainService = "com.example.duodesktop.this-phone-name"

    @ObservationIgnored private let store: MarkerStore
    /// What was typed; "" when nothing was (or could not be read).
    private(set) var typed: String

    init(store: MarkerStore) {
        self.store = store
        if case let .found(s) = store.read() { typed = s } else { typed = "" }
    }

    /// The prefill and the fallback: the hardware device word ("iPhone" / "iPad").
    static var prefill: String { NewPhoneWords.device }

    /// Empty or only spaces gives the prefill.
    static func effective(typed: String, prefill: String) -> String {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? prefill : t
    }

    /// The name on new key lines.
    var name: String { Self.effective(typed: typed, prefill: Self.prefill) }

    func set(_ text: String) {
        guard text != typed else { return }
        typed = text
        _ = store.write(text)
    }

    static func store() -> MarkerStore {
        #if targetEnvironment(simulator)
        // The simulator build is unsigned (no Keychain), like the marker: a file stands in.
        return FileMarkerStore(url: URL.applicationSupportDirectory.appendingPathComponent("this-phone-name"))
        #else
        return KeychainMarkerStore(service: keychainService)
        #endif
    }
}

/// The one field, in the new-phone sheet and in a Mac's Terminal key settings: a standard row in the list.
struct PhoneNameField: View {
    var phoneName = PhoneName.shared
    @State private var text: String

    init(phoneName: PhoneName = .shared) {
        self.phoneName = phoneName
        _text = State(initialValue: phoneName.name)
    }

    var body: some View {
        LabeledContent("Name on Your Macs") {
            TextField(PhoneName.prefill, text: $text)
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .accessibilityIdentifier("phoneNameField")
        }
        // Field -> name: only when what it now means differs, so a blank being edited keeps "" (the prefill).
        .onChange(of: text) { _, t in if shown(t) != phoneName.name { phoneName.set(t) } }
        // Name -> field (review fix): settings stays mounted under the new-phone sheet, so a name
        // changed in the sheet must show here too. A blank being edited already means the prefill and is left alone.
        .onChange(of: phoneName.name) { _, n in if shown(text) != n { text = n } }
        .onSubmit { if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text = PhoneName.prefill } }
    }

    /// The name a field's text stands for (blank = the prefill).
    private func shown(_ t: String) -> String { PhoneName.effective(typed: t, prefill: PhoneName.prefill) }

    static let footer = "New key lines on your Macs carry this name. Lines already on a Mac keep theirs."
}

// MARK: - When the sheet shows

@MainActor @Observable final class NewPhoneCenter {
    static let shared = NewPhoneCenter()

    var showing = false
    private(set) var fromAnotherPhone = false
    @ObservationIgnored private var evaluated = false
    @ObservationIgnored var defaults: UserDefaults = .standard
    static let ackKey = "thisPhone.promptAckKey"

    @ObservationIgnored lazy var queue = TerminalKeyAddQueue { id, done in
        let store = MacStore.shared
        guard let e = store.entry(id) else { done("This Mac was removed."); return {} }
        return TerminalKeyByHost.askOpening(entry: e, store: store, identity: SessionModel.app.identity) { o in
            done(NewPhoneWords.addResult(o, name: e.name))
        }
    }

    static func markerStore() -> MarkerStore {
        #if targetEnvironment(simulator)
        let dir = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return FileMarkerStore(url: dir.appendingPathComponent("this-phone-marker"))
        #else
        return KeychainMarkerStore()
        #endif
    }

    /// The Terminal Macs the sheet lists (a Mac whose Terminal signs in with this phone's key).
    static func macs(_ store: MacStore) -> [MacEntry] {
        store.entries.filter { $0.terminal == true && $0.hasScreenSharing && ($0.terminalSignIn ?? .phoneKey) == .phoneKey }
    }

    /// At launch: read the marker, save this phone's fingerprints, decide the sheet. Then, once the app is open,
    /// check the old records; a Mac that refuses this phone's key also brings the sheet.
    func launch(store: MacStore) {
        guard !evaluated else { return }
        #if targetEnvironment(simulator)
        if SimulatorSwitches.wipeThisDeviceItems { Self.wipeThisDeviceItems() }
        #endif
        let prior = defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("terminalKeyState.") }
        let v = PhoneMarker.evaluate(store: Self.markerStore(), defaults: defaults, hasPriorData: prior)
        if case .undecided = v { return }   // tried again at the next launch
        evaluated = true
        let key = try? TerminalKeys.phoneKey()
        let viewer = SessionModel.app.viewerFingerprint
        if let key, !viewer.isEmpty { DeviceIdentity.update(ssh: key.fingerprint, viewer: viewer, defaults: defaults) }
        fromAnotherPhone = v == .fromAnotherPhone
        if fromAnotherPhone || keyChangedSinceAck(store: store, key: key?.fingerprint) { showing = !Self.macs(store).isEmpty || fromAnotherPhone }
        #if targetEnvironment(simulator)
        if SimulatorSwitches.newPhoneSheetHeld { showing = false }
        #endif
    }

    /// A Mac known not to have this key, not yet acknowledged for this key.
    private func keyChangedSinceAck(store: MacStore, key: String?) -> Bool {
        guard let key, defaults.string(forKey: Self.ackKey) != key else { return false }
        return Self.macs(store).contains {
            TerminalKeyByHost.keyStatus(TerminalKeyByHost.states.state(for: $0.id), currentKey: key) == .notOnMac
        }
    }

    func appOpen(store: MacStore) {
        Task {
            let r = await TerminalKeyCheck.runOnce(store: store)
            #if targetEnvironment(simulator)
            if SimulatorSwitches.newPhoneSheetHeld { return }
            #endif
            if r.values.contains(.refused), !showing,
               keyChangedSinceAck(store: store, key: TerminalKeyByHost.currentKeyFingerprint()) {
                showing = true
            }
        }
    }

    func show(store: MacStore) { showing = true }

    /// whether the sheet is on screen. The app lock hides it without acknowledging it.
    func presented(locked: Bool) -> Bool { showing && !locked }

    /// The binding's write: a close while unlocked; the hiding for the lock is not a close.
    func setPresented(_ on: Bool, locked: Bool) {
        if on { showing = true } else if !locked { showing = false }
    }

    /// The app locked: in-flight Add work stops; the prompt stays pending and shows again after the unlock.
    func lockChanged(locked: Bool) {
        if locked { queue.cancelAll() }
    }

    /// The sheet went away: by the lock (nothing acknowledged, still pending) or by Close or a swipe (acknowledged).
    func sheetGone(locked: Bool) {
        if locked || showing { queue.cancelAll(); return }
        dismissed()
    }

    /// The sheet closed: acknowledged durably; no request outlives it.
    func dismissed() {
        showing = false
        queue.cancelAll()
        PhoneMarker.acknowledge(defaults)
        if let k = TerminalKeyByHost.currentKeyFingerprint() { defaults.set(k, forKey: Self.ackKey) }
        fromAnotherPhone = false
    }

    #if targetEnvironment(simulator)
    /// `--wipe-this-device-items`: removes only what stays on a phone (the marker and the key), keeping all
    /// settings, to simulate the state after a restore onto a new phone. Not proof of a real restore.
    static func wipeThisDeviceItems() {
        let dir = URL.applicationSupportDirectory
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("this-phone-marker"))
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("terminal-ssh-key"))
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("this-phone-name"))
    }
    #endif
}

// MARK: - The sheet

struct NewPhoneSheet: View {
    let store: MacStore
    var center = NewPhoneCenter.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let device = NewPhoneWords.device
        let macs = NewPhoneCenter.macs(store)
        let key = TerminalKeyByHost.currentKeyFingerprint()
        let q = center.queue
        NavigationStack {
            List {
                Section {
                    PhoneNameField()
                } footer: {
                    Text(PhoneNameField.footer)
                }
                Section {
                    ForEach(macs) { e in
                        let status = TerminalKeyByHost.keyStatus(TerminalKeyByHost.states.state(for: e.id), currentKey: key)
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.name)
                                Text(q.current == e.id ? "Adding…" : q.waiting.contains(e.id) ? "Waiting…"
                                     : q.results[e.id] ?? NewPhoneWords.row(status, device: device))
                                    .font(.subheadline).foregroundStyle(.secondary)
                                    .accessibilityIdentifier("newPhoneRowState")
                                if let other = TerminalKeyByHost.otherKeysLine(TerminalKeyByHost.states.state(for: e.id),
                                                                               currentKey: key) {
                                    Text(other).font(.subheadline).foregroundStyle(.secondary)
                                        .accessibilityIdentifier("newPhoneOtherDuoKeys")
                                }
                            }
                            Spacer()
                            if status != .installed {
                                Button("Add Key") { q.add(e.id) }
                                    .buttonStyle(.bordered)
                                    .disabled(q.current == e.id || q.waiting.contains(e.id))
                                    .accessibilityIdentifier("newPhoneAddKey")
                            }
                        }
                    }
                } header: {
                    Text(NewPhoneWords.message(fromAnotherPhone: center.fromAnotherPhone, device: device))
                } footer: {
                    Text("Each Mac’s Host adds the key, one Mac at a time. A Mac that can’t be reached stays on the list; add it later from this Mac’s settings.")
                }
            }
            #if targetEnvironment(simulator)
            .task {
                guard SimulatorSwitches.newPhoneAddAll else { return }
                try? await Task.sleep(for: .seconds(2))
                q.addAll(macs.map(\.id))
            }
            #endif
            .navigationTitle(NewPhoneWords.title(fromAnotherPhone: center.fromAnotherPhone, device: device))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // HIG Sheets: nothing to save here, so Close on the leading edge (a Done would need a Cancel).
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.accessibilityIdentifier("newPhoneClose")
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("Add to All") {
                        q.addAll(macs.filter {
                            TerminalKeyByHost.keyStatus(TerminalKeyByHost.states.state(for: $0.id), currentKey: key) != .installed
                        }.map(\.id))
                    }
                    .disabled(macs.isEmpty)
                    .accessibilityIdentifier("newPhoneAddAll")
                }
            }
        }
    }
}
#endif
