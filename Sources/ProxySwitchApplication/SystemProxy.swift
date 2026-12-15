import Foundation
import ProxySwitchCore
import Synchronization

/// What was in each service before Proxy Switch wrote its PAC URL, kept on
/// disk until every service is put back, so a crash can be undone next run.
public struct SystemProxyRecord: Codable, Equatable, Sendable {
    public static let currentVersion = 2
    public var version: Int
    /// The URL last written, for reports; ownership is judged by `OwnedPACURL`
    /// and by each service's `written` value.
    public var writtenURL: String
    /// Keyed by service name.
    public var services: [String: ServiceRecord]

    public init(writtenURL: String, services: [String: ServiceRecord]) {
        self.version = Self.currentVersion
        self.writtenURL = writtenURL
        self.services = services
    }

    public var originals: [String: AutoProxy] { services.mapValues(\.original) }
}

public struct ServiceRecord: Codable, Equatable, Sendable {
    /// The value before Proxy Switch first wrote to the service.
    public var original: AutoProxy
    /// What the service read back after Proxy Switch's last write to it, which
    /// can be a value between two steps when the second step failed. A value
    /// that is neither this nor `original` was set by someone else.
    public var written: AutoProxy?
    /// Who made `written` or `pending`: an owner's run id, or an engine's PAC URL.
    public var writer: String?
    /// What a restore write should leave, until reading back confirms it. A
    /// write that took effect but did not read back (networksetup timed out)
    /// leaves a value that is neither `original` nor `written`; this keeps it
    /// recognised as Proxy Switch's, so a retry finishes the remaining steps.
    public var pending: AutoProxy?

    public init(original: AutoProxy, written: AutoProxy? = nil, writer: String? = nil, pending: AutoProxy? = nil) {
        self.original = original
        self.written = written
        self.writer = writer
        self.pending = pending
    }
}

/// Which services a restore may treat as Proxy Switch's to put back.
public enum RestoreScope: Equatable, Sendable {
    /// What earlier runs left: any switched-on Proxy Switch URL, or the value
    /// Proxy Switch last wrote. Only for the holder of the owner lock.
    case leftover
    /// What this run wrote: a service holding one of `urls`, or the value
    /// this writer last wrote. Another run's URL is left, and stays recorded.
    case run(urls: Set<String>)
    /// An engine whose owner died: only where its own URL stands; everything
    /// else stays recorded for the next owner.
    case ownerGone(pacURL: String)
}

/// The PAC URL shape the engine serves (`EngineIdentity.pacPath` on a loopback
/// port). A service holding a URL of this shape, switched on, is ours.
public enum OwnedPACURL {
    public static func matches(_ text: String) -> Bool {
        guard let parts = URLComponents(string: text),
              parts.scheme == "http", parts.host == "127.0.0.1",
              let port = parts.port, (1...65535).contains(port),
              parts.user == nil, parts.password == nil,
              parts.percentEncodedQuery == nil, parts.percentEncodedFragment == nil
        else { return false }
        let path = parts.percentEncodedPath
        guard path.hasPrefix("/"), path.hasSuffix(".pac") else { return false }
        let token = path.dropFirst().dropLast(".pac".count)
        return token.count == 32 && token.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    static func owns(_ value: AutoProxy) -> Bool {
        value.enabled && value.url.map(matches) == true
    }
}

public enum SystemProxyError: Error, Equatable, Sendable {
    /// The service list did not read; nothing was written.
    case listFailed(NetworkSetupError)
    /// The record could not be saved first, so nothing was written.
    case recordWriteFailed(FileWriteFailure)
    case recordUnreadable(code: Int32)
    case recordInvalid
    /// A write did not finish in time, so later services were not tried.
    /// What was written so far is in the record; the caller puts it back.
    case writeTimedOut(NetworkSetupError)
    /// Quitting closed `SystemProxyWrites`, so the next write was not started.
    /// What was written so far is in the record; the caller puts it back.
    case writesClosed
    /// For an engine whose owner died: a newer owner holds the owner lock,
    /// so nothing was read or written; that owner's start puts it back.
    case anotherOwner
}

public struct ServiceApplyResult: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case applied
        /// Its current value did not read, so there is no original to keep: not written.
        case skippedUnreadable(NetworkSetupError)
        /// A write failed, or reading back did not show the written value.
        case failed(NetworkSetupError?)
        /// During a run, someone else set it since Proxy Switch wrote it: left
        /// as it is and no longer Proxy Switch's to put back.
        case changedByUser(AutoProxy)
    }

    public let service: String
    public let outcome: Outcome
}

