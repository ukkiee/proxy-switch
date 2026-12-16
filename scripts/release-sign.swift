// Signs a release's disk image for the app's update check, and checks a
// signature the way the app does.
//
//   swift scripts/release-sign.swift sign <private-key-file> <dmg>
//   swift scripts/release-sign.swift verify <dmg>
//
// sign writes <dmg>.sig: the Ed25519 signature over the disk image's bytes,
// base64, one line. Upload it beside the disk image as
// ProxySwitch-<version>.dmg.sig. It refuses a key whose public half is not
// the app's, so a signature the app would reject is never written.
//
// verify reads <dmg>.sig and checks it against the app's public key.
//
// The public key is read from the app's source line (UpdateTrust.publicKeyBase64
// in Sources/ProxySwitchApplication/Services/SelfUpdate.swift), so the two
// cannot differ. The private key is only ever an argument: a file holding the
// raw 32-byte seed, that seed in base64, or a PKCS#8 PEM ("BEGIN PRIVATE KEY").
//
// Exit codes: 0 done, 1 the signature or key does not match, 2 the command
// could not run (usage, unreadable file, no key line in the source).

import CryptoKit
import Foundation

struct Setup: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

struct Mismatch: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

let keySource = "Sources/ProxySwitchApplication/Services/SelfUpdate.swift"

func appPublicKey() throws -> Curve25519.Signing.PublicKey {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let path = root.appendingPathComponent(keySource).path
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw Setup("\(path) does not read") }
    let pattern = try NSRegularExpression(pattern: #"^\s*public static let publicKeyBase64 = "([A-Za-z0-9+/=]+)"$"#)
    let lines = text.components(separatedBy: "\n")
    let found = lines.compactMap { line -> String? in
        guard let match = pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range(at: 1), in: line) else { return nil }
        return String(line[range])
    }
    guard found.count == 1 else { throw Setup("expected one publicKeyBase64 line in \(keySource), found \(found.count)") }
    guard let raw = Data(base64Encoded: found[0]), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else {
        throw Setup("the publicKeyBase64 line in \(keySource) is not a 32-byte Ed25519 key")
    }
    return key
}

/// PKCS#8 for Ed25519 is this fixed 16-byte prefix and the 32-byte seed.
let pkcs8Prefix: [UInt8] = [0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20]

func privateKey(_ path: String) throws -> Curve25519.Signing.PrivateKey {
    guard let data = FileManager.default.contents(atPath: path) else { throw Setup("\(path) does not read") }
    var seed: Data?
    if data.count == 32 {
        seed = data
    } else if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) {
        if text.hasPrefix("-----BEGIN PRIVATE KEY-----"), text.hasSuffix("-----END PRIVATE KEY-----") {
            let body = text.components(separatedBy: "\n").filter { !$0.hasPrefix("-----") }.joined()
            if let der = Data(base64Encoded: body), der.count == 48, Array(der.prefix(16)) == pkcs8Prefix { seed = der.suffix(32) }
        } else if let raw = Data(base64Encoded: text), raw.count == 32 {
            seed = raw
        }
    }
    guard let seed, let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else {
        throw Setup("\(path) is not an Ed25519 private key (raw 32 bytes, base64 of them, or PKCS#8 PEM)")
    }
    return key
}

func readDiskImage(_ path: String) throws -> Data {
    guard let data = FileManager.default.contents(atPath: path) else { throw Setup("\(path) does not read") }
    return data
}

func run(_ arguments: [String]) throws {
    switch arguments.first {
    case "sign" where arguments.count == 3:
        let key = try privateKey(arguments[1])
        guard key.publicKey.rawRepresentation == (try appPublicKey()).rawRepresentation else {
            throw Mismatch("this private key does not belong to the app's public key; nothing written")
        }
        let image = try readDiskImage(arguments[2])
        let signature = try key.signature(for: image)
        let out = arguments[2] + ".sig"
        do { try Data((signature.base64EncodedString() + "\n").utf8).write(to: URL(fileURLWithPath: out)) } catch {
            throw Setup("\(out) could not be written: \(error.localizedDescription)")
        }
        print("release-sign: wrote \(out)")
    case "verify" where arguments.count == 2:
        let image = try readDiskImage(arguments[1])
        let sigPath = arguments[1] + ".sig"
        guard let sigData = FileManager.default.contents(atPath: sigPath) else { throw Setup("\(sigPath) does not read") }
        // The same reading as UpdateVerify in the app: one base64 line of 64 bytes.
        guard let text = String(data: sigData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.contains(where: \.isWhitespace), let signature = Data(base64Encoded: text), signature.count == 64
        else { throw Mismatch("\(sigPath) is not one base64 line of a 64-byte signature") }
        guard try appPublicKey().isValidSignature(signature, for: image) else {
            throw Mismatch("\(sigPath) does not verify against the app's public key")
        }
        print("release-sign: \(sigPath) verifies against the app's public key")
    default:
        throw Setup("usage: swift scripts/release-sign.swift sign <private-key-file> <dmg> | verify <dmg>")
    }
}

do {
    try run(Array(CommandLine.arguments.dropFirst()))
} catch let error as Mismatch {
    FileHandle.standardError.write(Data("release-sign: \(error.message)\n".utf8))
    exit(1)
} catch let error as Setup {
    FileHandle.standardError.write(Data("release-sign: \(error.message)\n".utf8))
    exit(2)
} catch {
    FileHandle.standardError.write(Data("release-sign: \(error)\n".utf8))
    exit(2)
}
