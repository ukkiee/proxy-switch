import Foundation
import ProxySwitchAdapters
import ProxySwitchApplication
import ProxySwitchPresentation
import Security

/// User-domain trust in the login keychain through the Security framework.
/// The admin domain is never touched, so there is no sudo and no helper;
/// macOS asks the person to approve the change.
public struct KeychainTrustStore: TrustStore {
    private let keychain: @Sendable () -> (any CertificateKeychain)?

    public init() {
        keychain = { LoginKeychain.open().map(LoginCertificateKeychain.init) }
    }

    init(keychain: @escaping @Sendable () -> (any CertificateKeychain)?) {
        self.keychain = keychain
    }

    public func install(certificateDER: Data) async -> TrustChange {
        // The calls block until the person answers the prompt.
        let keychain = self.keychain
        return await Task.detached {
            guard let login = keychain() else { return .failed("the login keychain did not open") }
            return Self.install(certificateDER, in: login)
        }.value
    }

    public func remove(certificateDER: Data) async -> TrustChange {
        let keychain = self.keychain
        return await Task.detached {
            guard let login = keychain() else { return .failed("the login keychain did not open") }
            return Self.remove(certificateDER, from: login)
        }.value
    }

    static func install(_ der: Data, in keychain: any CertificateKeychain) -> TrustChange {
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else { return .failed("not a DER certificate") }
        let added = keychain.add(certificate)
        guard added == errSecSuccess || added == errSecDuplicateItem else { return .failed("SecItemAdd \(added)") }
        if added == errSecDuplicateItem {
            // A duplicate is judged by issuer and serial number, not the whole
            // DER: trust only once these exact bytes are known to be there.
            switch stored(der, in: keychain) {
            case .failure(let failure): return failure.change
            case .success(let items) where items.isEmpty:
                return .failed("the login keychain holds another certificate with this issuer and serial number")
            case .success: break
            }
        }
        return change(keychain.setSSLTrust(certificate), call: "SecTrustSettingsSetTrustSettings")
    }

    static func remove(_ der: Data, from keychain: any CertificateKeychain) -> TrustChange {
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else { return .failed("not a DER certificate") }
        let trust = keychain.removeTrust(certificate)
        if trust != errSecItemNotFound, case let outcome = change(trust, call: "SecTrustSettingsRemoveTrustSettings"), outcome != .done {
            return outcome
        }
        let items: [SecCertificate]
        switch stored(der, in: keychain) {
        case .failure(let failure): return failure.change
        case .success(let found): items = found
        }
        for item in items {
            let deleted = keychain.delete(item)
            guard deleted == errSecSuccess || deleted == errSecItemNotFound else { return .failed("SecItemDelete \(deleted)") }
        }
        return .done
    }

    private struct LookupFailed: Error {
        let change: TrustChange
    }

    /// The stored items in `keychain` whose bytes are `der`.
    private static func stored(_ der: Data, in keychain: any CertificateKeychain) -> Result<[SecCertificate], LookupFailed> {
        let (status, items) = keychain.certificates()
        if status == errSecItemNotFound { return .success([]) }
        guard status == errSecSuccess else { return .failure(LookupFailed(change: .failed("SecItemCopyMatching \(status)"))) }
        return .success(items.filter { SecCertificateCopyData($0) as Data == der })
    }

    private static func change(_ status: OSStatus, call: String) -> TrustChange {
        switch status {
        case errSecSuccess: .done
        // Cancelled or refused at the password prompt.
        case errAuthorizationCanceled, errAuthorizationDenied, errSecUserCanceled, errSecAuthFailed: .denied
        default: .failed("\(call) \(status)")
        }
    }
}

/// One keychain's certificate items and the user-domain trust settings.
protocol CertificateKeychain {
    func add(_ certificate: SecCertificate) -> OSStatus
    /// Every certificate item in this keychain alone.
    func certificates() -> (OSStatus, [SecCertificate])
    func delete(_ item: SecCertificate) -> OSStatus
    func setSSLTrust(_ certificate: SecCertificate) -> OSStatus
    func removeTrust(_ certificate: SecCertificate) -> OSStatus
}

struct LoginCertificateKeychain: CertificateKeychain {
    let keychain: SecKeychain

    func add(_ certificate: SecCertificate) -> OSStatus {
        SecItemAdd(LoginKeychain.addQuery(certificate, to: keychain) as CFDictionary, nil)
    }

    func certificates() -> (OSStatus, [SecCertificate]) {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(LoginKeychain.certificatesQuery(in: keychain) as CFDictionary, &found)
        guard status == errSecSuccess else { return (status, []) }
        guard let items = found as? [SecCertificate] else { return (errSecInternalComponent, []) }
        return (status, items)
    }

    func delete(_ item: SecCertificate) -> OSStatus {
        // A certificate made from DER is not a keychain item, and the login keychain
        // refuses it as kSecValueRef (errSecInvalidItemRef): delete the stored item.
        let query: [String: Any] = [kSecClass as String: kSecClassCertificate, kSecMatchItemList as String: [item]]
        return SecItemDelete(query as CFDictionary)
    }

    func setSSLTrust(_ certificate: SecCertificate) -> OSStatus {
        // The same single SSL entry `security add-trusted-cert -r trustRoot -p ssl` writes.
        let settings: [[String: Any]] = [[
            kSecTrustSettingsPolicy as String: SecPolicyCreateSSL(true, nil),
            kSecTrustSettingsResult as String: NSNumber(value: SecTrustSettingsResult.trustRoot.rawValue),
        ]]
        return SecTrustSettingsSetTrustSettings(certificate, .user, settings as CFArray)
    }

    func removeTrust(_ certificate: SecCertificate) -> OSStatus {
        SecTrustSettingsRemoveTrustSettings(certificate, .user)
    }
}
