import Foundation
import ProxySwitchApplication

/// The order the log screen lists its rows in.
public enum RequestOrder: CaseIterable, Equatable, Sendable {
    case newest
    /// By the time beyond the rule's own delay, the measure the slow mark
    /// uses (`RequestRow.excessMilliseconds`); a row with no time goes last.
    case slowest
}

/// Only the requests one rule took, found by the id the engine recorded,
/// so a deleted rule's requests are found too.
public struct RequestRuleFilter: Equatable, Sendable {
    public let id: String
    /// What the screen calls the rule (`Copy.logRule`).
    public let title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

/// Everything that narrows and orders the log screen's rows. Kept only
/// while the screen is open.
public struct RequestQuery: Equatable, Sendable {
    public var filter: RequestFilter = .all
    /// A part of the address (host and path), compared without case.
    public var search = ""
    public var rule: RequestRuleFilter?
    public var order: RequestOrder = .newest

    public init() {}

    /// The search as it is compared: without the spaces around it.
    public var searchTerm: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Whether anything beyond the outcome filter narrows the rows.
    public var narrowsBeyondFilter: Bool { !searchTerm.isEmpty || rule != nil }

    public func includes(_ row: RequestRow) -> Bool {
        guard filter.includes(row) else { return false }
        if let rule, row.ruleID != rule.id { return false }
        let term = searchTerm
        return term.isEmpty || (row.host + row.path).range(of: term, options: [.caseInsensitive]) != nil
    }

    /// `rows` newest first, as `RequestLog.rows` gives them.
    public func rows(_ rows: [RequestRow]) -> [RequestRow] {
        let kept = rows.filter(includes)
        switch order {
        case .newest:
            return kept
        case .slowest:
            // Ties keep the newest first.
            return kept.enumerated().sorted { a, b in
                let left = a.element.excessMilliseconds ?? .min, right = b.element.excessMilliseconds ?? .min
                return left != right ? left > right : a.offset < b.offset
            }.map(\.element)
        }
    }
}

/// The line above the list, about the rows it shows.
public struct RequestSummary: Equatable, Sendable {
    public let count: Int
    public let problems: Int
    /// The shown duration of the slowest row by `RequestOrder.slowest`'s
    /// measure; nil when no row has a time.
    public let slowest: String?

    public init(_ rows: [RequestRow]) {
        count = rows.count
        problems = rows.filter(\.outcome.isProblem).count
        slowest = rows.filter { $0.excessMilliseconds != nil }.max { ($0.excessMilliseconds ?? 0) < ($1.excessMilliseconds ?? 0) }?.duration
    }
}

/// The rows the log screen shows and the newer ones it holds back while
/// the person reads, so the row under their eyes does not move.
public struct RequestFeed: Equatable, Sendable {
    public private(set) var rows: [RequestRow]
    /// The latest fetch, when it was held back.
    public private(set) var incoming: [RequestRow]?

    public init(rows: [RequestRow] = []) {
        self.rows = rows
    }

    /// Rows in the held fetch newer than every shown row.
    public var newCount: Int {
        guard let incoming else { return 0 }
        let newest = rows.map(\.id).max() ?? .min
        return incoming.filter { $0.id > newest }.count
    }

    /// Takes a fetch. `hold`: the person is reading (a row open, the list
    /// scrolled down, or an order in which a new row lands mid-list); the
    /// shown rows then stay and the fetch waits for `showIncoming`. An
    /// empty list holds nothing back. False when nothing changed, so the
    /// caller leaves the screen alone.
    public mutating func receive(_ fresh: [RequestRow], hold: Bool) -> Bool {
        if fresh == rows {
            guard incoming != nil else { return false }
            incoming = nil
            return true
        }
        if hold, !rows.isEmpty {
            guard fresh != incoming else { return false }
            incoming = fresh
            return true
        }
        rows = fresh
        incoming = nil
        return true
    }

    public mutating func showIncoming() {
        guard let incoming else { return }
        rows = incoming
        self.incoming = nil
    }
}

/// Fetches the engine's request log again and again while the log screen
/// shows, and nothing at any other time: the loop ends when `showing` turns
/// false, when `stop` is called (the panel closed), or when the task that
/// runs `follow` is cancelled (the screen went away). Each turn is one
/// fetch; a fetch equal to the last one delivers nothing.
@MainActor
public final class RequestLogFollower {
    /// One fetch is one loopback HTTP exchange of at most
    /// `RequestLog.capacity` records.
    public static let interval: Duration = .seconds(1)

    public let interval: Duration
    private let sleep: @MainActor (Duration) async throws -> Void
    private var current: Task<Void, Never>?

    public init(interval: Duration = RequestLogFollower.interval,
                sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.interval = interval
        self.sleep = sleep
    }

    public var isFollowing: Bool { current != nil }

    /// Fetches now, then once per `interval`, until one of the ends above.
    /// `fetch` gives nil when the log could not be read; that delivers
    /// nothing and the next turn tries again.
    public func follow(showing: @escaping @MainActor () -> Bool,
                       fetch: @escaping @MainActor () async -> JSONValue?,
                       deliver: @escaping @MainActor (JSONValue) -> Void) async {
        stop()
        let interval = interval, sleep = sleep
        let task = Task { @MainActor in
            var last: JSONValue?
            while !Task.isCancelled, showing() {
                if let records = await fetch(), !Task.isCancelled, showing(), records != last {
                    last = records
                    deliver(records)
                }
                do { try await sleep(interval) } catch { return }
            }
        }
        current = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if current == task { current = nil }
    }

    public func stop() {
        current?.cancel()
        current = nil
    }
}
