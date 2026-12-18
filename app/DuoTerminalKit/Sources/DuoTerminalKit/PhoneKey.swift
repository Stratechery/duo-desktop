import CryptoKit
import Foundation
import NIOSSH
import Security

/// The phone's own SSH key (P-256): in the Secure Enclave where there is one, otherwise a Keychain item; a plain
/// file for tests and the probe. Only the public half ever leaves the device.
public struct PhoneKey: @unchecked Sendable {
    public let sshKey: NIOSSHPrivateKey
    public let publicKeyText: String   // "ecdsa-sha2-nistp256 AAAA…" (no comment)
    public let kind: String            // "Secure Enclave", "Keychain", "file"

    public init(software k: P256.Signing.PrivateKey, kind: String) {
        sshKey = NIOSSHPrivateKey(p256Key: k)
        publicKeyText = SSHKeyText.line(sshKey.publicKey)
        self.kind = kind
    }
    init(enclave k: SecureEnclave.P256.Signing.PrivateKey) {
        sshKey = NIOSSHPrivateKey(secureEnclaveP256Key: k)
        publicKeyText = SSHKeyText.line(sshKey.publicKey)
        kind = "Secure Enclave"
    }

    /// The line for `authorized_keys`.
    public func authorizedKeysLine(comment: String) -> String { "\(publicKeyText) \(comment)" }

    /// A throwaway key kept in a file (tests, the probe, the simulator).
    public static func file(_ url: URL) throws -> PhoneKey {
        if let d = try? Data(contentsOf: url) {
            return PhoneKey(software: try P256.Signing.PrivateKey(rawRepresentation: d), kind: "file")
        }
        let k = P256.Signing.PrivateKey()
        try k.rawRepresentation.write(to: url, options: [.atomic, .completeFileProtection])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return PhoneKey(software: k, kind: "file")
    }

    /// The SHA-256 fingerprint of the public key ("SHA256:…"), as `ssh-keygen -l` prints it.
    /// each Mac's key record remembers it, so a different key on this phone makes the record stale.
    public var fingerprint: String { SSHKeyText.fingerprint(publicKeyText) }

    /// The phone's key, made once and kept: Secure Enclave when available, else a Keychain item.
    /// a failed read is not "no key". Only a genuinely missing item creates a
    /// key; only proven-invalid data is replaced, by making and checking the new key first and then updating the
    /// exact item's data; a temporary failure is thrown and nothing changes.
    public static func device(tag: String = "com.example.duodesktop.ssh-key") throws -> PhoneKey {
        try PhoneKeyVault.shared.load(tag: tag)
    }
}

/// What reading the key's Keychain item found.
public enum PhoneKeyRead: Equatable, Sendable {
    case found(Data)
    /// `errSecItemNotFound`: there is no item.
    case notFound
    /// Any other status (locked, interaction not allowed, …): try again later; never a reason to make a new key.
    case failure(OSStatus)
}

/// What rebuilding a key from the stored data came to.
public enum PhoneKeyDecode {
    case key(PhoneKey)
    /// The data can never make a key (malformed, a handle this enclave rejects as invalid): it may be replaced.
    case invalid(Error)
    /// The enclave could not use it right now: kept, retried later.
    case temporary(Error)
}

public enum PhoneKeyError: Error, Equatable, CustomStringConvertible {
    case unavailable(OSStatus)
    case temporary(String)
    case writeFailed(OSStatus)
    case checkFailed
    public var description: String {
        switch self {
        case let .unavailable(s): "This phone's key could not be read right now (\(s)). Try again."
        case let .temporary(e): "This phone's key could not be used right now (\(e)). Try again."
        case let .writeFailed(s): "This phone's key could not be saved (\(s)). The old item is kept."
        case .checkFailed: "A new key failed its own check and was not saved."
        }
    }
}

/// The Keychain item, swappable for tests.
public protocol PhoneKeyStore: Sendable {
    func read(_ tag: String) -> PhoneKeyRead
    func add(_ tag: String, _ data: Data) -> OSStatus
    /// Replaces only `kSecValueData` of the exact existing item.
    func update(_ tag: String, _ data: Data) -> OSStatus
}

