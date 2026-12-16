import Foundation

/// How many requests one rule took over one routing-on period, and when it
/// last took one. Memory only: the engine counts its own run, and the app adds
/// up the engines of one period, since a rule change can start a new engine.
public struct RuleHit: Codable, Equatable, Sendable {
    public var count: Int
    public var lastAt: Date

    public init(count: Int, lastAt: Date) {
        self.count = count
        self.lastAt = lastAt
    }

    /// The same rule's count from another engine of the same period.
    public func adding(_ other: RuleHit) -> RuleHit {
        RuleHit(count: count + other.count, lastAt: max(lastAt, other.lastAt))
    }
}

/// The engine's answer on its rule-hits admin path, written and read here only.
public enum RuleHits {
    private struct Body: Codable {
        let hits: [String: RuleHit]
    }

    public static func merge(_ one: [String: RuleHit], _ other: [String: RuleHit]) -> [String: RuleHit] {
        one.merging(other) { $0.adding($1) }
    }

    public static func encode(_ hits: [String: RuleHit]) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(Body(hits: hits))) ?? Data(#"{"hits":{}}"#.utf8)
    }

    /// nil when the body is not this shape.
    public static func decode(_ data: Data) -> [String: RuleHit]? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Body.self, from: data))?.hits
    }
}
