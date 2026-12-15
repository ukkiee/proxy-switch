import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation

func rule(_ id: String, _ pattern: String, _ target: RuleTarget, enabled: Bool = true, source: RuleSource = .app, name: String? = nil) -> Rule {
    Rule(id: id, name: name, enabled: enabled, source: source, match: .pattern(pattern, stripPath: false), target: target)
}

func situation(_ power: PowerState, rules: [Rule] = [], problem: Problem.Kind? = nil, notices: [Notice] = [],
               certificate: CertificateStatus? = .ready) -> AppSituation {
    AppSituation(status: ControllerStatus(power: power, problem: problem.map { Problem($0, "x") }, rules: rules, notices: notices),
                 certificate: certificate)
}

/// Files in memory.
final class MemoryFiles: FileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]

    func put(_ path: String, _ text: String) { lock.withLock { files[path] = Data(text.utf8) } }
    func has(_ path: String) -> Bool { lock.withLock { files[path] != nil } }

    func read(_ path: String) throws(FileReadFailure) -> Data {
        guard let data = lock.withLock({ files[path] }) else { throw .notFound }
        return data
    }

    func write(_ data: Data, to path: String) throws(FileWriteFailure) { lock.withLock { files[path] = data } }
    func rename(_ path: String, to destination: String) throws(FileWriteFailure) {
        lock.withLock { files[destination] = files.removeValue(forKey: path) }
    }
    func remove(_ path: String) { _ = lock.withLock { files.removeValue(forKey: path) } }
    func createDirectory(_ path: String) throws(FileWriteFailure) {}
}

/// The keychain as both the reader (`TrustReader`) and the writer (`TrustStore`) see it.
final class FakeKeychain: TrustReader, TrustStore, @unchecked Sendable {
    enum Answer { case done, denied, failed }
    private let lock = NSLock()
    private var trusted: Set<Data> = []
    private var stored: Set<Data> = []
    var installAnswer: Answer = .done
    var removeAnswer: Answer = .done
    /// The install reports success without the trust taking hold.
    var installHasNoEffect = false
    private(set) var installs = 0
    private(set) var removals = 0

    func lookup(certificateDER: Data) -> TrustLookup {
        lock.withLock {
            if trusted.contains(certificateDER) { return .trustedForSSL }
            return stored.contains(certificateDER) ? .inKeychainWithoutSSLTrust : .notInKeychain
        }
    }

    func install(certificateDER: Data) async -> TrustChange {
        lock.withLock {
            installs += 1
            switch installAnswer {
            case .denied: return .denied
            case .failed: return .failed("SecTrustSettingsSetTrustSettings -1")
            case .done:
                if !installHasNoEffect {
                    stored.insert(certificateDER)
                    trusted.insert(certificateDER)
                }
                return .done
            }
        }
    }

    func remove(certificateDER: Data) async -> TrustChange {
        lock.withLock {
            removals += 1
            switch removeAnswer {
            case .denied: return .denied
            case .failed: return .failed("SecTrustSettingsRemoveTrustSettings -1")
            case .done: break
            }
            trusted.remove(certificateDER)
            stored.remove(certificateDER)
            return .done
        }
    }

    func trust(_ der: Data) {
        lock.withLock {
            _ = stored.insert(der)
            _ = trusted.insert(der)
        }
    }
}