public struct ApplyReport: Equatable, Sendable {
    public let url: String
    public let results: [ServiceApplyResult]

    public var appliedServices: [String] { results.filter { $0.outcome == .applied }.map(\.service) }
    public var failedServices: [ServiceApplyResult] {
        results.filter { if case .applied = $0.outcome { false } else if case .changedByUser = $0.outcome { false } else { true } }
    }
    public var userChangedServices: [String] { results.filter { if case .changedByUser = $0.outcome { true } else { false } }.map(\.service) }
}

public struct ServiceRestoreResult: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        /// Back to the recorded value (or switched off, when none was recorded).
        case restored
        /// Someone changed it since; left as it is.
        case changedByUser(AutoProxy)
        /// No longer in the service list.
        case serviceGone
        /// Kept in the record for the next attempt.
        case failed(NetworkSetupError?)
        /// Another write to it had not ended when it was read, so that write
        /// may still land: kept in the record for the next attempt.
        case writeInFlight
    }

    public let service: String
    public let outcome: Outcome

    /// Not known to be back: stays in the record and counts as remaining.
    public var remains: Bool {
        switch outcome {
        case .failed, .writeInFlight: true
        case .restored, .changedByUser, .serviceGone: false
        }
    }
}

public struct RestoreReport: Equatable, Sendable {
    /// No record on disk: nothing was written by an earlier run.
    public let nothingRecorded: Bool
    public let results: [ServiceRestoreResult]

    public static let empty = RestoreReport(nothingRecorded: true, results: [])
    public var isComplete: Bool { !results.contains(where: \.remains) }
}

/// Writes the PAC URL to every network service and puts the old values back.
/// The record is saved before any write; a service is put back only while it
/// still holds a Proxy Switch URL, so a change the user made since is kept.
public struct SystemProxy: Sendable {
    let networkSetup: NetworkSetup
    let fileSystem: any FileSystem
    let recordPath: String
    /// Shared by every copy of this value: what it is writing now.
    public let writes = SystemProxyWrites()

    public init(networkSetup: NetworkSetup, fileSystem: any FileSystem, recordPath: String) {
        self.networkSetup = networkSetup
        self.fileSystem = fileSystem
        self.recordPath = recordPath
    }

