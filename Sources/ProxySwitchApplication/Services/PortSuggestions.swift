import Foundation
import ProxySwitchCore

/// A port worth offering as a rule's local target: one per port.
public struct PortSuggestion: Equatable, Sendable {
    public let port: Int
    public let pid: Int32
    public let process: String
    /// The listening process's working directory, nil when it is `/` or unknown.
    public let directory: String?
    /// False for a port listened on only at an address the engine does not try.
    public let reachableAsLocalhost: Bool
    /// The rules, saved then project ones, that already send to `localhost:<port>`.
    public let ruleIDs: [String]

    public init(port: Int, pid: Int32, process: String, directory: String?, reachableAsLocalhost: Bool, ruleIDs: [String]) {
        self.port = port
        self.pid = pid
        self.process = process
        self.directory = directory
        self.reachableAsLocalhost = reachableAsLocalhost
        self.ruleIDs = ruleIDs
    }

    /// The last name of `directory`: what tells one `node` from another.
    public var folder: String? { directory.map { URL(fileURLWithPath: $0).lastPathComponent } }
}

public enum PortSuggestions {
    public enum Scope: Equatable, Sendable {
        /// Ports a rule can reach at localhost, outside `dynamicPorts`, held by
        /// a process started in a project folder. System and app daemons
        /// mostly run in `/`, an app's container or the home folder.
        case suggested
        /// Every port this user's processes listen on.
        case all
    }

    /// The IANA dynamic range (RFC 6335), where macOS also picks ports for a
    /// bind to port 0. Tools that listen on a port picked for them land here;
    /// a dev server is set to a fixed port below it.
    public static let dynamicPorts = 49152...65535

    /// Folders a process runs in without it being a project: the system's,
    /// Homebrew's and apps' own. Each holds everything below it.
    static let systemFolders = ["/System", "/Library", "/Applications", "/private", "/var", "/usr", "/opt", "/tmp"]

    /// Ports in ascending order, one entry each. The engine's own port is
    /// never offered: a rule to it would send the engine its own requests.
    /// `home` is not a project folder, nor is anything in its Library.
    public static func rank(_ sockets: [ListeningSocket], enginePort: Int?, rules: [Rule], scope: Scope,
                            home: String = NSHomeDirectory()) -> [PortSuggestion] {
        let byPort = Dictionary(grouping: sockets.filter { $0.port != enginePort }, by: \.port)
        return byPort.keys.sorted().compactMap { port -> PortSuggestion? in
            guard let socket = byPort[port]?.min(by: { preferred($0, over: $1, home: home) }) else { return nil }
            let directory = projectDirectory(socket.directory)
            if scope == .suggested,
               !socket.address.reachableAsLocalhost || dynamicPorts.contains(port) || !isProject(directory, home: home) { return nil }
            let ruleIDs = rules.filter { $0.target == .local(port: port) }.map(\.id)
            return PortSuggestion(port: port, pid: socket.pid, process: socket.process, directory: directory,
                                  reachableAsLocalhost: socket.address.reachableAsLocalhost, ruleIDs: ruleIDs)
        }
    }

    /// Of two sockets on one port: the one reachable at localhost, then the
    /// one in a project folder, then the lower pid, so the pick is stable.
    private static func preferred(_ a: ListeningSocket, over b: ListeningSocket, home: String) -> Bool {
        func key(_ socket: ListeningSocket) -> (Int, Int, Int32) {
            (socket.address.reachableAsLocalhost ? 0 : 1, isProject(projectDirectory(socket.directory), home: home) ? 0 : 1, socket.pid)
        }
        return key(a) < key(b)
    }

    private static func projectDirectory(_ directory: String?) -> String? {
        guard let directory, !directory.isEmpty, directory != "/" else { return nil }
        return directory
    }

    static func isProject(_ directory: String?, home: String) -> Bool {
        guard let directory else { return false }
        func within(_ folder: String) -> Bool { directory == folder || directory.hasPrefix(folder + "/") }
        return directory != home && !within(home + "/Library") && !systemFolders.contains(where: within)
    }
}
