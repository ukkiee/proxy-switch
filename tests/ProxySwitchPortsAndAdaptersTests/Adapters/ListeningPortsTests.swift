import Darwin
import Foundation
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication

/// Reads the real process table, but only to find sockets this test opened.
@Suite(.scansProcessTable) struct LibprocListeningPortsTests {
    /// A TCP socket bound to the address on a port the kernel picks, and that port.
    func bound(_ family: Int32, listening: Bool) throws -> (fd: Int32, port: Int) {
        let fd = socket(family, SOCK_STREAM, 0)
        try #require(fd >= 0)
        var result: Int32
        if family == AF_INET {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        } else {
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_addr = in6addr_loopback
            result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        }
        try #require(result == 0)
        if listening { try #require(listen(fd, 1) == 0) }
        var name = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        try #require(withUnsafeMutablePointer(to: &name) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } } == 0)
        let port = withUnsafePointer(to: &name) { pointer in
            family == AF_INET
                ? pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
                : pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin6_port) }
        }
        return (fd, Int(port))
    }

    func mine(on port: Int) throws -> [ListeningSocket] {
        try LibprocListeningPorts().scan().get().filter { $0.port == port && $0.pid == getpid() }
    }

    @Test func findsThisProcesssListeningSockets() throws {
        let v4 = try bound(AF_INET, listening: true)
        defer { close(v4.fd) }
        let v6 = try bound(AF_INET6, listening: true)
        defer { close(v6.fd) }
        let found4 = try mine(on: v4.port)
        #expect(found4.map(\.address) == [.loopback])
        #expect(found4.first?.process.isEmpty == false)
        let resolved = { (path: String) in URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        #expect(found4.first?.directory.map(resolved) == resolved(FileManager.default.currentDirectoryPath))
        #expect(try mine(on: v6.port).map(\.address) == [.loopback])
    }

    @Test func leavesOutASocketThatDoesNotListen() throws {
        let quiet = try bound(AF_INET, listening: false)
        defer { close(quiet.fd) }
        #expect(try mine(on: quiet.port).isEmpty)
    }
}
