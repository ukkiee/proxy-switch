import Crypto
import Darwin
import Foundation
import ProxySwitchCore
import SwiftASN1
import X509

/// The local CA the engine signs site certificates with. Onboarding creates it
/// once; the engine only loads it and never makes a new one on its own, since a
/// fresh CA would not be the one the user trusted.
public struct CertificateAuthority: @unchecked Sendable {
    public static let keyFileName = "ca-key.pem"
    public static let certificateFileName = "ca-cert.pem"
    public static let certificateDERFileName = "ca-cert.der"
    /// Two years: a key copied off this Mac stops being useful on its own.
    /// The app's certificate check sends an expired CA back to onboarding.
    public static let lifetime: TimeInterval = 2 * 365 * 24 * 3600

    public let certificate: Certificate
    let privateKey: P256.Signing.PrivateKey

    public static func keyPath(in directory: String) -> String { directory + "/" + keyFileName }
    public static func certificatePath(in directory: String) -> String { directory + "/" + certificateFileName }
    public static func certificateDERPath(in directory: String) -> String { directory + "/" + certificateDERFileName }

    /// Makes a P-256 CA and writes its key (PEM, 0600) and certificate (PEM and
    /// DER) into `directory`, creating the folder owner-only and excluded from
    /// Time Machine, since a backup copy of the key outlives removing it. Refuses to replace
    /// any of the three files. The files are finished in a folder of their own
    /// first and only then linked into place, so a failure part way leaves
    /// none of them behind to block the next try.
    public static func create(in directory: String, now: Date = Date()) throws(CACreateError) -> CertificateAuthority {
        try create(in: directory, now: now, writeFile: writeNew)
    }

    /// `writeFile` stands in for `writeNew` so a test can fail one write.
    static func create(in directory: String, now: Date,
                       writeFile: (_ bytes: [UInt8], _ path: String, _ mode: mode_t) throws(CACreateError) -> Void) throws(CACreateError) -> CertificateAuthority {
        let paths = [keyPath(in: directory), certificatePath(in: directory), certificateDERPath(in: directory)]
        for path in paths where access(path, F_OK) == 0 { throw .alreadyExists(path: path) }
        do { try LocalFileSystem().createDirectory(directory) } catch { throw .writeFailed(path: error.path, code: error.code) }
        try excludeFromBackup(directory)

        let key = P256.Signing.PrivateKey()
        let certificate: Certificate
        let pem: String
        let der: [UInt8]
        do {
            let name = try DistinguishedName {
                OrganizationName("Proxy Switch")
                CommonName("Proxy Switch Local CA " + randomHex(bytes: 4))
            }
            let publicKey = Certificate.PublicKey(key.publicKey)
            certificate = try Certificate(
                version: .v3,
                serialNumber: Certificate.SerialNumber(),
                publicKey: publicKey,
                notValidBefore: now.addingTimeInterval(-LeafIssuer.clockSkew),
                notValidAfter: now.addingTimeInterval(lifetime),
                issuer: name,
                subject: name,
                signatureAlgorithm: .ecdsaWithSHA256,
                extensions: try Certificate.Extensions {
                    Critical(BasicConstraints.isCertificateAuthority(maxPathLength: 0))
                    Critical(KeyUsage(keyCertSign: true, cRLSign: true))
                    SubjectKeyIdentifier(hash: publicKey)
                },
                issuerPrivateKey: Certificate.PrivateKey(key)
            )
            pem = try certificate.serializeAsPEM().pemString
            var serializer = DER.Serializer()
            try serializer.serialize(certificate)
            der = serializer.serializedBytes
        } catch {
            throw .signingFailed(String(describing: error))
        }
        let staging = directory + "/.creating-" + randomHex(bytes: 8)
        guard mkdir(staging, 0o700) == 0 else { throw .writeFailed(path: staging, code: errno) }
        let staged = paths.map { staging + "/" + ($0 as NSString).lastPathComponent }
        defer {
            for path in staged { unlink(path) }
            rmdir(staging)
        }
        try writeFile(Array(key.pemRepresentation.utf8), staged[0], 0o600)
        try writeFile(Array(pem.utf8), staged[1], 0o644)
        try writeFile(der, staged[2], 0o644)
        // link(2) never replaces a file, unlike rename(2): one that appeared
        // meanwhile stays, and only what this call linked is taken back.
        var published: [String] = []
        for (from, to) in zip(staged, paths) {
            guard link(from, to) == 0 else {
                let code = errno
                for path in published { unlink(path) }
                throw code == EEXIST ? .alreadyExists(path: to) : .writeFailed(path: to, code: code)
            }
            published.append(to)
        }
        return CertificateAuthority(certificate: certificate, privateKey: key)
    }

