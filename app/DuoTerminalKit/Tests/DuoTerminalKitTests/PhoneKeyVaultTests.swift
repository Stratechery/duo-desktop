import CryptoKit
import Foundation
import Security
import XCTest
@testable import DuoTerminalKit

/// the phone's key survives read and replacement failures (injected outcomes;
/// this does not prove Secure Enclave behaviour after a real erase).
final class PhoneKeyVaultTests: XCTestCase {
    final class FakeStore: PhoneKeyStore, @unchecked Sendable {
        let lock = NSLock()
        var item: Data?
        var readFailure: OSStatus?
        var updateStatus: OSStatus = errSecSuccess
        var adds = 0, updates = 0
        func read(_ tag: String) -> PhoneKeyRead {
            lock.withLock {
                if let f = readFailure { return .failure(f) }
                return item.map { .found($0) } ?? .notFound
            }
        }
        func add(_ tag: String, _ data: Data) -> OSStatus {
            lock.withLock {
                adds += 1
                if item != nil { return errSecDuplicateItem }
                item = data; return errSecSuccess
            }
        }
        func update(_ tag: String, _ data: Data) -> OSStatus {
            lock.withLock {
                updates += 1
                guard updateStatus == errSecSuccess else { return updateStatus }
                item = data; return errSecSuccess
            }
        }
    }

    static func software() throws -> (PhoneKey, Data) {
        let k = P256.Signing.PrivateKey()
        return (PhoneKey(software: k, kind: "Keychain"), k.rawRepresentation)
    }

    func testNotFoundCreatesAndStores() throws {
        let s = FakeStore()
        let k = try PhoneKeyVault(store: s, make: Self.software).load(tag: "t")
        XCTAssertEqual(s.adds, 1)
        XCTAssertEqual(try PhoneKeyVault(store: s, make: Self.software).load(tag: "t").fingerprint, k.fingerprint)
    }

    func testValidItemKept() throws {
        let s = FakeStore()
        let (k, d) = try Self.software()
        s.item = d
        XCTAssertEqual(try PhoneKeyVault(store: s, make: Self.software).load(tag: "t").fingerprint, k.fingerprint)
        XCTAssertEqual(s.adds + s.updates, 0)
        XCTAssertEqual(s.item, d)
    }

    func testMalformedItemReplacedByCheckedUpdate() throws {
        let s = FakeStore()
        s.item = Data([1, 2, 3])   // not a software key; on a Mac without an enclave, not a handle either
        let v = PhoneKeyVault(store: s, decode: { d in
            d.count == 3 ? .invalid(PhoneKeyError.checkFailed) : PhoneKeyVault.decodeStored(d)
        }, make: Self.software)
        let k = try v.load(tag: "t")
        XCTAssertEqual(s.updates, 1)
        XCTAssertEqual(s.adds, 0, "replaced in place, never deleted and added")
        XCTAssertEqual(try PhoneKeyVault(store: s, make: Self.software).load(tag: "t").fingerprint, k.fingerprint)
    }

    func testTemporaryReadFailureChangesNothing() {
        let s = FakeStore()
        let (_, d) = try! Self.software()
        s.item = d
        s.readFailure = errSecInteractionNotAllowed
        XCTAssertThrowsError(try PhoneKeyVault(store: s, make: Self.software).load(tag: "t")) {
            XCTAssertEqual($0 as? PhoneKeyError, .unavailable(errSecInteractionNotAllowed))
        }
        XCTAssertEqual(s.adds + s.updates, 0)
        XCTAssertEqual(s.item, d)
    }

    func testTemporaryEnclaveErrorChangesNothing() {
        let s = FakeStore()
        s.item = Data(repeating: 7, count: 64)
        let v = PhoneKeyVault(store: s, decode: { _ in .temporary(PhoneKeyError.checkFailed) }, make: Self.software)
        XCTAssertThrowsError(try v.load(tag: "t")) {
            guard case .temporary? = $0 as? PhoneKeyError else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(s.adds + s.updates, 0)
        XCTAssertEqual(s.item, Data(repeating: 7, count: 64))
    }

    func testFailedUpdateKeepsOldItemAndReports() {
        let s = FakeStore()
        s.item = Data([9])
        s.updateStatus = errSecIO
        let v = PhoneKeyVault(store: s, decode: { d in
            d.count == 1 ? .invalid(PhoneKeyError.checkFailed) : PhoneKeyVault.decodeStored(d)
        }, make: Self.software)
        XCTAssertThrowsError(try v.load(tag: "t")) { XCTAssertEqual($0 as? PhoneKeyError, .writeFailed(errSecIO)) }
        XCTAssertEqual(s.item, Data([9]))
        // Not cached: the next try reads again (and fails the same way, still without touching the item).
        XCTAssertThrowsError(try v.load(tag: "t"))
        XCTAssertEqual(s.item, Data([9]))
    }

    func testConcurrentCreationConverges() throws {
        let s = FakeStore()
        let v = PhoneKeyVault(store: s, make: Self.software)
        var prints = [String](repeating: "", count: 16)
        let plock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 16) { i in
            let f = (try? v.load(tag: "t"))?.fingerprint ?? "error"
            plock.withLock { prints[i] = f }
        }
        XCTAssertEqual(Set(prints).count, 1)
        XCTAssertEqual(s.adds, 1)
        // Two separate vaults (two callers without shared memory) also end on the one stored key.
        let other = try PhoneKeyVault(store: s, make: Self.software).load(tag: "t")
        XCTAssertEqual(other.fingerprint, prints[0])
    }

    func testFingerprintIsSSHKeygenShape() throws {
        let (k, _) = try Self.software()
        XCTAssertTrue(k.fingerprint.hasPrefix("SHA256:"))
        XCTAssertEqual(k.fingerprint, SSHKeyText.fingerprint(k.publicKeyText))
    }
}
