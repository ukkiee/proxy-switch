import Foundation

public enum PACFile: Equatable, Sendable {
    /// No enabled rule sends anything anywhere, so there is nothing to turn on.
    case nothingToRoute
    case script(String)
}

public struct PACPortOutOfRange: Error, Equatable, Sendable {
    public let port: Int
}

extension RuleBook {
    /// Sends the hosts of routed rules (`routedHostPatterns`) to the local
    /// proxy and everything else DIRECT. A PAC script sees only the host of an
    /// https request, so schemes, ports and paths are the engine's to judge.
    public func pac(proxyPort: Int, proxyHost: String = "127.0.0.1") throws(PACPortOutOfRange) -> PACFile {
        guard (1...65535).contains(proxyPort) else { throw PACPortOutOfRange(port: proxyPort) }
        let hosts = routedHostPatterns
        guard !hosts.isEmpty else { return .nothingToRoute }
        let exact = Set(hosts.filter { !$0.isWildcard }.map(\.base)).sorted()
        let suffixes = Set(hosts.filter(\.isWildcard).map { "." + $0.base }).sorted()
        return .script(renderPAC(exact: exact, suffixes: suffixes, proxyHost: proxyHost, proxyPort: proxyPort))
    }
}

extension RuleBook {
    /// The host patterns whose traffic has to pass through the engine: those of
    /// enabled rules that send somewhere, or that pass through while changing
    /// something (`Rule.rewrites`). A passthrough rule that changes nothing adds
    /// none, since it only carves an exception out of hosts another rule already
    /// sends. The PAC file,
    /// the engine's choice to open a CONNECT and the CORS origin check all read
    /// this one list.
    public var routedHostPatterns: [HostPattern] { routed }

    /// Whether the engine should look inside a connection to `host`: the
    /// same hosts the PAC file sends to it.
    public func routes(host: String) -> Bool {
        let lower = host.lowercased()
        return routedHostPatterns.contains { $0.matches(lower) }
    }
}

/// Host names go in as JSON string arrays, which are valid JavaScript, so no
/// host text can end a string or the script early.
func renderPAC(exact: [String], suffixes: [String], proxyHost: String, proxyPort: Int) -> String {
    let proxy = "PROXY \(proxyHost):\(proxyPort)"
    return """
    function FindProxyForURL(url, host) {
      var exact = \(jsonArray(exact));
      var suffixes = \(jsonArray(suffixes));
      var proxy = \(jsonArray([proxy]))[0];
      var h = String(host).toLowerCase();
      for (var i = 0; i < exact.length; i++) {
        if (h === exact[i]) return proxy;
      }
      for (var j = 0; j < suffixes.length; j++) {
        var s = suffixes[j];
        if (h.length > s.length && h.substring(h.length - s.length) === s) return proxy;
      }
      return "DIRECT";
    }

    """
}

private func jsonArray(_ strings: [String]) -> String {
    // An array of strings always encodes.
    String(decoding: try! JSONEncoder().encode(strings), as: UTF8.self)
}
