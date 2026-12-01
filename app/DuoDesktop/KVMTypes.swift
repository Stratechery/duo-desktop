import CryptoKit
import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// A computer's KVM as a kind with types: the external view into the computer, whatever provides it.
//
// The KVM way in (`WayIn.jetkvm`, raw value kept for saved data) has a type. Adding a type: a case here, its fields
// on `MacEntry` (kept in every build), its `SyncedKVM` fields, its Add/settings fields and its screen.
// - JetKVM: today's JetKVM view (WebRTC), exactly as before. Every computer saved before types is one (nil type).
// - Web console: any KVM whose view is its own web page (a board's built-in management console, a TinyPilot, a
//   PiKVM): that page, full screen, in a web view, behind the same app lock.

/// The KVM's type. Stored as its raw word.
enum KVMType: String, Codable, CaseIterable, Identifiable, Hashable {
    case jetkvm, webConsole

    var id: String { rawValue }
    /// The type's own name: the product's name where it is one product.
    var label: String {
        switch self {
        case .jetkvm: "JetKVM"
        case .webConsole: "Web Console"
        }
    }
    /// The list icon of a KVM of this type (HIG SF Symbols). JetKVM: the HDMI stick it is; a web console: a screen on a network line, a view reached over the network.
    var symbol: String {
        switch self {
        case .jetkvm: "mediastick"
        case .webConsole: "rectangle.connected.to.line.below"
        }
    }
}

/// What a web console KVM is, for the list and settings ("Built-in console", "TinyPilot", "Other").
enum WebConsoleKind: String, Codable, CaseIterable, Identifiable, Hashable {
    case builtIn, tinyPilot, other

    var id: String { rawValue }
    var label: String {
        switch self {
        case .builtIn: "Built-in console"
        case .tinyPilot: "TinyPilot"
        case .other: "Other"
        }
    }
}

/// The KVM fields that sync, in their own record field (`CloudComputerSync.kvmField`). Never:
/// the web console's user name and password (this iPhone's Keychain only), only whether they are saved.
struct SyncedKVM: Codable, Equatable {
    /// `KVMType`'s raw word, so a newer type still reads (this build keeps its own type then).
    var type: String
    var address: String?
    var kind: String?
    var signIn: Bool?

    /// nil while the type was never chosen (every JetKVM saved before types): those records keep today's fields.
    init?(_ e: MacEntry) {
        guard let t = e.kvmType else { return nil }
        type = t.rawValue
        address = MacEntry.webAddressWithoutSignIn(e.kvmWebAddress)
        kind = e.kvmWebKind?.rawValue
        signIn = e.kvmWebSignIn
    }

    func apply(to e: inout MacEntry) {
        e.kvmType = KVMType(rawValue: type) ?? e.kvmType
        e.kvmWebAddress = MacEntry.webAddressWithoutSignIn(address)
        e.kvmWebKind = kind.flatMap(WebConsoleKind.init(rawValue:)) ?? (kind == nil ? nil : e.kvmWebKind)
        e.kvmWebSignIn = signIn
    }
}

extension MacEntry {
    /// The list's and settings' words for the KVM: its type, or for a web console what it is.
    var kvmWords: String {
        kvm == .webConsole ? (kvmWebKind ?? .other).label : kvm.label
    }

    /// Where the list's reach check connects for a web console: its page's host and port (443 or 80 by scheme).
    var kvmWebTarget: (host: String, port: UInt16)? {
        guard let u = kvmWebURL, let host = u.host() else { return nil }
        let port = u.port.flatMap { UInt16(exactly: $0) } ?? (u.scheme?.lowercased() == "http" ? 80 : 443)
        return (host, port)
    }
}

// MARK: - The web console's user name and password: this iPhone's Keychain only

struct WebConsoleSignIn: Codable, Equatable {
    var user: String
    var password: String
}

/// One Keychain item per computer (its id), as the JetKVM password (`KeychainJetKVMPasswords`): this device only,
/// never synced, readable after the first unlock. The item also holds the console origin it was saved for
/// (`WebConsoleOrigin.key`): it is used only at that origin. An address changed to another origin (here, by import or
/// by sync) leaves it unused until the person saves the sign-in again for the new address.
final class WebConsoleSignIns: @unchecked Sendable {
    static let shared = WebConsoleSignIns()
    private let service = (Bundle.main.bundleIdentifier ?? "duodesktop") + ".kvm-web-signin"

    /// What the item holds. An item saved before origins were kept decodes with no origin (used nowhere until
    /// `adopt` binds it to the computer's address once, `MacStore`).
    struct Stored: Codable, Equatable {
        var user: String
        var password: String
        var origin: String?
        var signIn: WebConsoleSignIn { WebConsoleSignIn(user: user, password: password) }
    }

