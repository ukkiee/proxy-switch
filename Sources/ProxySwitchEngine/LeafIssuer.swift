import Crypto
import Darwin
import Foundation
import NIOSSL
import Synchronization
import SwiftASN1
import X509

/// Signs a site certificate per host on demand and keeps the TLS context in
/// memory only. It refuses any host `isRouted` turns down, so a CONNECT or SNI
/// outside the rules never gets a certificate.
public final class LeafIssuer: @unchecked Sendable {
    /// Back-dating covers a client clock that runs behind this Mac's.
    public static let clockSkew: TimeInterval = 3600
    /// Under a year from notBefore to notAfter, inside the 398 days browsers accept.
    public static let lifetime: TimeInterval = 365 * 24 * 3600 - 2 * clockSkew
    /// A wildcard rule can bring many hosts; past this the cache starts over.
    public static let cacheLimit = 512

    public enum IssueError: Error, Equatable, Sendable {
        case hostNotRouted(String)
        case signingFailed(String)
    }

    struct Entry {
        let certificate: Certificate
        let context: NIOSSLContext
    }

    private let authority: CertificateAuthority
    private let leafKey: P256.Signing.PrivateKey
    private let leafKeyForTLS: NIOSSLPrivateKey
    private let isRouted: @Sendable (String) -> Bool
    private let cache = Mutex<[String: Entry]>([:])

    /// One key serves every host: signing is cheap, and the key never leaves memory.
    public init(authority: CertificateAuthority, isRouted: @escaping @Sendable (String) -> Bool) throws {
        self.authority = authority
        self.isRouted = isRouted
        leafKey = P256.Signing.PrivateKey()
        leafKeyForTLS = try NIOSSLPrivateKey(bytes: Array(leafKey.pemRepresentation.utf8), format: .pem)
    }

    public func serverContext(for host: String, now: Date = Date()) throws(IssueError) -> NIOSSLContext {
        try entry(for: host, now: now).context
    }

    func entry(for host: String, now: Date = Date()) throws(IssueError) -> Entry {
        let host = host.lowercased()
        guard isRouted(host) else { throw .hostNotRouted(host) }
        if let cached = cache.withLock({ $0[host] }),
           cached.certificate.notValidAfter > now.addingTimeInterval(24 * 3600) {
            return cached
        }
        let made: Entry
        do {
            made = try issue(for: host, now: now)
        } catch {
            throw .signingFailed(String(describing: error))
        }
        cache.withLock { entries in
            if entries.count >= Self.cacheLimit { entries.removeAll() }
            entries[host] = made
        }
        return made
    }

    private func issue(for host: String, now: Date) throws -> Entry {
        let notBefore = now.addingTimeInterval(-Self.clockSkew)
        let notAfter = min(notBefore.addingTimeInterval(Self.lifetime), authority.certificate.notValidAfter)
        let name = SubjectAlternativeNames([Self.subjectName(for: host)])
        let certificate = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: Certificate.PublicKey(leafKey.publicKey),
            notValidBefore: notBefore,
            notValidAfter: notAfter,
            issuer: authority.certificate.subject,
            subject: try DistinguishedName { CommonName(host) },
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true))
                try ExtendedKeyUsage([.serverAuth])
                name
                AuthorityKeyIdentifier(keyIdentifier: SubjectKeyIdentifier(hash: authority.certificate.publicKey).keyIdentifier)
            },
            issuerPrivateKey: Certificate.PrivateKey(authority.privateKey)
        )
        var serializer = DER.Serializer()
        try serializer.serialize(certificate)
        let leaf = try NIOSSLCertificate(bytes: serializer.serializedBytes, format: .der)
        var configuration = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(leaf)],
            privateKey: .privateKey(leafKeyForTLS)
        )
        configuration.applicationProtocols = ["http/1.1"]
        return Entry(certificate: certificate, context: try NIOSSLContext(configuration: configuration))
    }

    /// An IPv4 host is named by address, anything else by DNS name.
    static func subjectName(for host: String) -> GeneralName {
        var address = in_addr()
        if inet_pton(AF_INET, host, &address) == 1 {
            let bytes = withUnsafeBytes(of: address.s_addr) { Array($0) }
            return .ipAddress(ASN1OctetString(contentBytes: bytes[...]))
        }
        return .dnsName(host)
    }
}
