import Foundation

/// The address a listening socket is bound to, as far as a local target
/// goes: the engine connects to `localhost:<port>` at ::1 and 127.0.0.1 only.
public enum BindAddress: Equatable, Sendable {
    /// 127.0.0.1, ::1, or 127.0.0.1 written as an IPv4-mapped IPv6 address.
    case loopback
    /// 0.0.0.0 or ::, which takes the loopback addresses too.
    case wildcard
    /// Any other address: a LAN address, or a loopback one other than
    /// 127.0.0.1 (127.0.0.2 is loopback but not where the engine connects).
    case other

    /// The four bytes of an IPv4 address in network order.
    public init(ipv4 bytes: [UInt8]) {
        switch bytes {
        case [127, 0, 0, 1]: self = .loopback
        case [0, 0, 0, 0]: self = .wildcard
        default: self = .other
        }
    }

    /// The sixteen bytes of an IPv6 address in network order.
    public init(ipv6 bytes: [UInt8]) {
        guard bytes.count == 16 else {
            self = .other
            return
        }
        if bytes == Array(repeating: 0, count: 15) + [1] {
            self = .loopback
        } else if bytes.allSatisfy({ $0 == 0 }) {
            self = .wildcard
        } else if bytes.prefix(12).elementsEqual(Array(repeating: 0, count: 10) + [0xff, 0xff]) {
            self.init(ipv4: Array(bytes.suffix(4)))
        } else {
            self = .other
        }
    }

    public var reachableAsLocalhost: Bool { self != .other }
}

/// One TCP socket in the listening state, owned by one of this user's processes.
public struct ListeningSocket: Equatable, Sendable {
    public var port: Int
    public var address: BindAddress
    public var pid: Int32
    /// The process's short name, as `ps -c` shows it.
    public var process: String
    /// The process's working directory; nil when it did not read.
    public var directory: String?

    public init(port: Int, address: BindAddress, pid: Int32, process: String, directory: String?) {
        self.port = port
        self.address = address
        self.pid = pid
        self.process = process
        self.directory = directory
    }
}

/// Why no list of listening sockets came back. An empty list is not a failure.
public enum ListeningScanFailure: Error, Equatable, Sendable {
    /// The list of this user's processes did not read; the errno.
    case processListFailed(Int32)
}

/// Reads which TCP ports this user's processes listen on, once per call.
/// Other users' processes, root's included, are never read.
public protocol ListeningPorts: Sendable {
    func scan() -> Result<[ListeningSocket], ListeningScanFailure>
}