public struct KeychainPhoneKeyStore: PhoneKeyStore {
    public init() {}
    private func base(_ tag: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: tag]
    }
    public func read(_ tag: String) -> PhoneKeyRead {
        var q = base(tag)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let s = SecItemCopyMatching(q as CFDictionary, &out)
        switch s {
        case errSecSuccess: return (out as? Data).map { .found($0) } ?? .found(Data())
        case errSecItemNotFound: return .notFound
        default: return .failure(s)
        }
    }
    public func add(_ tag: String, _ data: Data) -> OSStatus {
        var q = base(tag)
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil)
    }
    public func update(_ tag: String, _ data: Data) -> OSStatus {
        SecItemUpdate(base(tag) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    }
}

/// Loads, creates and replaces the phone's key, one caller at a time (concurrent callers converge on the
/// stored key). The published key is cached only after it is stored.
public final class PhoneKeyVault: @unchecked Sendable {
    public static let shared = PhoneKeyVault()

    let store: PhoneKeyStore
    let decode: (Data) -> PhoneKeyDecode
    /// A new key and the data to store for it.
    let make: () throws -> (PhoneKey, Data)
    private let lock = NSLock()
    private var cached: [String: PhoneKey] = [:]

    public init(store: PhoneKeyStore = KeychainPhoneKeyStore(),
                decode: @escaping (Data) -> PhoneKeyDecode = PhoneKeyVault.decodeStored,
                make: @escaping () throws -> (PhoneKey, Data) = PhoneKeyVault.makeNew) {
        self.store = store; self.decode = decode; self.make = make
    }

    public func load(tag: String) throws -> PhoneKey {
        lock.lock(); defer { lock.unlock() }
        if let k = cached[tag] { return k }
        switch store.read(tag) {
        case let .failure(s):
            throw PhoneKeyError.unavailable(s)
        case .notFound:
            let (k, d) = try makeChecked()
            let s = store.add(tag, d)
            if s == errSecDuplicateItem {
                // Someone else stored one meanwhile (another process): use the stored key, never two.
                if case let .found(d2) = store.read(tag), case let .key(k2) = decode(d2) { cached[tag] = k2; return k2 }
                throw PhoneKeyError.writeFailed(s)
            }
            guard s == errSecSuccess else { throw PhoneKeyError.writeFailed(s) }
            cached[tag] = k
            return k
        case let .found(d):
            switch decode(d) {
            case let .key(k):
                cached[tag] = k
                return k
            case let .temporary(e):
                throw PhoneKeyError.temporary("\(e)")
            case .invalid:
                let (k, nd) = try makeChecked()
                let s = store.update(tag, nd)
                guard s == errSecSuccess else { throw PhoneKeyError.writeFailed(s) }
                cached[tag] = k
                return k
            }
        }
    }

    private func makeChecked() throws -> (PhoneKey, Data) {
        let (k, d) = try make()
        guard case let .key(back) = decode(d), back.publicKeyText == k.publicKeyText else { throw PhoneKeyError.checkFailed }
        return (k, d)
    }

    /// A software key is its 32 raw bytes; anything else is a Secure Enclave handle.
    public static func decodeStored(_ d: Data) -> PhoneKeyDecode {
        if d.count == 32 {
            do { return .key(PhoneKey(software: try P256.Signing.PrivateKey(rawRepresentation: d), kind: "Keychain")) }
            catch { return .invalid(error) }
        }
        guard SecureEnclave.isAvailable else { return .invalid(PhoneKeyError.checkFailed) }
        guard !d.isEmpty else { return .invalid(PhoneKeyError.checkFailed) }
        do { return .key(PhoneKey(enclave: try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: d))) }
        catch let e as CryptoKitError {
            switch e {
            case .incorrectKeySize, .incorrectParameterSize, .invalidParameter: return .invalid(e)
            default: return .temporary(e)   // e.g. the enclave refused it now; never thrown away on a guess
            }
        } catch { return .temporary(error) }
    }

    public static func makeNew() throws -> (PhoneKey, Data) {
        if SecureEnclave.isAvailable {
            let k = try SecureEnclave.P256.Signing.PrivateKey()   // an opaque handle; the key never leaves the enclave
            return (PhoneKey(enclave: k), k.dataRepresentation)
        }
        let k = P256.Signing.PrivateKey()
        return (PhoneKey(software: k, kind: "Keychain"), k.rawRepresentation)
    }
}
