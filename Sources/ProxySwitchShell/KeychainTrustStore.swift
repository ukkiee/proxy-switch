import Foundation
import ProxySwitchPresentation
import Security

/// User-domain trust in the login keychain through the Security framework.
/// The admin domain is never touched, so there is no sudo and no helper;
/// macOS asks the person to approve the change.
public struct KeychainTrustStore: TrustStore {
    public init() {}

    public func install(certificateDER: Data) async -> TrustChange {
        // The calls block until the person answers the prompt.
        await Task.detached { Self.installNow(certificateDER) }.value
    }

    public func remove(certificateDER: Data) async -> TrustChange {
        await Task.detached { Self.removeNow(certificateDER) }.value
    }

    private static func installNow(_ der: Data) -> TrustChange {
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else { return .failed("not a DER certificate") }
        let add: [String: Any] = [kSecClass as String: kSecClassCertificate, kSecValueRef as String: certificate]
        let added = SecItemAdd(add as CFDictionary, nil)
        guard added == errSecSuccess || added == errSecDuplicateItem else { return .failed("SecItemAdd \(added)") }
        // The same single SSL entry `security add-trusted-cert -r trustRoot -p ssl` writes.
        let settings: [[String: Any]] = [[
            kSecTrustSettingsPolicy as String: SecPolicyCreateSSL(true, nil),
            kSecTrustSettingsResult as String: NSNumber(value: SecTrustSettingsResult.trustRoot.rawValue),
        ]]
        return change(SecTrustSettingsSetTrustSettings(certificate, .user, settings as CFArray), call: "SecTrustSettingsSetTrustSettings")
    }

    private static func removeNow(_ der: Data) -> TrustChange {
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else { return .failed("not a DER certificate") }
        let trust = SecTrustSettingsRemoveTrustSettings(certificate, .user)
        if trust != errSecItemNotFound, case let outcome = change(trust, call: "SecTrustSettingsRemoveTrustSettings"), outcome != .done {
            return outcome
        }
        // A certificate made from DER is not a keychain item, and the login keychain
        // refuses it as kSecValueRef (errSecInvalidItemRef): delete the stored items.
        let search: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnRef as String: true,
        ]
        var found: CFTypeRef?
        let looked = SecItemCopyMatching(search as CFDictionary, &found)
        if looked == errSecItemNotFound { return .done }
        guard looked == errSecSuccess, let items = found as? [SecCertificate] else { return .failed("SecItemCopyMatching \(looked)") }
        for item in items where SecCertificateCopyData(item) as Data == der {
            let query: [String: Any] = [kSecClass as String: kSecClassCertificate, kSecMatchItemList as String: [item]]
            let deleted = SecItemDelete(query as CFDictionary)
            guard deleted == errSecSuccess || deleted == errSecItemNotFound else { return .failed("SecItemDelete \(deleted)") }
        }
        return .done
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
