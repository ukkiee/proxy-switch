import ProxySwitchApplication
import ProxySwitchCore

/// What a phone reaches through this Mac past the rules' own targets. A
/// "keep the real server" rule sends a phone's request to the host it names,
/// on any port; with a wildcard host that is every name under it, VPN-only
/// hosts included. The engine lets this through on purpose and only keeps
/// it off this Mac itself, so the phone screen says so.
public enum PhoneReach {
    /// The wildcard hosts of the enabled passthrough rules, saved and
    /// project ones, each once, in rule order.
    public static func wildcardPassthroughHosts(_ status: ControllerStatus) -> [String] {
        var hosts: [String] = []
        for rule in status.rules + (status.projectRules?.rules ?? []) where rule.enabled && rule.target == .passthrough {
            for host in RuleScope(rule).hosts where host.isWildcard && !hosts.contains(host.text) {
                hosts.append(host.text)
            }
        }
        return hosts
    }
}
