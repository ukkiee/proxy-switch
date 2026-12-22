import Foundation
import ProxySwitchCore
import Synchronization

/// One handled request, as the recent-requests list shows it. Only what the
/// design lists: no header values, no bodies, and the URL without its query,
/// which can carry tokens as readily as a header.
public struct RequestRecord: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A rule sent it to a local or remote target.
        case forward
        /// A passthrough rule kept it on the real server.
        case passthrough
        /// A rule host's request no rule matched; it went to the real server.
        case noMatch
        /// A CONNECT or plain proxy request for a host the rules do not route;
        /// answered 403, never relayed.
        case refused
        /// The engine answered it itself (the reach check).
        case engine
        /// A CORS preflight a forward rule with CORS on answered in the
        /// engine; it never reached the target.
        case preflight
        /// A rule could not tell whether the request is its own: a regex that
        /// could not be run on the URL, or a GraphQL name that could not be
        /// read from the body. The engine refused it rather than guess where it goes.
        case undecidable
        /// A forward rule with a forced status and no set body: the engine
        /// answered with that status and no body, and the target was never asked.
        case forced
        /// As `forced`, with the rule's set body (`Rule.forcedBody`).
        case forcedBody
    }

    public struct RuleName: Codable, Equatable, Sendable {
        public let id: String
        public let name: String?
    }

    public let time: Date
    public let method: String
    /// scheme://host[:port]path
    public let url: String
    public let kind: Kind
    public let rule: RuleName?
    /// Where it went: the target's origin, or the real server's.
    public let target: String?
    /// The status the client got; nil when the connection ended without one.
    public let status: Int?
    public let durationMilliseconds: Int
    /// A short reason when the exchange failed: a `RequestFailure` raw value.
    public let failure: String?
    /// The GraphQL operation name, on a request whose name a rule asked for
    /// and that had one. The body it came from is not kept.
    public internal(set) var graphqlOperation: String?
    /// Counts up from 1 over every record this engine wrote, cleared ones
    /// included, so a reader tells a new record from one it already holds.
    /// Set by `RequestLog.append`.
    public internal(set) var sequence: Int?
    /// True when the target got the rule's body in place of the client's
    /// (`Rule.replaceRequestBody`); absent otherwise.
    public internal(set) var requestBodyReplaced: Bool?
    /// For a rule that replaces the response body: true when the client got
    /// the rule's body, false when the response's status carries none
    /// (`responseBodyNotReplacedStatus`). Absent when the rule replaces no
    /// response body or no response head came.
    public internal(set) var responseBodyReplaced: Bool?
    /// The status that kept the response body from being replaced
    /// (`ResponseBodyOutcome.notReplaced`).
    public internal(set) var responseBodyNotReplacedStatus: Int?

    func with(graphQL name: GraphQLRequestName) -> RequestRecord {
        var record = self
        record.graphqlOperation = name.name
        return record
    }

    /// Sets the response body fields from `RuleBook.responseHead`'s outcome,
    /// so the two never disagree.
    mutating func note(responseBody outcome: ResponseBodyOutcome) {
        switch outcome {
        case .target:
            responseBodyReplaced = nil
            responseBodyNotReplacedStatus = nil
        case .replaced:
            responseBodyReplaced = true
            responseBodyNotReplacedStatus = nil
        case .notReplaced(let status):
            responseBodyReplaced = false
            responseBodyNotReplacedStatus = status
        }
    }

    /// The rule this request counts for in `RuleHitCounter`: one a rule took,
    /// sent to its target (also when the target could not be reached) or
    /// answered for it (a forced status, a CORS preflight). Not the engine's
    /// own answers, requests no rule matched, one no rule could be told
    /// for, or a body coding the engine refused before asking the target.
    var hitRuleID: String? {
        guard let rule else { return nil }
        switch kind {
        case .forward, .passthrough, .forced, .forcedBody, .preflight:
            return failure == RequestFailure.unsupportedTransferCoding.rawValue ? nil : rule.id
        case .noMatch, .refused, .engine, .undecidable:
            return nil
        }
    }
}

/// Every `RequestRecord.failure` the engine writes. The app's request log
/// has words for each; a test holds the two lists together.
public enum RequestFailure: String, CaseIterable, Sendable {
    case connectFailed
    case tlsTimeout
    case noResponse
    case tlsFailed
    case closedWithoutResponse
    case badResponse
    case clientClosed
    case upstreamClosed
    case tooManyInformational
    case requestBodyTimeout
    /// What came of the request body is not HTTP, such as a broken chunk size: answered 400.
    case badRequestBody
    case urlTooLongForRegex
    case regexTimedOut
    /// A rule with GraphQL names was reached by a JSON body over
    /// `GraphQLOperation.bodyLimit`: answered 413, never relayed.
    case graphqlBodyTooLarge
    /// The same with a Content-Encoding, so the name cannot be read: answered 415.
    case graphqlBodyEncoded
    /// A Transfer-Encoding other than just "chunked" (say "gzip, chunked"):
    /// answered 501, never relayed.
    case unsupportedTransferCoding
    /// From the phone, a target the request named was this Mac itself
    /// (`ThisMac`): answered 403, never connected.
    case targetOnThisMac
}

/// The newest `capacity` records, oldest dropped first.
public final class RequestLog: Sendable {
    public static let capacity = 100
    private let state = Mutex<(records: [RequestRecord], next: Int, written: Int)>(([], 0, 0))
    /// Counted from every record as it is appended, so records the ring drops
    /// and `clear()` leave the counts as they are.
    public let ruleHits = RuleHitCounter()

    public init() {}

    /// `refusal`: why the engine had settled on refusing the request, which
    /// the record does not say of one that ended before its answer.
    public func append(_ record: RequestRecord, refusal: RequestFailure? = nil) {
        if refusal != .unsupportedTransferCoding, let id = record.hitRuleID { ruleHits.add(id, at: record.time) }
        var record = record
        state.withLock { state in
            state.written += 1
            record.sequence = state.written
            if state.records.count < Self.capacity {
                state.records.append(record)
            } else {
                state.records[state.next] = record
            }
            state.next = (state.next + 1) % Self.capacity
        }
    }

    /// Empties the log; the next record still takes the next sequence number.
    public func clear() {
        state.withLock { state in
            state.records = []
            state.next = 0
        }
    }

    /// Oldest first.
    public func records() -> [RequestRecord] {
        state.withLock { state in
            guard state.records.count == Self.capacity else { return state.records }
            return Array(state.records[state.next...] + state.records[..<state.next])
        }
    }
}

/// Requests per rule id over this engine's run.
public final class RuleHitCounter: Sendable {
    private let hits = Mutex<[String: RuleHit]>([:])

    func add(_ id: String, at time: Date) {
        hits.withLock { hits in
            // Records are appended when their exchange ends, not in the order they began.
            hits[id] = hits[id].map { RuleHit(count: $0.count + 1, lastAt: max($0.lastAt, time)) } ?? RuleHit(count: 1, lastAt: time)
        }
    }

    public func snapshot() -> [String: RuleHit] {
        hits.withLock { $0 }
    }

    /// A deleted rule's count goes with it.
    func keep(only ids: Set<String>) {
        hits.withLock { hits in hits = hits.filter { ids.contains($0.key) } }
    }
}
