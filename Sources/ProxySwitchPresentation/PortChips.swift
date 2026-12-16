import Foundation
import ProxySwitchApplication
import ProxySwitchCore

/// One listening port the add form offers under its target field.
public struct PortChip: Equatable, Identifiable, Sendable {
    public let port: Int
    /// The listening process's working folder name, what tells servers apart.
    public let folder: String
    public let hasRule: Bool
    /// The process and its full folder, for the pointer's tooltip.
    public let help: String
    public let accessibilityLabel: String

    public var id: Int { port }
    /// What choosing the chip puts in the target field.
    public var target: String { "localhost:\(port)" }
}

public enum PortChips {
    /// The most the form shows: they share one line beside the label.
    public static let limit = 3

    /// The suggested ports (`PortSuggestions.Scope.suggested`) for the add
    /// form: ports no rule sends to yet first, each group by port, at most
    /// `limit`. Empty when the ports did not read, as when none listen: the
    /// form just shows no line.
    public static func chips(_ scan: Result<[ListeningSocket], ListeningScanFailure>, status: ControllerStatus) -> [PortChip] {
        guard case .success(let sockets) = scan else { return [] }
        let rules = status.rules + (status.projectRules?.rules ?? [])
        let ranked = PortSuggestions.rank(sockets, enginePort: status.engine?.port, rules: rules, scope: .suggested)
        let ordered = ranked.filter { $0.ruleIDs.isEmpty } + ranked.filter { !$0.ruleIDs.isEmpty }
        return ordered.prefix(limit).map { suggestion in
            let folder = suggestion.folder ?? suggestion.process
            let place = suggestion.directory.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? folder
            var help = "\(suggestion.process) · \(place)"
            if !suggestion.ruleIDs.isEmpty { help += "\n" + Copy.portHasRule }
            return PortChip(port: suggestion.port, folder: folder, hasRule: !suggestion.ruleIDs.isEmpty, help: help,
                            accessibilityLabel: Copy.portSuggestionFill(port: suggestion.port, process: suggestion.process, folder: folder))
        }
    }
}

extension RuleForm {
    /// Whether the form offers listening ports: only while a server target
    /// is still to be typed, so a chosen or typed target is never covered.
    public var suggestsTargetPorts: Bool {
        targetMode == .server && target.trimmingCharacters(in: .whitespaces).isEmpty
    }
}