    /// `again`: a write during this run (a network change, a new engine), so a
    /// recorded service whose value is neither its original nor what Proxy
    /// Switch last wrote was changed by someone else: it is left alone and
    /// dropped from the record. On a first write such a value is the new
    /// original. Services in `skipping` are not read or written.
    public func apply(pacURL: String, writer: String, again: Bool = false, skipping: Set<String> = []) async throws(SystemProxyError) -> ApplyReport {
        let services: [NetworkService]
        do { services = try await networkSetup.services() } catch { throw .listFailed(error) }

        var record = try loadRecord() ?? SystemProxyRecord(writtenURL: pacURL, services: [:])
        record.writtenURL = pacURL
        let wanted = AutoProxy(url: pacURL, enabled: true)
        var results: [ServiceApplyResult] = []
        var writable: [String] = []
        var standing: Set<String> = []
        for service in services where !skipping.contains(service.name) {
            let current: AutoProxy
            do { current = try await networkSetup.autoProxy(of: service.name) } catch {
                results.append(ServiceApplyResult(service: service.name, outcome: .skippedUnreadable(error)))
                continue
            }
            if let entry = record.services[service.name] {
                let proxySwitchValue = current == entry.original || current == entry.written || OwnedPACURL.owns(current)
                if !proxySwitchValue {
                    if again {
                        record.services[service.name] = nil
                        results.append(ServiceApplyResult(service: service.name, outcome: .changedByUser(current)))
                        continue
                    }
                    record.services[service.name] = ServiceRecord(original: current)
                }
            } else {
                // A value that is ours already is not an original.
                record.services[service.name] = ServiceRecord(original: OwnedPACURL.owns(current) ? AutoProxy(url: nil, enabled: false) : current)
            }
            writable.append(service.name)
            if current == wanted { standing.insert(service.name) }
        }
        try saveRecord(record)

        var closed = false
        for name in writable {
            // Not written again: a recheck that finds nothing changed then
            // changes nothing, and cannot set off the settings watch that led to it.
            if standing.contains(name) {
                record.services[name]?.written = wanted
                record.services[name]?.writer = writer
                results.append(ServiceApplyResult(service: name, outcome: .applied))
                continue
            }
            do {
                guard try await routingWrite(name, { () throws(NetworkSetupError) in try await networkSetup.setAutoProxyURL(pacURL, of: name) }),
                      try await routingWrite(name, { () throws(NetworkSetupError) in try await networkSetup.setAutoProxyState(true, of: name) })
                else {
                    closed = true
                    break
                }
                let after = try await networkSetup.autoProxy(of: name)
                record.services[name]?.written = after
                record.services[name]?.writer = writer
                results.append(ServiceApplyResult(service: name, outcome: after == wanted ? .applied : .failed(nil)))
            } catch {
                // A hung networksetup is likely to hang again: stop here instead
                // of spending a deadline on every remaining step.
                if case .timedOut = error {
                    try? saveRecord(record)
                    throw .writeTimedOut(error)
                }
                if let after = try? await networkSetup.autoProxy(of: name) {
                    record.services[name]?.written = after
                    record.services[name]?.writer = writer
                }
                results.append(ServiceApplyResult(service: name, outcome: .failed(error)))
            }
        }
        if closed {
            try? saveRecord(record)
            throw .writesClosed
        }
        // The originals are already on disk; a failure here loses only the
        // written values, and a Proxy Switch URL is recognised without them.
        try? saveRecord(record)
        let order = services.map(\.name)
        results.sort { order.firstIndex(of: $0.service)! < order.firstIndex(of: $1.service)! }
        return ApplyReport(url: pacURL, results: results)
    }

    /// Puts back every recorded service that an earlier run left on a Proxy
    /// Switch value. Without a record nothing is read or written.
    public func restore() async throws(SystemProxyError) -> RestoreReport {
        try await restore(.leftover, writer: "leftover")
    }

    /// For an engine whose owner died: puts back only services that still hold
    /// `pacURL`, switched on. A newer owner may have written its own URL by
    /// now, so every other service is left as it is and stays in the record
    /// for the next owner's `restore()`.
    public func restoreAfterOwnerGone(pacURL: String) async throws(SystemProxyError) -> RestoreReport {
        try await restore(.ownerGone(pacURL: pacURL), writer: pacURL)
    }

