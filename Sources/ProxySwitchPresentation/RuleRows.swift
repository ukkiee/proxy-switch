import Foundation
import ProxySwitchControl
import ProxySwitchCore

/// Whether a rule's target answered while the panel was open.
public enum ReachDot: Equatable, Sendable {
    /// Passthrough: there is no target of ours to ask.
    case none
    case unknown
    case up
    case down
}

public struct RuleRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let pattern: String
    public let isRegex: Bool
    public let target: String
    public let enabled: Bool
    public let isCLI: Bool
    public let reach: ReachDot
}

public enum RuleRows {
    /// `answers` is keyed by `TargetProbe.key`; a target not asked yet is unknown.
    public static func rows(_ rules: [Rule], answers: [String: Bool]) -> [RuleRow] {
        rules.map { rule in
            let reach: ReachDot
            if let key = TargetProbe.key(rule.target) {
                reach = answers[key].map { $0 ? .up : .down } ?? .unknown
            } else {
                reach = .none
            }
            let (pattern, isRegex): (String, Bool) = switch rule.match {
            case .pattern(let text, _): (text, false)
            case .regex(let source, _, _): (source, true)
            }
            return RuleRow(id: rule.id, pattern: pattern, isRegex: isRegex, target: targetText(rule.target), enabled: rule.enabled,
                           isCLI: rule.source == .cli, reach: reach)
        }
    }

    public static func targetText(_ target: RuleTarget) -> String {
        switch target {
        case .local(let port): "localhost:\(port)"
        case .remote(let origin): origin
        case .passthrough: Copy.passthroughTarget
        }
    }
}

/// The address the panel asks to see whether a target is up.
public enum TargetProbe {
    public static let timeout = Duration.seconds(2)
    /// How often the dots are refreshed while the panel stays open.
    public static let interval = Duration.seconds(5)

    public static func key(_ target: RuleTarget) -> String? {
        switch target {
        case .local(let port): "http://localhost:\(port)/"
        case .remote(let origin): origin.hasSuffix("/") ? origin : origin + "/"
        case .passthrough: nil
        }
    }

    /// Each target once, in the order the rules name them.
    public static func targets(_ rules: [Rule]) -> [String] {
        var seen = Set<String>()
        return rules.compactMap { key($0.target) }.filter { seen.insert($0).inserted }
    }

    /// Any HTTP answer, an error page included, means something listens.
    public static func answered(_ result: Result<HTTPReply, HTTPFailure>) -> Bool {
        if case .success = result { return true }
        return false
    }
}

/// Local servers that did not answer the panel's target check. The checks
/// run only while the panel is open, so after it closes an answer counts
/// for `staleAfter` and then no longer: no check runs in the background.
public struct LocalTargetWatch: Equatable, Sendable {
    public static let staleAfter: TimeInterval = 60

    private var downTargets: [String] = []
    private var closedAt: Date?

    public init() {}

    /// `answers`: keyed by `TargetProbe.key`. Only enabled local targets count.
    public mutating func record(answers: [String: Bool], rules: [Rule]) {
        var seen = Set<String>()
        downTargets = rules.filter(\.enabled).compactMap { rule -> String? in
            guard case .local(let port) = rule.target, let key = TargetProbe.key(rule.target), answers[key] == false else { return nil }
            let name = "localhost:\(port)"
            return seen.insert(name).inserted ? name : nil
        }
        closedAt = nil
    }

    public mutating func panelClosed(at time: Date) {
        closedAt = time
    }

    public func down(at now: Date) -> [String] {
        if let closedAt, now.timeIntervalSince(closedAt) >= Self.staleAfter { return [] }
        return downTargets
    }
}