    /// Reads the key and PEM certificate from `directory`. A file that is not
    /// there is `.missing`, one that is there and does not read is
    /// `.unreadable`, and contents that do not parse or do not belong together
    /// are `.invalid`.
    public static func load(from directory: String, fileSystem: any FileSystem = LocalFileSystem()) throws(CALoadError) -> CertificateAuthority {
        let keyPath = keyPath(in: directory)
        let certificatePath = certificatePath(in: directory)
        let keyData = try read(keyPath, fileSystem)
        try checkPrivate(keyPath)
        let certificateData = try read(certificatePath, fileSystem)
        guard let keyText = String(data: keyData, encoding: .utf8),
              let key = try? P256.Signing.PrivateKey(pemRepresentation: keyText)
        else { throw .invalid(path: keyPath, reason: .keyDoesNotParse) }
        guard let certificateText = String(data: certificateData, encoding: .utf8),
              let certificate = try? Certificate(pemEncoded: certificateText)
        else { throw .invalid(path: certificatePath, reason: .certificateDoesNotParse) }
        guard certificate.publicKey == Certificate.PublicKey(key.publicKey) else {
            throw .invalid(path: certificatePath, reason: .keyDoesNotMatchCertificate)
        }
        guard case .isCertificateAuthority? = try? certificate.extensions.basicConstraints else { throw .invalid(path: certificatePath, reason: .notACertificateAuthority) }
        return CertificateAuthority(certificate: certificate, privateKey: key)
    }

    /// The key must be a plain file of this user's that no group or other
    /// account can open: one that was copied, synced or chmodded open may
    /// already be in other hands, and signing with it would hide that.
    static func checkPrivate(_ path: String) throws(CALoadError) {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw .unreadable(path: path, code: errno) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw .keyExposed(path: path, reason: .notAPlainFile) }
        guard info.st_uid == getuid() else { throw .keyExposed(path: path, reason: .ownedByAnotherUser) }
        guard info.st_mode & 0o077 == 0 else { throw .keyExposed(path: path, reason: .openToOthers) }
    }

    static func excludeFromBackup(_ directory: String) throws(CACreateError) {
        var url = URL(fileURLWithPath: directory, isDirectory: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try url.setResourceValues(values)
        } catch {
            let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
            let code = underlying?.domain == NSPOSIXErrorDomain ? Int32(underlying?.code ?? Int(EIO)) : EIO
            throw .writeFailed(path: directory, code: code)
        }
    }

    private static func read(_ path: String, _ fileSystem: any FileSystem) throws(CALoadError) -> Data {
        do {
            return try fileSystem.read(path)
        } catch {
            switch error {
            case .notFound: throw .missing(path: path)
            case .failed(let code): throw .unreadable(path: path, code: code)
            }
        }
    }

    static func writeNew(_ bytes: [UInt8], _ path: String, _ mode: mode_t) throws(CACreateError) {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode)
        guard fd >= 0 else {
            let code = errno
            throw code == EEXIST ? .alreadyExists(path: path) : .writeFailed(path: path, code: code)
        }
        defer { close(fd) }
        var offset = 0
        while offset < bytes.count {
            let count = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + offset, bytes.count - offset) }
            if count < 0 {
                if errno == EINTR { continue }
                throw .writeFailed(path: path, code: errno)
            }
            offset += count
        }
        guard fsync(fd) == 0 else { throw .writeFailed(path: path, code: errno) }
    }
}

public enum CACreateError: Error, Equatable, Sendable {
    case alreadyExists(path: String)
    case writeFailed(path: String, code: Int32)
    case signingFailed(String)
}

public enum CALoadError: Error, Equatable, Sendable {
    case missing(path: String)
    case unreadable(path: String, code: Int32)
    case invalid(path: String, reason: Reason)
    /// The key file is not private to this user (`checkPrivate`).
    case keyExposed(path: String, reason: Exposure)

    public enum Reason: String, Equatable, Sendable {
        case keyDoesNotParse, certificateDoesNotParse, keyDoesNotMatchCertificate, notACertificateAuthority
    }

    public enum Exposure: String, Equatable, Sendable {
        case notAPlainFile, ownedByAnotherUser, openToOthers
    }
}

func randomHex(bytes count: Int) -> String {
    var generator = SystemRandomNumberGenerator()
    return (0..<count).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
}
