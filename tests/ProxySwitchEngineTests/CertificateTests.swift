import Darwin
import Foundation
import ProxySwitchCore
import SwiftASN1
import Testing
import X509
@testable import ProxySwitchEngine

@Suite struct CertificateTests {
    @Test func createWritesKeyOwnerOnlyAndRefusesToOverwrite() throws {
        let directory = try temporaryDirectory() + "/ca"
        let created = try CertificateAuthority.create(in: directory)
        var info = stat()
        #expect(stat(CertificateAuthority.keyPath(in: directory), &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
        #expect(FileManager.default.fileExists(atPath: CertificateAuthority.certificateDERPath(in: directory)))
        let der = try Data(contentsOf: URL(fileURLWithPath: CertificateAuthority.certificateDERPath(in: directory)))
        #expect(try Certificate(derEncoded: Array(der)) == created.certificate)
        #expect(throws: CACreateError.alreadyExists(path: CertificateAuthority.keyPath(in: directory))) {
            try CertificateAuthority.create(in: directory)
        }
        let loaded = try CertificateAuthority.load(from: directory)
        #expect(loaded.certificate == created.certificate)
        guard case .isCertificateAuthority? = try created.certificate.extensions.basicConstraints else {
            Issue.record("not a CA")
            return
        }
    }

    // A leaked or backed-up key stays dangerous for as long as the CA lives.
    @Test func aCAIsValidForTwoYearsAndItsFolderIsLeftOutOfBackups() throws {
        let directory = try temporaryDirectory() + "/ca"
        let now = Date()
        let created = try CertificateAuthority.create(in: directory, now: now)
        #expect(created.certificate.notValidAfter <= now.addingTimeInterval(2 * 366 * 24 * 3600))
        #expect(created.certificate.notValidAfter > now.addingTimeInterval(2 * 364 * 24 * 3600))
        let values = try URL(fileURLWithPath: directory).resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test(arguments: [0o640, 0o604, 0o660, 0o606])
    func aKeyOthersCanReachIsRefused(mode: Int) throws {
        let ca = try TestCA.make()
        let keyPath = CertificateAuthority.keyPath(in: ca.directory)
        #expect(chmod(keyPath, mode_t(mode)) == 0)
        #expect(throws: CALoadError.keyExposed(path: keyPath, reason: .openToOthers)) { try CertificateAuthority.load(from: ca.directory) }
        let configPath = try temporaryDirectory() + "/settings.json"
        try writeConfig([], to: configPath)
        #expect(PXSMain.run(["engine", "--config", configPath, "--ca-dir", ca.directory]) == ExitStatus.caKeyExposed.rawValue)
        #expect(chmod(keyPath, 0o600) == 0)
        #expect(throws: Never.self) { try CertificateAuthority.load(from: ca.directory) }
    }

    @Test func aCreateThatFailsPartWayLeavesNothingAndCanRunAgain() throws {
        let directory = try temporaryDirectory() + "/ca"
        var writes = 0
        #expect(throws: CACreateError.self) {
            try CertificateAuthority.create(in: directory, now: Date()) { bytes, path, mode throws(CACreateError) in
                writes += 1
                if writes == 2 { throw .writeFailed(path: path, code: ENOSPC) }
                try CertificateAuthority.writeNew(bytes, path, mode)
            }
        }
        #expect(writes == 2)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [] == [])
        let created = try CertificateAuthority.create(in: directory)
        #expect(try CertificateAuthority.load(from: directory).certificate == created.certificate)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: directory))
                == [CertificateAuthority.keyFileName, CertificateAuthority.certificateFileName, CertificateAuthority.certificateDERFileName])
    }

    @Test func loadTellsMissingFromUnreadableFromInvalid() throws {
        let directory = try temporaryDirectory()
        #expect(throws: CALoadError.missing(path: CertificateAuthority.keyPath(in: directory))) {
            try CertificateAuthority.load(from: directory)
        }

        let ca = try TestCA.make()
        let keyPath = CertificateAuthority.keyPath(in: ca.directory)
        #expect(chmod(keyPath, 0) == 0)
        #expect(throws: CALoadError.unreadable(path: keyPath, code: EACCES)) {
            try CertificateAuthority.load(from: ca.directory)
        }
        #expect(chmod(keyPath, 0o600) == 0)

        let certificatePath = CertificateAuthority.certificatePath(in: ca.directory)
        try Data("-----BEGIN CERTIFICATE-----\nnope\n-----END CERTIFICATE-----\n".utf8).write(to: URL(fileURLWithPath: certificatePath))
        #expect(throws: CALoadError.invalid(path: certificatePath, reason: .certificateDoesNotParse)) {
            try CertificateAuthority.load(from: ca.directory)
        }

        let other = try TestCA.make()
        try FileManager.default.removeItem(atPath: certificatePath)
        try FileManager.default.copyItem(atPath: CertificateAuthority.certificatePath(in: other.directory), toPath: certificatePath)
        #expect(throws: CALoadError.invalid(path: certificatePath, reason: .keyDoesNotMatchCertificate)) {
            try CertificateAuthority.load(from: ca.directory)
        }
    }

    @Test func leafNamesTheHostForServerAuthWithinAYear() throws {
        let ca = try TestCA.make()
        let now = Date()
        let issuer = try LeafIssuer(authority: ca.authority) { $0.hasSuffix(".rule.test") }
        let leaf = try issuer.entry(for: "App.Rule.Test", now: now).certificate
        #expect(try leaf.extensions.subjectAlternativeNames == SubjectAlternativeNames([.dnsName("app.rule.test")]))
        #expect(try leaf.extensions.extendedKeyUsage == ExtendedKeyUsage([.serverAuth]))
        #expect(try leaf.extensions.basicConstraints == .notCertificateAuthority)
        #expect(leaf.issuer == ca.authority.certificate.subject)
        #expect(leaf.notValidBefore < now.addingTimeInterval(-60))
        #expect(leaf.notValidAfter.timeIntervalSince(leaf.notValidBefore) <= 365 * 24 * 3600)
        #expect(try issuer.entry(for: "app.rule.test", now: now).certificate == leaf)
    }

    @Test func issuerRefusesAHostOutsideTheRules() throws {
        let ca = try TestCA.make()
        let issuer = try LeafIssuer(authority: ca.authority) { $0 == "rule.test" }
        #expect(throws: LeafIssuer.IssueError.hostNotRouted("elsewhere.test")) { try issuer.serverContext(for: "elsewhere.test") }
    }

    @Test func anIPv4HostIsNamedByAddress() throws {
        let name = LeafIssuer.subjectName(for: "127.0.0.1")
        #expect(name == .ipAddress(ASN1OctetString(contentBytes: [127, 0, 0, 1])))
        #expect(LeafIssuer.subjectName(for: "a.test") == .dnsName("a.test"))
    }
}

