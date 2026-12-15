import Foundation
import ProxySwitchAdapters
import ProxySwitchApplication
import ProxySwitchPresentation
import Security
import Testing
@testable import ProxySwitchShell

/// The store's steps over a fake login keychain. The real keychain is never
/// written here; only the shape of the queries it would get is checked.
@Suite struct KeychainTrustStoreTests {
    static func der(_ pem: String) -> Data { CertificateInspector.der(fromPEM: Data(pem.utf8))! }
    static let mine = der("""
-----BEGIN CERTIFICATE-----
MIIBhDCCASqgAwIBAgIUHE5CcWwP4pybwTcrtRRSvpK5TvIwCgYIKoZIzj0EAwIw
JzElMCMGA1UEAwwcUHJveHkgU3dpdGNoIFRlc3QgRml4dHVyZSBDQTAgFw0yNjEy
MTQxMDQ0NTlaGA8yMTI2MTEyMDEwNDQ1OVowJzElMCMGA1UEAwwcUHJveHkgU3dp
dGNoIFRlc3QgRml4dHVyZSBDQTBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABHr5
BqvZWMeFzZWBA6Y6JO6u8poyW+JMgC5/395nWbJfRnJ/vgc/TCL1hJkoUkB6m2aZ
npl6YKMtE29a0Qsfm8ijMjAwMB0GA1UdDgQWBBSSjE1em9++gOhWGnDjFHfocPp1
zTAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0gAMEUCIEzkyeb+0oSF5skN
3FMXFjSXrz22hYP6QCwNaHMkrbZfAiEAj6SszmOmTTvwlt7cc/OnE3LWUaoOhJUI
+6FHNai4Ezg=
-----END CERTIFICATE-----
""")
    static let other = der("""
-----BEGIN CERTIFICATE-----
MIIBgzCCASqgAwIBAgIUP4UxnOny253BCvWk8z4ZXN9netIwCgYIKoZIzj0EAwIw
JzElMCMGA1UEAwwcUHJveHkgU3dpdGNoIFRlc3QgRml4dHVyZSBDQTAgFw0yNjEy
MTQxNTI0MTlaGA8yMTI2MTEyMDE1MjQxOVowJzElMCMGA1UEAwwcUHJveHkgU3dp
dGNoIFRlc3QgRml4dHVyZSBDQTBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABEH7
XvbFwBD5pIPJMMHSzEkqeLWQkSXAP1+IUWB+K5ixvRYdUwp7xFEW+01SjAtKByla
d2uuFZbu50gsgkKxVVWjMjAwMB0GA1UdDgQWBBQnlQFLWRECOztsJiHoKBEeOV5W
0TAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0cAMEQCIB0dQAnAblezPIS6
EMOEXxWE7kHKWUK6MpIt3tLMOv4SAiBv9VkMyq+WfRU5Nl9oMQepKqKQ7BAEOKFo
0v+bXkxK3Q==
-----END CERTIFICATE-----
""")

    final class FakeLogin: CertificateKeychain {
        var stored: [Data]
        var addAnswer: OSStatus
        private(set) var trustSet = 0
        private(set) var deleted: [Data] = []

        init(stored: [Data] = [], addAnswer: OSStatus = errSecSuccess) {
            self.stored = stored
            self.addAnswer = addAnswer
        }

        func add(_ certificate: SecCertificate) -> OSStatus {
            if addAnswer == errSecSuccess { stored.append(SecCertificateCopyData(certificate) as Data) }
            return addAnswer
        }

        func certificates() -> (OSStatus, [SecCertificate]) {
            stored.isEmpty ? (errSecItemNotFound, []) : (errSecSuccess, stored.map { SecCertificateCreateWithData(nil, $0 as CFData)! })
        }

        func delete(_ item: SecCertificate) -> OSStatus {
            let bytes = SecCertificateCopyData(item) as Data
            deleted.append(bytes)
            stored.removeAll { $0 == bytes }
            return errSecSuccess
        }

        func setSSLTrust(_ certificate: SecCertificate) -> OSStatus {
            trustSet += 1
            return errSecSuccess
        }

        func removeTrust(_ certificate: SecCertificate) -> OSStatus { errSecItemNotFound }
    }

    @Test func aDuplicateThatIsAnotherCertificateIsNotTrusted() {
        let login = FakeLogin(stored: [Self.other], addAnswer: errSecDuplicateItem)
        guard case .failed = KeychainTrustStore.install(Self.mine, in: login) else { Issue.record("trusted past another certificate"); return }
        #expect(login.trustSet == 0)
    }

    @Test func aDuplicateWithTheSameBytesIsTrusted() {
        let login = FakeLogin(stored: [Self.mine], addAnswer: errSecDuplicateItem)
        #expect(KeychainTrustStore.install(Self.mine, in: login) == .done)
        #expect(login.trustSet == 1)
    }

    @Test func removalDeletesOnlyItemsWithTheSameBytes() {
        let login = FakeLogin(stored: [Self.other, Self.mine])
        #expect(KeychainTrustStore.remove(Self.mine, from: login) == .done)
        #expect(login.deleted == [Self.mine])
        #expect(login.stored == [Self.other])
    }

    @Test func queriesNameTheLoginKeychainAlone() throws {
        // Opening only makes a reference; nothing in the keychain is read or written.
        guard let login = LoginKeychain.open() else { return }
        let certificate = try #require(SecCertificateCreateWithData(nil, Self.mine as CFData))
        let search = LoginKeychain.certificatesQuery(in: login)
        let list = try #require(search[kSecMatchSearchList as String] as? [SecKeychain])
        #expect(list.count == 1 && CFEqual(list[0], login))
        let add = LoginKeychain.addQuery(certificate, to: login)
        let target = try #require(add[kSecUseKeychain as String])
        #expect(CFEqual(target as CFTypeRef, login))
    }
}
