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