    private func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: id]
    }

    /// The saved item, whatever origin it was saved for (the settings page shows the user name; sync asks whether
    /// there is one).
    func stored(_ id: String) -> Stored? {
        var q = query(id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(Stored.self, from: d)
    }

    /// The sign-in to use at `origin`: only one saved for exactly that origin.
    func signIn(_ id: String, at origin: String?) -> WebConsoleSignIn? { Self.signIn(stored(id), at: origin) }

    /// The rule itself: a saved item answers only at the origin it was saved for.
    static func signIn(_ s: Stored?, at origin: String?) -> WebConsoleSignIn? {
        guard let origin, let s, s.origin == origin else { return nil }
        return s.signIn
    }

    /// Saves (nil or both blank: deletes) the sign-in for computer `id`, for the console at `origin`.
    func set(_ s: WebConsoleSignIn?, id: String, origin: String?) {
        SecItemDelete(query(id) as CFDictionary)
        guard let s, !(s.user.isEmpty && s.password.isEmpty),
              let d = try? JSONEncoder().encode(Stored(user: s.user, password: s.password, origin: origin)) else { return }
        var q = query(id)
        q[kSecValueData as String] = d
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    /// An item saved before origins were kept: bound once to the computer's address at that time.
    func adopt(_ id: String, origin: String?) {
        guard let origin, let s = stored(id), s.origin == nil else { return }
        set(s.signIn, id: id, origin: origin)
    }
}

// MARK: - Fields (Add and settings)

/// The web console's fields, the same in the Add sheet and on the ⓘ page (HIG Text fields: a placeholder that says
/// what goes there; the URL keyboard for an address; no autocapitalization for user names).
struct WebConsoleFields: View {
    @Binding var address: String
    @Binding var kind: WebConsoleKind
    @Binding var user: String
    @Binding var password: String
    var passwordSaved = false
    /// What is wrong with the address as typed (the ⓘ page shows it; Add shows its own line).
    var problem: String? = nil
    let prefix: String

    var body: some View {
        Section {
            Picker("Kind", selection: $kind) {
                ForEach(WebConsoleKind.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("\(prefix)KVMWebKind")
            LabeledContent("Address") {
                TextField("https://console.local", text: $address)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .accessibilityIdentifier("\(prefix)KVMWebAddress")
            }
        } header: {
            Text("Web Console")
        } footer: {
            if let problem {
                Text(problem).foregroundStyle(.red).accessibilityIdentifier("\(prefix)KVMWebProblem")
            } else {
                Text("The address of the KVM’s own web page: a board’s built-in management console, a TinyPilot, a PiKVM and the like. https:// is assumed; add :port if it needs one.")
            }
        }
        Section {
            LabeledContent("User Name") {
                TextField("Optional", text: $user)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username)
                    .accessibilityIdentifier("\(prefix)KVMWebUser")
            }
            LabeledContent("Password") {
                SecureField(passwordSaved ? "Saved (type to change)" : "Optional", text: $password)
                    .multilineTextAlignment(.trailing)
                    .textContentType(.password)
                    .accessibilityIdentifier("\(prefix)KVMWebPassword")
            }
        } header: {
            Text("Sign In")
        } footer: {
            Text("Kept in this iPhone’s Keychain only.")
        }
    }

    /// What is wrong with the typed address, in words; nil when it is a page address.
    static func problem(_ address: String) -> String? {
        let t = address.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return "Type the web console’s address." }
        if t.contains(" ") { return "An address has no spaces." }
        // Never echoes the address: it may hold a password.
        if MacEntry.webAddressHasSignIn(t) { return "Leave the user name and password out of the address; type them under Sign In." }
        if MacEntry.webConsoleURL(t) == nil { return "Type an http:// or https:// address." }
        return nil
    }
}

/// The ⓘ page's web console settings: the same fields, saved as they change (the password when the page closes).
struct WebConsoleSettingsSection: View {
    let store: MacStore
    let id: String
    @State private var address = ""
    @State private var kind: WebConsoleKind = .other
    @State private var user = ""
    @State private var password = ""
    @State private var saved = false
    @State private var loaded = false
    /// The user name the page opened with (a sign-in saved for another address is not re-saved unless changed).
    @State private var startUser = ""

    var body: some View {
        WebConsoleFields(address: $address, kind: $kind, user: $user, password: $password, passwordSaved: saved,
                         problem: address.isEmpty ? nil : WebConsoleFields.problem(address), prefix: "settings")
            .onAppear {
                guard !loaded, let e = store.entry(id) else { return }
                loaded = true
                address = e.kvmWebAddress ?? ""
                kind = e.kvmWebKind ?? .other
                let s = WebConsoleSignIns.shared.stored(id)
                user = s?.user ?? ""
                startUser = user
                saved = !(WebConsoleSignIns.shared.signIn(id, at: origin)?.password ?? "").isEmpty
            }
            .onChange(of: address) { _, v in
                // Saved only as a page address, so a half-typed one never takes the computer out of the list.
                let t = v.trimmingCharacters(in: .whitespaces)
                if MacEntry.webConsoleURL(t) != nil { store.update(id) { $0.kvmWebAddress = t } }
                // A saved password belongs to its own address: at another one it shows as not saved.
                saved = !(WebConsoleSignIns.shared.signIn(id, at: origin)?.password ?? "").isEmpty
            }
            .onChange(of: kind) { _, k in store.update(id) { $0.kvmWebKind = k } }
            .onDisappear(perform: saveSignIn)
    }

    /// The console origin the computer's address has now.
    private var origin: String? { store.entry(id)?.kvmWebOrigin }

    /// Saves the sign-in for the address the computer has now. A sign-in saved for another address is never moved to
    /// this one by itself: its password is used here only when typed again here.
    private func saveSignIn() {
        let origin = origin
        let old = WebConsoleSignIns.shared.stored(id)
        let here = old.flatMap { $0.origin == origin ? $0.signIn : nil }
        let typedUser = user.trimmingCharacters(in: .whitespaces)
        // Nothing typed: a sign-in for another address stays as it is (still bound to that address).
        if here == nil, old != nil, password.isEmpty, typedUser == startUser { return }
        let pw = password.isEmpty ? (here?.password ?? "") : password
        let s = WebConsoleSignIn(user: typedUser, password: pw)
        guard s != here || old?.origin != origin else { return }
        WebConsoleSignIns.shared.set(s, id: id, origin: origin)
        let has = !(s.user.isEmpty && s.password.isEmpty)
        store.update(id) { $0.kvmWebSignIn = has }
        password = ""
    }
}

/// The KVM's Type row on the ⓘ page (a menu picker: HIG Pickers, a short list in a form). Changing it keeps both
/// types' fields, so changing back loses nothing.
struct KVMTypeSection: View {
    let store: MacStore
    let id: String

    var body: some View {
        Section {
            Picker("Type", selection: Binding(get: { store.entry(id)?.kvm ?? .jetkvm },
                                              set: { t in store.update(id) { $0.kvmType = t } })) {
                ForEach(KVMType.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settingsKVMType")
        } header: {
            Text("KVM")
        } footer: {
            Text("The external view into this computer, whatever provides it.")
        }
    }
}

// MARK: - The web console's own certificate: one certificate, one computer, this iPhone only

/// A web console's certificate pin: the SHA-256 of the one certificate the person trusted for this computer. These
/// consoles sign their own certificates, so the system cannot check them; the person checks the fingerprint once.
/// Kept in this device's own Keychain (`WebConsolePinKeychain`: this device only, never synced, never in a backup that
/// can be restored to another device), never on the computer's entry, so it never syncs and never goes in a list.
/// It is bound to the console origin it was trusted at: an address changed to another origin gets the question again.
/// Removing the KVM or the computer forgets it (`MacStore`). There is no "accept anything": only a certificate whose
/// fingerprint equals the pin passes, and a pin is checked before the system's own trust.
enum WebConsolePins {
    /// Where builds before the Keychain kept a pin (UserDefaults); `migrate` moves it once and removes it there.
    static func legacyKey(_ id: String) -> String { "kvmCertPin:\(id)" }

    /// The pin for computer `id` at `origin`: only one trusted at exactly that origin.
    static func pin(_ id: String, at origin: String?, in k: WebConsolePinKeeping) -> String? {
        guard let origin, let p = k.pin(id), p.origin == origin else { return nil }
        return p.fingerprint
    }

    /// Moves pins kept in UserDefaults by earlier builds into the Keychain, once, bound to each computer's address
    /// at that time, and removes them from UserDefaults. A pin for a computer no longer listed, or one with no web
    /// address, is dropped.
    static func migrate(_ entries: [MacEntry], from d: UserDefaults, into k: WebConsolePinKeeping) {
        let prefix = legacyKey("")
        for key in d.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            let id = String(key.dropFirst(prefix.count))
            if let fp = d.string(forKey: key), let origin = entries.first(where: { $0.id == id })?.kvmWebOrigin,
               k.pin(id) == nil {
                k.set(fp, origin: origin, id: id)
            }
            d.removeObject(forKey: key)
        }
    }

    enum Decision: Equatable {
        /// The system trusts it (a certificate from a known authority): the system's own handling.
        case system
        /// The certificate the person trusted for this computer.
        case pinned
        /// Not trusted: ask the person. `changed`: a different certificate was trusted before.
        case ask(changed: Bool)
    }

    /// A saved pin comes first: with one, only that certificate passes, even one the system would trust (a
    /// different certificate asks, saying it changed). With no pin, a certificate the system trusts gets the system's
    /// own handling.
    static func decide(systemTrusts: Bool, fingerprint: String?, pin: String?) -> Decision {
        guard let fingerprint else { return .system } // nothing to pin: the system decides (and refuses it)
        if let pin { return fingerprint == pin ? .pinned : .ask(changed: true) }
        if systemTrusts { return .system }
        return .ask(changed: false)
    }

    /// The SHA-256 of the server's own (leaf) certificate, as upper-case hex.
    static func fingerprint(_ t: SecTrust) -> String? {
        guard let leaf = (SecTrustCopyCertificateChain(t) as? [SecCertificate])?.first else { return nil }
        return fingerprint(SecCertificateCopyData(leaf) as Data)
    }

    static func fingerprint(_ der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined()
    }

    /// How a fingerprint is shown: pairs separated by colons, eight pairs to a line (as a console's own page shows it).
    static func shown(_ fp: String) -> String {
        let pairs = stride(from: 0, to: fp.count, by: 2).map { i -> String in
            let a = fp.index(fp.startIndex, offsetBy: i)
            return String(fp[a..<fp.index(a, offsetBy: min(2, fp.count - i))])
        }
        return stride(from: 0, to: pairs.count, by: 8).map { pairs[$0..<min($0 + 8, pairs.count)].joined(separator: ":") }
            .joined(separator: "\n")
    }
}

/// Where the pins are kept (tests pass `WebConsolePinMemory`).
protocol WebConsolePinKeeping: AnyObject {
    func pin(_ id: String) -> (fingerprint: String, origin: String)?
    /// Pins `fingerprint` for computer `id` at `origin` (nil forgets it).
    func set(_ fingerprint: String?, origin: String?, id: String)
}

/// One Keychain item per computer, as the sign-in: `ThisDeviceOnly` and not synchronizing, so it does not move to
/// another device, by iCloud Keychain or by restoring this device's backup there.
final class WebConsolePinKeychain: WebConsolePinKeeping, @unchecked Sendable {
    static let shared = WebConsolePinKeychain()
    private let service = (Bundle.main.bundleIdentifier ?? "duodesktop") + ".kvm-cert-pin"
    private struct Stored: Codable { var fingerprint: String; var origin: String }

    private func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: id]
    }

    func pin(_ id: String) -> (fingerprint: String, origin: String)? {
        var q = query(id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data,
              let s = try? JSONDecoder().decode(Stored.self, from: d) else { return nil }
        return (s.fingerprint, s.origin)
    }

    func set(_ fingerprint: String?, origin: String?, id: String) {
        SecItemDelete(query(id) as CFDictionary)
        guard let fingerprint, let origin,
              let d = try? JSONEncoder().encode(Stored(fingerprint: fingerprint, origin: origin)) else { return }
        var q = query(id)
        q[kSecValueData as String] = d
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        q[kSecAttrSynchronizable as String] = false
        SecItemAdd(q as CFDictionary, nil)
    }
}

/// Pins held in memory (tests).
final class WebConsolePinMemory: WebConsolePinKeeping {
    private var pins: [String: (String, String)] = [:]
    func pin(_ id: String) -> (fingerprint: String, origin: String)? { pins[id].map { ($0.0, $0.1) } }
    func set(_ fingerprint: String?, origin: String?, id: String) {
        if let fingerprint, let origin { pins[id] = (fingerprint, origin) } else { pins[id] = nil }
    }
}

/// The certificate question the screen shows.
struct WebConsoleTrustQuestion: Equatable {
    var fingerprint: String
    /// The certificate's own name for itself (its subject), when it has one.
    var subject: String?
    var changed: Bool
    /// The console origin it was asked at (`WebConsoleOrigin.key`): trusting pins it for that origin only.
    var origin: String? = nil
}

// MARK: - The web console screen

/// A web console KVM, full screen: its page in a web view, edge to edge under the system's own navigation bar (HIG
/// Web views; Layout: extend content to the edges). Only while the app is unlocked (`AppAccess`, the JetKVM screen's
/// gate): locked or away, the page is closed and nothing of it is kept on screen.
/// - A console's own certificate: asked once, then pinned (`WebConsolePins`).
/// - Signing in: a standard HTTP challenge is answered from the saved sign-in; a sign-in form is the person's to fill,
///   with Copy User Name and Copy Password in the Sign In menu (an app cannot offer its own Keychain items to a web
///   page's form through the system's password fill without putting script in the page).
/// - Fit: the page starts with its whole width on screen (`WebConsoleFit`), with pinch to zoom always on and Fit in the
///   bar to go back to that view. The page sits inside the safe area: on the open Duo nothing of it is under the
///   system column or a system bar, so a third party's controls stay reachable.
struct WebConsoleScreen: View {
    let entry: MacEntry
    let store: MacStore
    let leave: () -> Void
    @State private var open = AppAccess.isOpen
    @State private var state: WebConsolePage.LoadState = .loading
    @State private var reloads = 0
    @State private var stopped: URL?
    @State private var question: WebConsoleTrustQuestion?
    @State private var copied: String?
    @State private var fits = 0

    private var current: MacEntry { store.entry(entry.id) ?? entry }
    /// The sign-in saved for the address the computer has now (never one saved for another address).
    private var signIn: WebConsoleSignIn? { WebConsoleSignIns.shared.signIn(entry.id, at: current.kvmWebOrigin) }

    var body: some View {
        NavigationStack {
            Group {
                if open, let url = current.kvmWebURL {
                    WebConsolePage(url: url, id: entry.id, pins: store.pins,
                                   signIn: { origin in WebConsoleSignIns.shared.signIn(entry.id, at: origin) },
                                   state: $state, stopped: $stopped, question: $question, fits: fits)
                        .id(reloads)
                        .overlay { stateOverlay }
                } else if current.kvmWebURL == nil {
                    ContentUnavailableView("No Address", systemImage: "exclamationmark.triangle",
                                           description: Text("Set this computer’s web console address in its settings (ⓘ)."))
                } else {
                    ContentUnavailableView("Locked", systemImage: "lock")
                }
            }
            .navigationTitle(current.name)
            .navigationSubtitle("KVM")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Back", systemImage: "chevron.backward", action: leave)
                        .accessibilityIdentifier("webConsoleBack")
                }
                if open, signIn != nil {
                    ToolbarItem(placement: .topBarTrailing) { signInMenu }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fit", systemImage: "arrow.down.right.and.arrow.up.left") { fits += 1 }
                        .disabled(!open || state != .loaded)
                        .accessibilityIdentifier("webConsoleFit")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Reload", systemImage: "arrow.clockwise") { reloads += 1 }
                        .disabled(!open)
                        .accessibilityIdentifier("webConsoleReload")
                }
            }
        }
        .alert("Stayed on the Console", isPresented: Binding(get: { stopped != nil }, set: { if !$0 { stopped = nil } })) {
            Button("OK", role: .cancel) { stopped = nil }
        } message: {
            Text("The page tried to open \(stopped.map(WebConsoleOrigin.shown) ?? "another address"). Only \(current.kvmWebURL.map(WebConsoleOrigin.shown) ?? "the console’s own address") opens here.")
        }
        .onReceive(NotificationCenter.default.publisher(for: AppAccess.changed)) { _ in open = AppAccess.isOpen }
        .accessibilityIdentifier("webConsoleScreen")
    }

    /// Copy the saved user name or password, for a page that signs in with its own form. The copy stays on this
    /// iPhone (never the other devices' clipboard) and clears itself after a minute.
    private var signInMenu: some View {
        Menu {
            Button("Copy User Name", systemImage: "person") { copy(\.user, what: "User name") }
                .disabled((signIn?.user ?? "").isEmpty)
            Button("Copy Password", systemImage: "key") { copy(\.password, what: "Password") }
                .disabled((signIn?.password ?? "").isEmpty)
        } label: {
            Label("Sign In", systemImage: copied == nil ? "key" : "checkmark")
        }
        .accessibilityIdentifier("webConsoleSignIn")
    }

    private func copy(_ part: KeyPath<WebConsoleSignIn, String>, what: String) {
        guard let s = signIn?[keyPath: part], !s.isEmpty else { return }
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: s]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
        copied = what
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = nil }
    }

    @ViewBuilder private var stateOverlay: some View {
        if let q = question {
            WebConsoleTrustView(question: q, computer: current.name, trust: {
                // Trusted for the origin the question came from (the page's own address).
                store.pins.set(q.fingerprint, origin: q.origin, id: entry.id)
                question = nil
                state = .loading
                reloads += 1
            }, notNow: leave)
        } else {
            switch state {
            case .loading:
                ProgressView().controlSize(.large)
            case .loaded:
                EmptyView()
            case let .failed(why):
                ContentUnavailableView {
                    Label("Can’t Open the Page", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(why)
                } actions: {
                    Button("Try Again") { reloads += 1 }.buttonStyle(.bordered)
                }
                .background(.background)
            }
        }
    }
}

