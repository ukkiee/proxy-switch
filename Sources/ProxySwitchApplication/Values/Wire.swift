import Foundation

/// Any JSON value, for request arguments and response bodies.
public enum JSONValue: Equatable, Sendable, Codable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int.self) { self = .int(value) }
        else if let value = try? container.decode(Double.self) { self = .double(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// The JSON form of an Encodable value made of strings, numbers, booleans,
    /// arrays and objects.
    public init<T: Encodable>(encoding value: T) {
        let data = try! JSONEncoder().encode(value)
        self = try! JSONDecoder().decode(JSONValue.self, from: data)
    }

    public func decoded<T: Decodable>(as type: T.Type) -> T? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    public var string: String? { if case .string(let value) = self { value } else { nil } }
    public var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    public var int: Int? { if case .int(let value) = self { value } else { nil } }
    public var array: [JSONValue]? { if case .array(let value) = self { value } else { nil } }
    public var object: [String: JSONValue]? { if case .object(let value) = self { value } else { nil } }

    public subscript(key: String) -> JSONValue? { object?[key] }

    /// One line, sorted keys: the socket's framing is one JSON value per line.
    public func line() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try! encoder.encode(self), as: UTF8.self)
    }

    public func pretty() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]
        return String(decoding: try! encoder.encode(self), as: UTF8.self)
    }
}

/// Every failure a request can end in. The CLI exit code comes from the kind
/// (`CLIExitCode.of` in ProxySwitchCLI).
public enum ControlErrorKind: String, Codable, CaseIterable, Sendable {
    case usage
    case invalidRule
    case ambiguousRule
    case notFound
    case ruleConflict
    /// Project rules send requests to another remote or set headers, and the
    /// request did not allow it.
    case projectNeedsApproval
    case onboardingIncomplete
    case reachCheckFailed
    case engineFailed
    case systemProxyFailed
    /// networksetup hung while writing; what was written was put back.
    case systemProxyTimedOut
    case settingsWriteFailed
    /// The settings file could not be read or moved aside, so saving would overwrite it.
    case settingsUnavailable
    /// Some network services still hold Proxy Switch settings after a restore.
    case restoreIncomplete
    /// The owner is quitting: it takes no new changes.
    case shuttingDown
    /// The rules changed after the import preview was made: preview again.
    case changedSincePreview
    /// The CA is being removed or replaced: routing stays off until it is done.
    case certificateChanging
    /// The phone connection opens only while routing is on.
    case phoneNeedsRouting
    /// No private IPv4 address to listen on: no network, or a public address.
    case phoneNoNetwork
    /// On a private network whose router could not be read yet: just joined,
    /// or the router does not answer. Trying again a moment later may work.
    case phoneRouterUnreadable
    /// Another process listens on the phone port; nothing was swapped.
    case phonePortInUse
    case ownerAlreadyRunning
    case appUnreachable
    case protocolError
    case internalFailure
}

public struct ControlError: Error, Equatable, Sendable, Codable {
    public let kind: ControlErrorKind
    public let message: String
    public let detail: JSONValue?
    /// Set when a `.ruleConflict` is the match judgment (`RuleEdits.checkClash`),
    /// so an in-process caller can word it without reading `message`. Not
    /// on the wire: the socket's callers have `message` and `detail`.
    public let matchClash: MatchClash?
    /// Set when the refusal is the body total (`Controller.totalError`), as
    /// `matchClash` is for its own: for an in-process caller, not on the wire.
    public let bodyTotal: BodyTotal?
    /// Set when the refusal is an edit of a rule that changed elsewhere since
    /// it was opened (`Controller.replace`): for an in-process caller, not on the wire.
    public let staleEdit: StaleEdit?

    /// Whose bodies add up to more than `RuleBook.forcedBodyTotalLimit`.
    public enum BodyTotal: Equatable, Sendable {
        case savedRules
        /// The saved rules and the project's together.
        case withProject
    }

    enum CodingKeys: String, CodingKey {
        case kind, message, detail
    }

    public init(_ kind: ControlErrorKind, _ message: String, detail: JSONValue? = nil, matchClash: MatchClash? = nil,
                bodyTotal: BodyTotal? = nil, staleEdit: StaleEdit? = nil) {
        self.kind = kind
        self.message = message
        self.detail = detail
        self.matchClash = matchClash
        self.bodyTotal = bodyTotal
        self.staleEdit = staleEdit
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(ControlErrorKind.self, forKey: .kind)
        message = try container.decode(String.self, forKey: .message)
        detail = try container.decodeIfPresent(JSONValue.self, forKey: .detail)
        matchClash = nil
        bodyTotal = nil
        staleEdit = nil
    }
}
