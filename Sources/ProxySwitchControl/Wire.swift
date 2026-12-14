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
/// (`CLIExitCode.for`).
public enum ControlErrorKind: String, Codable, CaseIterable, Sendable {
    case usage
    case invalidRule
    case ambiguousRule
    case notFound
    case ruleConflict
    case nothingToRoute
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
    case ownerAlreadyRunning
    case appUnreachable
    case protocolError
    case internalFailure
}

public struct ControlError: Error, Equatable, Sendable, Codable {
    public let kind: ControlErrorKind
    public let message: String
    public let detail: JSONValue?

    public init(_ kind: ControlErrorKind, _ message: String, detail: JSONValue? = nil) {
        self.kind = kind
        self.message = message
        self.detail = detail
    }
}

/// One request line: `{"version":2,"command":"map","arguments":{...}}`.
public struct ControlRequest: Equatable, Sendable, Codable {
    /// Both directions carry it; a line of any other version is refused
    /// before it runs. Version 2: `import` previews unless `apply`, `on`
    /// takes the approval flags, and responses carry the version too.
    public static let currentVersion = 2
    public let version: Int
    public let command: String
    public let arguments: [String: JSONValue]

    public init(command: String, arguments: [String: JSONValue] = [:]) {
        self.version = Self.currentVersion
        self.command = command
        self.arguments = arguments
    }

    /// Strict: the three keys and nothing else.
    public static func parse(_ line: Data) -> Result<ControlRequest, ControlError> {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: line), let object = value.object else {
            return .failure(ControlError(.protocolError, "request is not a JSON object"))
        }
        let unknown = Set(object.keys).subtracting(["version", "command", "arguments"])
        guard unknown.isEmpty else {
            return .failure(ControlError(.protocolError, "unknown request field: \(unknown.sorted().joined(separator: ", "))"))
        }
        guard let version = object["version"]?.int else { return .failure(ControlError(.protocolError, "version must be an integer")) }
        guard version == currentVersion else {
            return .failure(ControlError(.protocolError, "unsupported version \(version)", detail: .object(["supported": .int(currentVersion)])))
        }
        guard let command = object["command"]?.string else { return .failure(ControlError(.protocolError, "command must be a string")) }
        let arguments: [String: JSONValue]
        switch object["arguments"] {
        case nil: arguments = [:]
        case .object(let given)?: arguments = given
        default: return .failure(ControlError(.protocolError, "arguments must be an object"))
        }
        return .success(ControlRequest(version: version, command: command, arguments: arguments))
    }

    private init(version: Int, command: String, arguments: [String: JSONValue]) {
        self.version = version
        self.command = command
        self.arguments = arguments
    }
}

/// One response line: `{"version":2,"ok":true,"result":...}` or
/// `{"version":2,"ok":false,"error":{"kind","message","detail"}}`.
public enum ControlResponse: Equatable, Sendable {
    case success(JSONValue)
    case failure(ControlError)

    public var json: JSONValue {
        let version = JSONValue.int(ControlRequest.currentVersion)
        switch self {
        case .success(let result): return .object(["version": version, "ok": .bool(true), "result": result])
        case .failure(let error): return .object(["version": version, "ok": .bool(false), "error": JSONValue(encoding: error)])
        }
    }

    /// Nil for a line that is not a response of the current version.
    public static func parse(_ line: Data) -> ControlResponse? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: line), let ok = value["ok"]?.bool,
              value["version"]?.int == ControlRequest.currentVersion
        else { return nil }
        if ok, let result = value["result"] { return .success(result) }
        if !ok, let error = value["error"]?.decoded(as: ControlError.self) { return .failure(error) }
        return nil
    }
}

/// Reads typed arguments and rejects any key nobody asked for.
public struct ArgumentReader {
    private let values: [String: JSONValue]
    private var used: Set<String> = []

    public init(_ values: [String: JSONValue]) {
        self.values = values
    }

    public mutating func string(_ key: String) throws(ControlError) -> String? {
        used.insert(key)
        guard let value = values[key] else { return nil }
        guard let text = value.string else { throw ControlError(.usage, "\(key) must be a string") }
        return text
    }

    public mutating func requiredString(_ key: String) throws(ControlError) -> String {
        guard let text = try string(key) else { throw ControlError(.usage, "\(key) is required") }
        return text
    }

    public mutating func bool(_ key: String) throws(ControlError) -> Bool? {
        used.insert(key)
        guard let value = values[key] else { return nil }
        guard let flag = value.bool else { throw ControlError(.usage, "\(key) must be true or false") }
        return flag
    }

    public mutating func int(_ key: String) throws(ControlError) -> Int? {
        used.insert(key)
        guard let value = values[key] else { return nil }
        guard let number = value.int else { throw ControlError(.usage, "\(key) must be an integer") }
        return number
    }

    public mutating func strings(_ key: String) throws(ControlError) -> [String]? {
        used.insert(key)
        guard let value = values[key] else { return nil }
        guard let items = value.array else { throw ControlError(.usage, "\(key) must be an array of strings") }
        var out: [String] = []
        for item in items {
            guard let text = item.string else { throw ControlError(.usage, "\(key) must be an array of strings") }
            out.append(text)
        }
        return out
    }

    public func finish() throws(ControlError) {
        let unknown = Set(values.keys).subtracting(used)
        guard unknown.isEmpty else { throw ControlError(.usage, "unknown argument: \(unknown.sorted().joined(separator: ", "))") }
    }
}