@Suite struct RequestLogTests {
    func record(_ index: Int) -> RequestRecord {
        RequestRecord(time: Date(), method: "GET", url: "http://a.test/\(index)", kind: .noMatch, rule: nil, target: nil,
                      status: 200, durationMilliseconds: 1, failure: nil)
    }

    @Test func keepsTheNewestHundredOldestFirst() {
        let log = RequestLog()
        for index in 0..<150 { log.append(record(index)) }
        let records = log.records()
        #expect(records.count == RequestLog.capacity)
        #expect(records.first?.url == "http://a.test/50")
        #expect(records.last?.url == "http://a.test/149")
    }

    /// Numbers run on across a clear, so a reader holding old rows never
    /// takes a new record for one it has.
    @Test func clearEmptiesTheLogAndNumbersRunOn() {
        let log = RequestLog()
        for index in 0..<3 { log.append(record(index)) }
        #expect(log.records().map(\.sequence) == [1, 2, 3])
        log.clear()
        #expect(log.records().isEmpty)
        log.append(record(3))
        #expect(log.records().map(\.sequence) == [4])
        #expect(log.records().map(\.url) == ["http://a.test/3"])
    }

    @Test func belowCapacityKeepsAllInOrder() {
        let log = RequestLog()
        for index in 0..<3 { log.append(record(index)) }
        #expect(log.records().map(\.url) == ["http://a.test/0", "http://a.test/1", "http://a.test/2"])
    }
}

@Suite struct ExitCodeTests {
    @Test func aMissingCAAndAnUnreadableCAEndDifferently() throws {
        let configPath = try temporaryDirectory() + "/settings.json"
        try writeConfig([], to: configPath)
        let empty = try temporaryDirectory()
        #expect(PXSMain.run(["engine", "--config", configPath, "--ca-dir", empty]) == ExitStatus.caMissing.rawValue)

        let ca = try TestCA.make()
        #expect(chmod(CertificateAuthority.keyPath(in: ca.directory), 0) == 0)
        #expect(PXSMain.run(["engine", "--config", configPath, "--ca-dir", ca.directory]) == ExitStatus.caUnreadable.rawValue)
        #expect(chmod(CertificateAuthority.keyPath(in: ca.directory), 0o600) == 0)
        // The engine never makes a CA of its own.
        #expect(!FileManager.default.fileExists(atPath: CertificateAuthority.keyPath(in: empty)))
    }

    @Test func configProblemsHaveTheirOwnCodes() throws {
        let ca = try TestCA.make()
        let folder = try temporaryDirectory()
        #expect(PXSMain.run(["engine", "--config", folder + "/none.json", "--ca-dir", ca.directory]) == ExitStatus.configMissing.rawValue)
        try Data("[]".utf8).write(to: URL(fileURLWithPath: folder + "/bad.json"))
        #expect(PXSMain.run(["engine", "--config", folder + "/bad.json", "--ca-dir", ca.directory]) == ExitStatus.configInvalid.rawValue)
        #expect(PXSMain.run(["engine", "--config", folder + "/bad.json"]) == ExitStatus.usage.rawValue)
    }

    @Test func aParentThatIsGoneEndsTheEngineAtOnce() throws {
        let ca = try TestCA.make()
        let configPath = try temporaryDirectory() + "/settings.json"
        try writeConfig([], to: configPath)
        // pid_t's largest value is never handed out on macOS (PID_MAX is 99999).
        #expect(PXSMain.run(["engine", "--config", configPath, "--ca-dir", ca.directory, "--parent-pid", "2147483647"])
                == ExitStatus.parentGone.rawValue)
    }

    @Test func createRefusesAnExistingCA() throws {
        let ca = try TestCA.make()
        #expect(PXSMain.run(["ca", "create", "--ca-dir", ca.directory]) == ExitStatus.caExists.rawValue)
    }
}