/// Stands in for `pxs ca create`: writes the CA files when it exits 0.
final class FakeCACreate: CommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    let files: MemoryFiles
    let paths: ControlPaths
    var exitCode: Int32 = 0
    private(set) var calls: [[String]] = []

    init(files: MemoryFiles, paths: ControlPaths) {
        self.files = files
        self.paths = paths
    }

    func run(_ executable: String, _ arguments: [String], deadline: Duration) async throws(CommandFailure) -> CommandOutput {
        let code = lock.withLock { calls.append([executable] + arguments); return exitCode }
        guard code == 0 else { return CommandOutput(exitCode: code, stdout: "", stderr: "{\"error\":\"caExists\"}") }
        files.put(paths.caKey, "key")
        files.put(paths.caCertificate, Self.pem)
        return CommandOutput(exitCode: 0, stdout: "")
    }

    /// A real self-signed CA certificate, valid until 2126: the inspector
    /// parses it for its expiry date.
    static let pem = "-----BEGIN CERTIFICATE-----\nMIIBhDCCASqgAwIBAgIUHE5CcWwP4pybwTcrtRRSvpK5TvIwCgYIKoZIzj0EAwIwJzElMCMGA1UEAwwcUHJveHkgU3dpdGNoIFRlc3QgRml4dHVyZSBDQTAgFw0yNjEyMTQxMDQ0NTlaGA8yMTI2MTEyMDEwNDQ1OVowJzElMCMGA1UEAwwcUHJveHkgU3dpdGNoIFRlc3QgRml4dHVyZSBDQTBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABHr5BqvZWMeFzZWBA6Y6JO6u8poyW+JMgC5/395nWbJfRnJ/vgc/TCL1hJkoUkB6m2aZnpl6YKMtE29a0Qsfm8ijMjAwMB0GA1UdDgQWBBSSjE1em9++gOhWGnDjFHfocPp1zTAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0gAMEUCIEzkyeb+0oSF5skN3FMXFjSXrz22hYP6QCwNaHMkrbZfAiEAj6SszmOmTTvwlt7cc/OnE3LWUaoOhJUI+6FHNai4Ezg=\n-----END CERTIFICATE-----\n"
    static let der = Data(base64Encoded: "MIIBhDCCASqgAwIBAgIUHE5CcWwP4pybwTcrtRRSvpK5TvIwCgYIKoZIzj0EAwIwJzElMCMGA1UEAwwcUHJveHkgU3dpdGNoIFRlc3QgRml4dHVyZSBDQTAgFw0yNjEyMTQxMDQ0NTlaGA8yMTI2MTEyMDEwNDQ1OVowJzElMCMGA1UEAwwcUHJveHkgU3dpdGNoIFRlc3QgRml4dHVyZSBDQTBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABHr5BqvZWMeFzZWBA6Y6JO6u8poyW+JMgC5/395nWbJfRnJ/vgc/TCL1hJkoUkB6m2aZnpl6YKMtE29a0Qsfm8ijMjAwMB0GA1UdDgQWBBSSjE1em9++gOhWGnDjFHfocPp1zTAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0gAMEUCIEzkyeb+0oSF5skN3FMXFjSXrz22hYP6QCwNaHMkrbZfAiEAj6SszmOmTTvwlt7cc/OnE3LWUaoOhJUI+6FHNai4Ezg=")!
}

/// A PATH folder layout in memory.
final class FakeLinks: LinkFileSystem, @unchecked Sendable {
    private let lock = NSLock()
    var writable: Set<String> = []
    var entries: [String: LinkEntry] = [:]
    /// Names that something else takes between the plan and the creation.
    var takenAtCreation: Set<String> = []
    /// Bundle path to its CFBundleIdentifier.
    var bundleIDs: [String: String] = [:]

    func bundleIdentifier(ofBundle bundle: String) -> String? { lock.withLock { bundleIDs[bundle] } }
    private(set) var created: [String] = []

    func isWritableDirectory(_ path: String) -> Bool { lock.withLock { writable.contains(path) } }
    func entry(at path: String) -> LinkEntry { lock.withLock { entries[path] ?? .absent } }

    func createLink(at path: String, to destination: String) -> LinkCreation {
        lock.withLock {
            if takenAtCreation.contains(path) || entries[path] != nil { return .exists }
            entries[path] = .link(to: destination)
            created.append(path)
            return .created
        }
    }

    func removeLink(at path: String) -> Bool {
        lock.withLock {
            guard case .link? = entries[path] else { return false }
            entries[path] = nil
            return true
        }
    }
}