/// The certificate question, in the page's place (HIG Alerts: an alert is for a short message; this one needs a long
/// fingerprint to compare, so it is a full view with the same parts: a plain title, what is happening and why it
/// matters, the action named by what it does, and a way out that changes nothing).
struct WebConsoleTrustView: View {
    let question: WebConsoleTrustQuestion
    let computer: String
    let trust: () -> Void
    let notNow: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: question.changed ? "exclamationmark.shield" : "lock.shield")
                    .font(.system(size: 44))
                    .foregroundStyle(question.changed ? .orange : .secondary)
                    .accessibilityHidden(true)
                Text(question.changed ? "Certificate Changed" : "Trust This Console’s Certificate?")
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text(question.changed
                     ? "This console’s certificate is not the one you trusted for \(computer) before. A reset or a new certificate does this, but so would a different device answering at this address. Trust it only if the fingerprint below matches the one the console itself shows."
                     : "This console made its own certificate, so this iPhone can’t check who it belongs to. Trust it only if the fingerprint below matches the one the console itself shows. \(computer) then opens without asking, until its certificate changes.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) {
                    Text("SHA-256 Fingerprint").font(.caption).foregroundStyle(.secondary)
                    Text(WebConsolePins.shown(question.fingerprint))
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("webConsoleFingerprint")
                    if let subject = question.subject, !subject.isEmpty {
                        Text("Issued to: \(subject)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(.fill.tertiary, in: .rect(cornerRadius: 12))
                Button(action: trust) {
                    Text(question.changed ? "Trust the New Certificate" : "Trust This Certificate").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("webConsoleTrust")
                Button("Not Now", action: notNow)
                    .controlSize(.large)
                    .accessibilityIdentifier("webConsoleNotNow")
                Text("Only this certificate is trusted, only for \(computer), only on this iPhone. Removing the KVM forgets it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: 520)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .background(.background)
        #if targetEnvironment(simulator)
        .task {
            guard SimulatorSwitches.consoleTrustPress else { return }
            try? await Task.sleep(for: .seconds(2))
            trust()
        }
        #endif
    }
}

/// Where the web console screen may go: the origin (scheme, host, port) of the address the person typed, and for a
/// typed http:// address its https:// upgrade on the same host. Any other main-page destination, by link, script
/// or server redirect, is stopped and shown (`WebConsolePage`).
struct WebConsoleOrigin: Equatable {
    let scheme: String
    let host: String
    let port: Int

    init?(_ u: URL) {
        guard let s = u.scheme?.lowercased(), s == "http" || s == "https", let h = u.host()?.lowercased(), !h.isEmpty
        else { return nil }
        scheme = s
        host = h
        port = u.port ?? (s == "http" ? 80 : 443)
    }

    /// The origin as one word, kept with the sign-in and the pin so they are used only here: "https://host:443".
    var key: String { "\(scheme)://\(host):\(port)" }

    /// The typed page's origin allows `u`: the same origin, or the http-to-https upgrade of the same host.
    func allows(_ u: URL) -> Bool {
        guard let o = WebConsoleOrigin(u) else { return false }
        if o == self { return true }
        return scheme == "http" && o.scheme == "https" && o.host == host && o.port == 443
    }

    /// A destination as shown to the person: scheme, host, port and path, never a user name or password.
    static func shown(_ u: URL) -> String {
        guard var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return "another address" }
        c.user = nil
        c.password = nil
        c.query = nil
        c.fragment = nil
        return c.string ?? "another address"
    }
}

/// The starting view shows the page's whole width. A page that sets its
/// own width (`width=1280`, the fixture's) is fitted by WebKit. A page laid out at the screen's width
/// (`width=device-width, initial-scale=1`, TinyPilot's) is not: WebKit keeps it at scale 1, so its menu bar and keys
/// run past the edge (and the page clips them, so they cannot be scrolled to). WebKit also undoes a page zoom for such
/// a page by zooming back in. Consoles are made for a computer's screen, so the web view itself is given a computer's
/// width (`desktopWidth`) and the whole view is shrunk to the screen's width. Every page then lays out as on a
/// computer and starts with its whole width visible; pinch to zoom and panning work inside it as usual. No script in
/// the page.
enum WebConsoleFit {
    /// The web view's width in points: the narrowest common computer screen.
    static let desktopWidth: CGFloat = 1024

    /// The shrink and the web view's own size for a screen area: never enlarged, so a screen wider than a computer's
    /// (an iPad in landscape) shows the page at its own size.
    static func layout(_ visible: CGSize) -> (scale: CGFloat, size: CGSize) {
        guard visible.width > 0, visible.height > 0 else { return (1, visible) }
        let s = min(1, visible.width / desktopWidth)
        return (s, CGSize(width: visible.width / s, height: visible.height / s))
    }
}

/// Holds the web view at a computer's size, shrunk to fit (`WebConsoleFit`). Touches reach the page through the
/// shrink as usual (UIKit hit testing follows the transform).
final class WebConsoleHolder: UIView {
    let web: WKWebView
    init(_ web: WKWebView) {
        self.web = web
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(web)
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let l = WebConsoleFit.layout(bounds.size)
        web.transform = .identity
        web.bounds = CGRect(origin: .zero, size: l.size)
        web.center = CGPoint(x: bounds.midX, y: bounds.midY)
        web.transform = CGAffineTransform(scaleX: l.scale, y: l.scale)
    }
}

/// The page itself (WKWebView: a system web view, its own scrolling and zoom). Non-persistent storage, so nothing of
/// the console (cookies, cache) is kept after the screen closes. It stays on the typed address's origin
/// (`WebConsoleOrigin`), and answers certificate and sign-in challenges only for that origin.
struct WebConsolePage: UIViewRepresentable {
    enum LoadState: Equatable { case loading, loaded, failed(String) }

    let url: URL
    /// The computer's id: its certificate pin and sign-in.
    let id: String
    let pins: WebConsolePinKeeping
    /// The sign-in saved for an origin (`WebConsoleOrigin.key`); nil for any other.
    let signIn: (String) -> WebConsoleSignIn?
    @Binding var state: LoadState
    /// The last destination stopped for leaving the console's origin (the screen shows it).
    @Binding var stopped: URL?
    @Binding var question: WebConsoleTrustQuestion?
    /// Counts presses of Fit; each new value goes back to the fitted view.
    var fits = 0

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url, id: id, pins: pins, signIn: signIn, state: $state, stopped: $stopped, question: $question)
    }

    /// Fit (HIG Web views): consoles are made for a computer's
    /// screen, so the page is laid out as on one and fitted to the screen; pinch to zoom works even when the page
    /// turns zoom off. A hardware keyboard types into the page as in Safari; the page's own on-screen keys (a
    /// TinyPilot's) are part of the page.
    static func configuration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.ignoresViewportScaleLimits = true
        return config
    }

    func makeUIView(context: Context) -> WebConsoleHolder {
        let v = WKWebView(frame: .zero, configuration: Self.configuration())
        v.navigationDelegate = context.coordinator
        v.allowsBackForwardNavigationGestures = false
        // The screen keeps the page inside the safe area, so the page needs no insets of its own.
        v.scrollView.contentInsetAdjustmentBehavior = .never
        #if targetEnvironment(simulator)
        v.isInspectable = true
        #endif
        v.accessibilityIdentifier = "webConsolePage"
        state = .loading
        v.load(URLRequest(url: url))
        return WebConsoleHolder(v)
    }

    func updateUIView(_ h: WebConsoleHolder, context: Context) {
        if fits != context.coordinator.fits {
            context.coordinator.fits = fits
            context.coordinator.fit(h.web)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let state: Binding<LoadState>
        let stopped: Binding<URL?>
        let question: Binding<WebConsoleTrustQuestion?>
        let origin: WebConsoleOrigin?
        let id: String
        let pins: WebConsolePinKeeping
        let signIn: (String) -> WebConsoleSignIn?
        private var loadedOnce = false
        var fits = 0

        init(url: URL, id: String, pins: WebConsolePinKeeping, signIn: @escaping (String) -> WebConsoleSignIn?,
             state: Binding<LoadState>, stopped: Binding<URL?>, question: Binding<WebConsoleTrustQuestion?>) {
            origin = WebConsoleOrigin(url)
            self.id = id
            self.pins = pins
            self.signIn = signIn
            self.state = state
            self.stopped = stopped
            self.question = question
        }

        /// Back to the fitted view: the page's own fitted scale, at its top left.
        func fit(_ w: WKWebView) {
            w.scrollView.setZoomScale(w.scrollView.minimumZoomScale, animated: true)
            w.scrollView.setContentOffset(.zero, animated: true)
        }

        /// Links, scripts and redirects (WebKit asks again for each redirect): the main page stays on the origin, and
        /// a new window is never opened. Frames inside the page are the page's own business.
        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard a.targetFrame?.isMainFrame ?? true, let u = a.request.url else { return decisionHandler(.allow) }
            let allowed = origin?.allows(u) == true
            if allowed, a.targetFrame != nil { return decisionHandler(.allow) }
            decisionHandler(.cancel)
            // A new window on the console's own origin opens here instead.
            if allowed { w.load(a.request) } else { stop(u) }
        }

        /// The answer's own address too, so a redirect is caught however it arrived.
        func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            // A sign-in this screen declined (nothing saved, refused, or Basic over http): WebKit would then show the
            // page's empty 401 answer and clear the screen's words (step 2 pictures). Keep the words instead.
            if r.isForMainFrame, (r.response as? HTTPURLResponse)?.statusCode == 401, case .failed = state.wrappedValue {
                return decisionHandler(.cancel)
            }
            guard r.isForMainFrame, let u = r.response.url, origin?.allows(u) != true else {
                return decisionHandler(.allow)
            }
            decisionHandler(.cancel)
            stop(u)
        }

        /// Stopped destinations, newest last (tests read it).
        private(set) var stops: [URL] = []

        /// Before the first page: the screen's error, naming the destination. After it: the page stays, and the
        /// screen says where it tried to go.
        private func stop(_ u: URL) {
            stops.append(u)
            if loadedOnce {
                stopped.wrappedValue = u
            } else {
                state.wrappedValue = .failed("The page sent this view to \(WebConsoleOrigin.shown(u)), which is not the console’s own address, so it was stopped.")
            }
        }

        func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
            loadedOnce = true
            state.wrappedValue = .loaded
        }
        func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { failed(e) }
        func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { failed(e) }

        /// The challenge is for the console's own origin (scheme, host, port), so neither a pin nor the sign-in is
        /// ever used for another address (a frame or anything else the page loads from elsewhere).
        func onOrigin(_ s: URLProtectionSpace) -> Bool {
            guard let origin, let p = s.protocol, let u = URL(string: "\(p)://\(s.host):\(s.port)/") else { return false }
            return origin.allows(u)
        }

        /// Certificates (`WebConsolePins`) and standard sign-in challenges (HTTP Basic and Digest: the saved sign-in).
        func webView(_ w: WKWebView, didReceive c: URLAuthenticationChallenge,
                     completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let s = c.protectionSpace
            guard onOrigin(s) else { return completionHandler(.performDefaultHandling, nil) }
            switch s.authenticationMethod {
            case NSURLAuthenticationMethodServerTrust:
                guard let t = s.serverTrust else { return completionHandler(.performDefaultHandling, nil) }
                SecTrustEvaluateAsyncWithError(t, .main) { [self] _, ok, _ in
                    let (d, cred) = serverTrustAnswer(t, systemTrusts: ok)
                    completionHandler(d, cred)
                }
            case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest:
                let (d, cred) = signInAnswer(s, failures: c.previousFailureCount)
                completionHandler(d, cred)
            default:
                completionHandler(.performDefaultHandling, nil)
            }
        }

        /// A certificate on the console's origin: the system's check, else the pin, else the question (the load stops
        /// and the screen asks; trusting pins it and loads again).
        func serverTrustAnswer(_ t: SecTrust, systemTrusts: Bool) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            let fp = WebConsolePins.fingerprint(t)
            let pin = WebConsolePins.pin(id, at: origin?.key, in: pins)
            switch WebConsolePins.decide(systemTrusts: systemTrusts, fingerprint: fp, pin: pin) {
            case .system:
                return (.performDefaultHandling, nil)
            case .pinned:
                return (.useCredential, URLCredential(trust: t))
            case let .ask(changed):
                let leaf = (SecTrustCopyCertificateChain(t) as? [SecCertificate])?.first
                question.wrappedValue = WebConsoleTrustQuestion(fingerprint: fp ?? "",
                                                                subject: leaf.flatMap { SecCertificateCopySubjectSummary($0) as String? },
                                                                changed: changed, origin: origin?.key)
                return (.cancelAuthenticationChallenge, nil)
            }
        }

        /// A standard sign-in challenge on the console's origin: the saved sign-in, once. Basic sends the password
        /// readable, so it is answered only over https; Digest does not. Kept for this load only (`.none`).
        func signInAnswer(_ s: URLProtectionSpace, failures: Int) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            let basic = s.authenticationMethod == NSURLAuthenticationMethodHTTPBasic
            if basic && s.protocol?.lowercased() != "https" {
                state.wrappedValue = .failed("This page asks for a sign-in over plain http://, which would send the password readable. Use its https:// address.")
                return (.cancelAuthenticationChallenge, nil)
            }
            // Only a sign-in saved for this page's own origin: one saved for an earlier address is never sent here.
            guard let key = origin?.key, let saved = signIn(key), !(saved.user.isEmpty && saved.password.isEmpty) else {
                state.wrappedValue = .failed("This page asks for a user name and password. Save them under Sign In in this computer’s settings (ⓘ).")
                return (.cancelAuthenticationChallenge, nil)
            }
            guard failures == 0 else {
                state.wrappedValue = .failed("The page did not accept the saved user name and password. Check them in this computer’s settings (ⓘ).")
                return (.cancelAuthenticationChallenge, nil)
            }
            return (.useCredential, URLCredential(user: saved.user, password: saved.password, persistence: .none))
        }

        private func failed(_ e: Error) {
            let ns = e as NSError
            if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return }
            // Our own stop (a destination off the console's origin): already shown.
            // WebKit reports it as "Frame load interrupted" (102) in its older "WebKitErrorDomain", not WKErrorDomain
            // (found by the step 2 pictures: that text replaced the stop's own words).
            if ns.code == 102, ns.domain == WKErrorDomain || ns.domain == "WebKitErrorDomain" { return }
            // The certificate question is showing: that is the answer.
            if question.wrappedValue != nil { return }
            // A sign-in we declined: its own words are already showing.
            if case .failed = state.wrappedValue, ns.code == NSURLErrorUserCancelledAuthentication { return }
            state.wrappedValue = .failed(WebConsolePage.plain(ns))
        }
    }

    /// The load errors in plain words.
    static func plain(_ e: NSError) -> String {
        guard e.domain == NSURLErrorDomain else { return e.localizedDescription }
        switch e.code {
        case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateNotYetValid,
             NSURLErrorSecureConnectionFailed:
            return "The page’s certificate could not be checked, and it did not offer one to trust."
        case NSURLErrorAppTransportSecurityRequiresSecureConnection:
            return "This page is plain http://, which this build of Duo Desktop does not open. Use its https:// address."
        case NSURLErrorCannotConnectToHost, NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorNetworkConnectionLost,
             NSURLErrorNotConnectedToInternet:
            return "No answer from the page. Check the address, and that this iPhone can reach it."
        default:
            return e.localizedDescription
        }
    }
}