    /// Only the steps still needed run: a service left between two steps by an
    /// earlier attempt gets the rest.
    /// `holdBusy`: for quitting beside a change that has not ended. A service
    /// with another write in flight when it is read stays recorded and counts
    /// as remaining, since that write can land after this restore.
    public func restore(_ scope: RestoreScope, writer: String, holdBusy: Bool = false) async throws(SystemProxyError) -> RestoreReport {
        guard var record = try loadRecord() else { return .empty }
        let present: [NetworkService]
        do { present = try await networkSetup.services() } catch { throw .listFailed(error) }
        let names = Set(present.map(\.name))

        var results: [ServiceRestoreResult] = []
        for (name, entry) in record.services.sorted(by: { $0.key < $1.key }) {
            guard names.contains(name) else {
                results.append(ServiceRestoreResult(service: name, outcome: .serviceGone))
                continue
            }
            // Checked before reading: a write that ends before the read shows in it.
            let busy = holdBusy && writes.inFlight(name)
            do {
                var current = try await networkSetup.autoProxy(of: name)
                guard Self.holdsOurs(current, entry, scope, writer: writer) else {
                    results.append(ServiceRestoreResult(service: name, outcome: busy ? .writeInFlight : .changedByUser(current)))
                    continue
                }
                let original = entry.original
                func step(expecting expected: AutoProxy, _ write: () async throws(NetworkSetupError) -> Void) async throws(NetworkSetupError) {
                    record.services[name]?.pending = expected
                    record.services[name]?.writer = writer
                    writes.begin(name)
                    defer { writes.end(name) }
                    try await write()
                    current = try await networkSetup.autoProxy(of: name)
                    record.services[name]?.written = current
                    record.services[name]?.pending = nil
                }
                if let url = original.url {
                    // Writing a URL also switches it on (networksetup(8)).
                    if current.url != url {
                        try await step(expecting: AutoProxy(url: url, enabled: true)) { () throws(NetworkSetupError) in
                            try await networkSetup.setAutoProxyURL(url, of: name)
                        }
                    }
                    if current.enabled != original.enabled {
                        try await step(expecting: AutoProxy(url: current.url, enabled: original.enabled)) { () throws(NetworkSetupError) in
                            try await networkSetup.setAutoProxyState(original.enabled, of: name)
                        }
                    }
                } else if current.enabled {
                    try await step(expecting: AutoProxy(url: current.url, enabled: false)) { () throws(NetworkSetupError) in
                        try await networkSetup.setAutoProxyState(false, of: name)
                    }
                }
                let back = original.url == nil ? !current.enabled : current == original
                results.append(ServiceRestoreResult(service: name, outcome: busy ? .writeInFlight : back ? .restored : .failed(nil)))
            } catch {
                results.append(ServiceRestoreResult(service: name, outcome: busy ? .writeInFlight : .failed(error)))
            }
        }

        let kept: Set<String>
        switch scope {
        case .leftover:
            kept = Set(results.filter(\.remains).map(\.service))
        case .run:
            // Another run's URL is that run's to put back.
            kept = Set(results.filter {
                switch $0.outcome {
                case .failed, .writeInFlight: true
                case .changedByUser(let value): OwnedPACURL.owns(value)
                case .restored, .serviceGone: false
                }
            }.map(\.service))
        case .ownerGone:
            kept = Set(results.filter { $0.outcome != .restored }.map(\.service))
        }
        record.services = record.services.filter { kept.contains($0.key) }
        if record.services.isEmpty {
            fileSystem.remove(recordPath)
        } else {
            try saveRecord(record)
        }
        return RestoreReport(nothingRecorded: false, results: results)
    }

    static func holdsOurs(_ current: AutoProxy, _ entry: ServiceRecord, _ scope: RestoreScope, writer: String) -> Bool {
        let lastWritten = entry.written == current || entry.pending == current
        switch scope {
        case .leftover:
            return OwnedPACURL.owns(current) || lastWritten
        case .run(let urls):
            return current.url.map(urls.contains) == true || (lastWritten && entry.writer == writer)
        case .ownerGone(let pacURL):
            return current == AutoProxy(url: pacURL, enabled: true) || (lastWritten && entry.writer == writer)
        }
    }

    /// Services an earlier run left on a Proxy Switch value: a record is on
    /// disk and the service holds an owned URL, or what Proxy Switch last
    /// wrote to it. Reads only.
    public func leftover() async throws(SystemProxyError) -> [String] {
        guard let record = try loadRecord() else { return [] }
        let present: [NetworkService]
        do { present = try await networkSetup.services() } catch { throw .listFailed(error) }
        var owned: [String] = []
        for service in present {
            guard let entry = record.services[service.name] else { continue }
            if let current = try? await networkSetup.autoProxy(of: service.name), Self.holdsOurs(current, entry, .leftover, writer: "") {
                owned.append(service.name)
            }
        }
        return owned
    }

    /// False when writes are closed: this one was not started.
    private func routingWrite(_ name: String, _ write: () async throws(NetworkSetupError) -> Void) async throws(NetworkSetupError) -> Bool {
        guard writes.beginRouting(name) else { return false }
        defer { writes.end(name) }
        try await write()
        return true
    }

    func loadRecord() throws(SystemProxyError) -> SystemProxyRecord? {
        let data: Data
        do { data = try fileSystem.read(recordPath) } catch {
            switch error {
            case .notFound: return nil
            case .failed(let code): throw .recordUnreadable(code: code)
            }
        }
        guard let record = try? JSONDecoder().decode(SystemProxyRecord.self, from: data),
              record.version == SystemProxyRecord.currentVersion
        else { throw .recordInvalid }
        return record
    }

    func saveRecord(_ record: SystemProxyRecord) throws(SystemProxyError) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Strings and booleans only: encoding cannot fail.
        let data = try! encoder.encode(record)
        // Its own name each time: the owner and an engine whose owner died can
        // both save this record.
        let temporary = recordPath + ".tmp-" + UUID().uuidString
        do throws(FileWriteFailure) {
            try fileSystem.createDirectory((recordPath as NSString).deletingLastPathComponent)
            try fileSystem.write(data, to: temporary)
            try fileSystem.rename(temporary, to: recordPath)
        } catch {
            fileSystem.remove(temporary)
            throw .recordWriteFailed(error)
        }
    }
}

/// The networksetup writes in flight, by service. Once closed (quitting),
/// writes that put the PAC URL in are refused before they start; writes
/// that put values back still run and are still counted.
public final class SystemProxyWrites: Sendable {
    private struct State {
        var closed = false
        var inFlight: [String: Int] = [:]
    }

    private let state = Mutex(State())

    init() {}

    public func close() {
        state.withLock { $0.closed = true }
    }

    func beginRouting(_ service: String) -> Bool {
        state.withLock { state in
            guard !state.closed else { return false }
            state.inFlight[service, default: 0] += 1
            return true
        }
    }

    func begin(_ service: String) {
        state.withLock { $0.inFlight[service, default: 0] += 1 }
    }

    func end(_ service: String) {
        state.withLock { state in
            let left = (state.inFlight[service] ?? 1) - 1
            state.inFlight[service] = left > 0 ? left : nil
        }
    }

    func inFlight(_ service: String) -> Bool {
        state.withLock { $0.inFlight[service] != nil }
    }
}

/// A restore's result, told apart the way the CLI and the app act on it.
public struct RestoreSummary: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        /// No record on disk: nothing was there to put back.
        case nothingRecorded
        /// Every service Proxy Switch held is back.
        case complete
        /// Some services still hold a Proxy Switch value; `remaining` names them.
        case incomplete
        /// The service list or the record did not read, so nothing was put back
        /// and what remains is unknown.
        case unavailable
    }

    public let outcome: Outcome
    /// Put back by this attempt.
    public let restored: [String]
    /// Still on a Proxy Switch value after this attempt.
    public let remaining: [String]
    /// Every recorded service and what happened to it.
    public let services: [String: String]
    /// Why nothing could be done, for `unavailable`.
    public let error: String?

    public init(outcome: Outcome, restored: [String], remaining: [String], services: [String: String], error: String?) {
        self.outcome = outcome
        self.restored = restored
        self.remaining = remaining
        self.services = services
        self.error = error
    }

    public init(_ attempt: Result<RestoreReport, SystemProxyError>) {
        switch attempt {
        case .failure(let failure):
            self.init(outcome: .unavailable, restored: [], remaining: [], services: [:], error: "\(failure)")
        case .success(let report):
            let restored = report.results.filter { $0.outcome == .restored }.map(\.service)
            let remaining = report.results.filter(\.remains).map(\.service)
            let outcome: Outcome = report.nothingRecorded ? .nothingRecorded : remaining.isEmpty ? .complete : .incomplete
            self.init(outcome: outcome, restored: restored, remaining: remaining,
                      services: Dictionary(report.results.map { ($0.service, "\($0.outcome)") }, uniquingKeysWith: { first, _ in first }), error: nil)
        }
    }

    public var isComplete: Bool { outcome == .complete || outcome == .nothingRecorded }

    /// Two passes in a row, as `pxs restore` runs this run's and then the
    /// earlier runs' restore: what remains is what the second pass left.
    public func then(_ next: RestoreSummary) -> RestoreSummary {
        let restored = restored + next.restored.filter { !self.restored.contains($0) }
        let outcome: Outcome
        switch (self.outcome, next.outcome) {
        case (.unavailable, _), (_, .unavailable): outcome = .unavailable
        case (_, .incomplete): outcome = .incomplete
        case (.nothingRecorded, .nothingRecorded): outcome = .nothingRecorded
        default: outcome = .complete
        }
        return RestoreSummary(outcome: outcome, restored: restored, remaining: next.remaining,
                              services: services.merging(next.services) { _, later in later }, error: next.error ?? error)
    }

    public var json: JSONValue { JSONValue(encoding: self) }
}

extension RestoreSummary {
    package static func restoreFailure(_ summary: RestoreSummary) -> ControlError {
        let message = summary.outcome == .unavailable ? "the system proxy record or the service list could not be read; nothing was put back"
            : "some network services still hold Proxy Switch settings"
        return ControlError(.restoreIncomplete, message, detail: summary.json)
    }
}
