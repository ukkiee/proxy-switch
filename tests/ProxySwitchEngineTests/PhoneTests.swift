import Crypto
import Foundation
import NIOCore
import NIOPosix
import Synchronization
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// The phone listener on 127.0.0.1 stands in for a LAN address: what it lets
/// a device do depends on the source address being on the list, and every
/// test client connects from 127.0.0.1.
@Suite struct PhoneTests {
    static let token = String(repeating: "ab", count: PhoneLink.tokenBytes)

    /// One request on its own connection; the whole answer once the engine closed it.
    static func exchange(port: Int, _ request: String) async throws -> String {
        let client = try await TestClient.connect(port: port)
        try await client.send(request)
        try await client.waitClosed()
        return client.text
    }

    static func admin(_ harness: Harness, _ method: String, _ path: String, body: String = "") async throws -> String {
        try await exchange(port: harness.engine.port,
                           "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)")
    }

    static func open(_ harness: Harness, port: Int = 0, devices: [String] = [], token: String? = Self.token,
                     seconds: Int? = 600, address: String = "127.0.0.1") async throws -> String {
        let request = PhoneOpenRequest(address: address, port: port, devices: devices, pairingToken: token, pairingSeconds: token == nil ? nil : seconds)
        return try await admin(harness, "PUT", harness.engine.identity.phonePath, body: String(decoding: try JSONEncoder().encode(request), as: UTF8.self))
    }

    static func state(_ harness: Harness) async throws -> PhoneState {
        let answer = try await admin(harness, "GET", harness.engine.identity.phonePath)
        let body = try #require(answer.range(of: "\r\n\r\n")).upperBound
        return try JSONDecoder().decode(PhoneState.self, from: Data(answer[body...].utf8))
    }

    static func phonePort(_ harness: Harness) async throws -> Int {
        try #require(try await state(harness).port)
    }

    /// The Host header a phone sends to the listener's own paths.
    static func own(_ port: Int) -> String { "Host: 127.0.0.1:\(port)\r\n" }

    /// Pairs from 127.0.0.1, retrying while slots that closed connections held are let go.
    /// A pairing is answered with a redirect to the setup page.
    static func pairs(port: Int, token: String = Self.token) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            let answer = try await exchange(port: port, "GET /pair/\(token) HTTP/1.1\r\n\(own(port))\r\n")
            if answer.hasPrefix("HTTP/1.1 303") { return true }
            if !answer.isEmpty { return false }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    @Test func aDeviceNotLetInGetsNoProxyNoPACAndNoAdminPath() async throws {
        let target = try await FakeServer.start(reply: .text("local"))
        try await Harness.with([rule("a", "plain.test", .local(port: target.port))]) { harness in
            #expect(try await Self.open(harness).hasPrefix("HTTP/1.1 200"))
            let port = try await Self.phonePort(harness)
            let identity = harness.engine.identity
            // Closed without an answer: nothing tells it this is a proxy.
            #expect(try await Self.exchange(port: port, "GET http://plain.test/ HTTP/1.1\r\nHost: plain.test\r\n\r\n") == "")
            #expect(try await Self.exchange(port: port, "CONNECT plain.test:443 HTTP/1.1\r\nHost: plain.test:443\r\n\r\n") == "")
            #expect(try await Self.exchange(port: port, "POST /x HTTP/1.1\r\n\(Self.own(port))Content-Length: 0\r\n\r\n") == "")
            for path in [PhoneLink.pacPath, PhoneLink.certificatePath, PhoneLink.setupPath, PhoneLink.setupStatusPath,
                         identity.pacPath, identity.requestsPath, identity.phonePath, "/", "/pair"] {
                let answer = try await Self.exchange(port: port, "GET \(path) HTTP/1.1\r\n\(Self.own(port))\r\n")
                #expect(answer == "", "\(path)")
            }
            // The one path it may use, one request a connection.
            let wrong = String(repeating: "cd", count: PhoneLink.tokenBytes)
            let pipelined = try await Self.exchange(port: port, "GET /pair/\(wrong) HTTP/1.1\r\n\(Self.own(port))\r\n"
                + "GET http://plain.test/ HTTP/1.1\r\nHost: plain.test\r\n\r\n")
            #expect(pipelined.hasPrefix("HTTP/1.1 404"))
            #expect(pipelined.components(separatedBy: "HTTP/1.1 ").count == 2)
            #expect(target.requests.isEmpty)
        }
        await target.stop()
    }

    @Test func theRightTokenLetsTheDeviceInOnceAndAWrongOneDoesNot() async throws {
        let target = try await FakeServer.start(reply: .text("local"))
        try await Harness.with([rule("a", "plain.test", .local(port: target.port))]) { harness in
            _ = try await Self.open(harness)
            let port = try await Self.phonePort(harness)
            let wrong = String(repeating: "cd", count: PhoneLink.tokenBytes)
            #expect(try await Self.exchange(port: port, "GET /pair/\(wrong) HTTP/1.1\r\n\(Self.own(port))\r\n").hasPrefix("HTTP/1.1 404"))
            #expect(try await Self.exchange(port: port, "GET /pair/\(Self.token.prefix(8)) HTTP/1.1\r\n\(Self.own(port))\r\n").hasPrefix("HTTP/1.1 404"))
            #expect(try await Self.state(harness).devices.isEmpty)
            #expect(try await Self.state(harness).pairingPending)

            #expect(try await Self.exchange(port: port, "GET /pair/\(Self.token) HTTP/1.1\r\n\(Self.own(port))\r\n").hasPrefix("HTTP/1.1 303"))
            let after = try await Self.state(harness)
            #expect(after.devices == ["127.0.0.1"])
            #expect(!after.pairingPending)
            // Used up: a second device with the same QR code gets nothing.
            _ = try await Self.admin(harness, "POST", harness.engine.identity.phoneRevokePath, body: #"{"device":"127.0.0.1"}"#)
            #expect(try await Self.exchange(port: port, "GET /pair/\(Self.token) HTTP/1.1\r\n\(Self.own(port))\r\n").hasPrefix("HTTP/1.1 404"))
            #expect(try await Self.state(harness).devices.isEmpty)
        }
        await target.stop()
    }

    @Test func anExpiredTokenLetsNobodyIn() async throws {
        try await Harness.with([]) { harness in
            _ = try await Self.open(harness, seconds: 0)
            let port = try await Self.phonePort(harness)
            #expect(try await Self.exchange(port: port, "GET /pair/\(Self.token) HTTP/1.1\r\n\(Self.own(port))\r\n").hasPrefix("HTTP/1.1 404"))
            #expect(try await Self.state(harness).devices.isEmpty)
        }
    }

    @Test func aDeviceLetInReachesRuleHostsOnlyAndNeverTheAdminPaths() async throws {
        let target = try await FakeServer.start(reply: .text("local"))
        try await Harness.with([rule("a", "plain.test", .local(port: target.port))]) { harness in
            _ = try await Self.open(harness, devices: ["127.0.0.1"], token: nil)
            let port = try await Self.phonePort(harness)
            let identity = harness.engine.identity
            let client = try await TestClient.connect(port: port)
            try await client.send("GET http://plain.test/hi HTTP/1.1\r\nHost: plain.test\r\n\r\n")
            #expect(try await client.waitFor("hello from local").hasPrefix("HTTP/1.1 200"))
            await client.close()

            #expect(try await Self.exchange(port: port, "GET http://elsewhere.test/ HTTP/1.1\r\nHost: elsewhere.test\r\n\r\n").hasPrefix("HTTP/1.1 403"))
            #expect(try await Self.exchange(port: port, "CONNECT elsewhere.test:443 HTTP/1.1\r\nHost: elsewhere.test:443\r\n\r\n").hasPrefix("HTTP/1.1 403"))
            for (method, path) in [("GET", identity.requestsPath), ("DELETE", identity.requestsPath), ("POST", identity.reloadPath), ("GET", identity.phonePath),
                                   ("DELETE", identity.phonePath), ("GET", identity.pacPath)] {
                let answer = try await Self.exchange(port: port, "\(method) \(path) HTTP/1.1\r\n\(Self.own(port))Content-Length: 0\r\nConnection: close\r\n\r\n")
                #expect(answer.hasPrefix("HTTP/1.1 404"), "\(method) \(path)")
            }
            // The DELETE above did not clear the log: the phone's request is still in it.
            #expect(harness.engine.recentRequests().contains { $0.url == "http://plain.test/hi" })
            #expect(try await Self.state(harness).open)
        }
        await target.stop()
    }

    @Test func theLANPACPointsAtTheAddressAndPortThePhoneReached() async throws {
        try await Harness.with([rule("a", "plain.test", .local(port: 3000))]) { harness in
            _ = try await Self.open(harness, devices: ["127.0.0.1"], token: nil)
            let port = try await Self.phonePort(harness)
            let lan = try await Self.exchange(port: port, "GET \(PhoneLink.pacPath) HTTP/1.1\r\n\(Self.own(port))Connection: close\r\n\r\n")
            #expect(lan.contains("PROXY 127.0.0.1:\(port)"))
            #expect(lan.contains("plain.test"))
            let own = try await Self.admin(harness, "GET", harness.engine.identity.pacPath)
            #expect(own.contains("PROXY 127.0.0.1:\(harness.engine.port)"))
        }
    }

    @Test func theCertificateIsTheCAFileAndCarriesNoKey() async throws {
        try await Harness.with([]) { harness in
            _ = try await Self.open(harness, devices: ["127.0.0.1"], token: nil)
            let port = try await Self.phonePort(harness)
            let answer = try await rawExchange(port: port, "GET \(PhoneLink.certificatePath) HTTP/1.1\r\n\(Self.own(port))Connection: close\r\n\r\n")
            let end = try #require(indexAfterHead(answer))
            let head = String(decoding: answer[..<end], as: UTF8.self)
            let body = Array(answer[end...])
            #expect(head.hasPrefix("HTTP/1.1 200"))
            #expect(head.contains("Content-Type: application/x-x509-ca-cert"))
            let der = try Data(contentsOf: URL(fileURLWithPath: CertificateAuthority.certificateDERPath(in: harness.ca.directory)))
            #expect(body == Array(der))

            let keyPEM = try String(contentsOfFile: CertificateAuthority.keyPath(in: harness.ca.directory), encoding: .utf8)
            let keyBase64 = keyPEM.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
            let keyDER = try #require(Data(base64Encoded: keyBase64))
            #expect(!contains(answer, Array(keyDER)))
            #expect(!contains(answer, Array(harness.ca.authority.privateKey.rawRepresentation)))
            #expect(!contains(answer, Array(keyBase64.utf8.prefix(32))))
        }
    }

    @Test func revokingClosesTheDevicesOpenConnections() async throws {
        let target = try await FakeServer.start(reply: .text("local"))
        try await Harness.with([rule("a", "plain.test", .local(port: target.port))]) { harness in
            _ = try await Self.open(harness, devices: ["127.0.0.1"], token: nil)
            let port = try await Self.phonePort(harness)
            let client = try await TestClient.connect(port: port)
            try await client.send("GET http://plain.test/ HTTP/1.1\r\nHost: plain.test\r\n\r\n")
            try await client.waitFor("hello from local")
            _ = try await Self.admin(harness, "POST", harness.engine.identity.phoneRevokePath, body: #"{"device":"127.0.0.1"}"#)
            try await client.waitClosed()
            #expect(try await Self.state(harness).devices.isEmpty)
        }
        await target.stop()
    }

    @Test func onlyAPrivateAddressOrLoopbackIsOpened() async throws {
        try await Harness.with([]) { harness in
            for address in ["0.0.0.0", "8.8.8.8", "::", "192.168.001.2"] {
                let answer = try await Self.open(harness, port: 9117, address: address)
                #expect(answer.hasPrefix("HTTP/1.1 400"), "\(address)")
                #expect(answer.contains("addressNotAllowed"), "\(address)")
            }
            #expect(try await Self.state(harness).open == false)
        }
    }

    @Test func aPortSomeoneListensOnIsReportedNotSwapped() async throws {
        let other = try await FakeServer.start(reply: .text("other"))
        try await Harness.with([]) { harness in
            let answer = try await Self.open(harness, port: other.port)
            #expect(answer.hasPrefix("HTTP/1.1 409"))
            #expect(answer.contains("portInUse"))
            #expect(try await Self.state(harness).open == false)
        }
        await other.stop()
    }

    /// A rule change starts the new engine before the old one stops; the
    /// new one can take the port once the old one closed it.
    @Test func closingFreesThePortForTheNextEngine() async throws {
        try await Harness.with([]) { first in
            _ = try await Self.open(first, devices: ["127.0.0.1"], token: nil)
            let port = try await Self.phonePort(first)
            // The phone has an open connection when the old engine lets go.
            let client = try await TestClient.connect(port: port)
            try await Harness.with([]) { second in
                #expect(try await Self.open(second, port: port).contains("portInUse"))
                #expect(try await Self.admin(first, "DELETE", first.engine.identity.phonePath).hasPrefix("HTTP/1.1 200"))
                try await client.waitClosed()
                #expect(try await Self.open(second, port: port, devices: ["127.0.0.1"], token: nil).hasPrefix("HTTP/1.1 200"))
                #expect(try await Self.state(second).devices == ["127.0.0.1"])
            }
        }
    }

    @Test func stoppingTheEngineClosesThePhoneListener() async throws {
        var port = 0
        try await Harness.with([]) { harness in
            _ = try await Self.open(harness)
            port = try await Self.phonePort(harness)
        }
        await #expect(throws: (any Error).self) { _ = try await TestClient.connect(port: port) }
    }

    @Test func aDeviceNotLetInGetsNoCertificateUntilItPairs() async throws {
        try await Harness.with([]) { harness in
            _ = try await Self.open(harness)
            let port = try await Self.phonePort(harness)
            for method in ["GET", "HEAD"] {
                #expect(try await Self.exchange(port: port, "\(method) \(PhoneLink.certificatePath) HTTP/1.1\r\n\(Self.own(port))\r\n") == "", "\(method)")
            }
            let paired = try await Self.exchange(port: port, "GET /pair/\(Self.token) HTTP/1.1\r\n\(Self.own(port))\r\n")
            #expect(paired.hasPrefix("HTTP/1.1 303"))
            let setup = try await Self.exchange(port: port, "GET \(PhoneLink.setupPath) HTTP/1.1\r\n\(Self.own(port))Connection: close\r\n\r\n")
            #expect(setup.contains("href=\"\(PhoneLink.certificatePath)\""))
            let certificate = try await Self.exchange(port: port, "GET \(PhoneLink.certificatePath) HTTP/1.1\r\n\(Self.own(port))Connection: close\r\n\r\n")
            #expect(certificate.hasPrefix("HTTP/1.1 200"))
        }
    }

    /// A page the phone opened can point its own name at the Mac's address;
    /// its requests then carry that name as Host.
    @Test func thePhonePathsAnswerOnlyToThisListenersAddressAndPort() async throws {
        try await Harness.with([rule("a", "internal.acme.test", .local(port: 3000))]) { harness in
            _ = try await Self.open(harness, devices: ["127.0.0.1"], token: nil)
            let port = try await Self.phonePort(harness)
            for host in ["rebind.acme.test:\(port)", "127.0.0.1", "127.0.0.1:\(port + 1)", "localhost:\(port)", "127.0.0.1.:\(port)"] {
                for path in [PhoneLink.pacPath, PhoneLink.certificatePath, PhoneLink.setupPath, PhoneLink.setupStatusPath, "/pair/\(Self.token)"] {
                    let answer = try await Self.exchange(port: port, "GET \(path) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n\r\n")
                    #expect(answer == "", "\(host) \(path)")
                }
            }
            let pac = try await Self.exchange(port: port, "GET \(PhoneLink.pacPath) HTTP/1.1\r\n\(Self.own(port))Connection: close\r\n\r\n")
            #expect(pac.hasPrefix("HTTP/1.1 200"))
        }
        try await Harness.with([]) { harness in
            _ = try await Self.open(harness)
            let port = try await Self.phonePort(harness)
            #expect(try await Self.exchange(port: port, "GET /pair/\(Self.token) HTTP/1.1\r\nHost: rebind.acme.test:\(port)\r\n\r\n") == "")
            #expect(try await Self.state(harness).pairingPending)
        }
    }

    @Test func anUnpairedRequestWithABodyIsClosedUnanswered() async throws {
        try await Harness.with([]) { harness in
            _ = try await Self.open(harness)
            let port = try await Self.phonePort(harness)
            for framing in ["Content-Length: 1\r\n\r\nx", "Transfer-Encoding: chunked\r\n\r\n1\r\nx\r\n0\r\n\r\n"] {
                let answer = try await Self.exchange(port: port, "GET /pair/\(Self.token) HTTP/1.1\r\n\(Self.own(port))\(framing)")
                #expect(answer == "", "\(framing)")
            }
            #expect(try await Self.state(harness).pairingPending)
            // An empty body says none follows; the code still works.
            let empty = try await Self.exchange(port: port, "GET /pair/\(Self.token) HTTP/1.1\r\n\(Self.own(port))Content-Length: 0\r\n\r\n")
            #expect(empty.hasPrefix("HTTP/1.1 303"))
        }
    }

    @Test func anUnpairedConnectionEndsAtItsDeadlineWhateverItSends() async throws {
        var options = EngineOptions()
        options.unpairedPhoneConnectionLifetime = .milliseconds(500)
        try await Harness.with([], options: options) { harness in
            _ = try await Self.open(harness)
            let port = try await Self.phonePort(harness)
            let client = try await TestClient.connect(port: port)
            let started = ContinuousClock.now
            // A head that never ends, a line at a time, well inside every idle timeout.
            try await client.send("GET /pair/\(Self.token) HTTP/1.1\r\n\(Self.own(port))")
            while !client.isClosed, ContinuousClock.now - started < .seconds(4) {
                try? await client.send("X-Slow: 1\r\n")
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(client.isClosed)
            #expect(ContinuousClock.now - started < .seconds(2))
            // The deadline is for the connection, not the device.
            #expect(try await Self.pairs(port: port))
        }
    }

    @Test func anAddressNotLetInHoldsOnlyItsFewConnections() async throws {
        try await Harness.with([]) { harness in
            _ = try await Self.open(harness)
            let port = try await Self.phonePort(harness)
            var clients: [TestClient] = []
            for _ in 0...PhoneLink.unpairedConnectionsPerAddress { clients.append(try await TestClient.connect(port: port)) }
            let held = try await Self.allButOneClosed(clients)
            #expect(held.count == PhoneLink.unpairedConnectionsPerAddress)
            for client in clients { await client.close() }
            #expect(try await Self.pairs(port: port))
        }
    }

    @Test func aDeviceLetInHasTheConnectionLimitAndNoMore() async throws {
        try await Harness.with([rule("a", "plain.test", .local(port: 3000))]) { harness in
            _ = try await Self.open(harness, devices: ["127.0.0.1"], token: nil)
            let port = try await Self.phonePort(harness)
            var clients: [TestClient] = []
            for _ in 0...PhoneLink.connectionLimit { clients.append(try await TestClient.connect(port: port)) }
            let held = try await Self.allButOneClosed(clients)
            #expect(held.count == PhoneLink.connectionLimit)
            // Every connection left open holds a slot: each is answered.
            for client in held {
                try await client.send("GET \(PhoneLink.pacPath) HTTP/1.1\r\n\(Self.own(port))\r\n")
                try await client.waitFor("FindProxyForURL")
            }
            #expect(clients.filter(\.isClosed).count == 1)
            for client in clients { await client.close() }
        }
    }

    /// Waits for one of `clients` to be closed and returns the others. Each
    /// accepted connection takes its slot on its own event loop, so which one
    /// comes last to the limit is not fixed by the order they connected in.
    static func allButOneClosed(_ clients: [TestClient], timeout: Duration = .seconds(5)) async throws -> [TestClient] {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if clients.contains(where: \.isClosed) { return clients.filter { !$0.isClosed } }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw TestFailure.timedOut("one of \(clients.count) connections closed")
    }

    @Test func onlyADeviceLetInLeavesProgressAndADisconnectedOneLeavesNoneLater() {
        let access = PhoneAccess()
        access.reset(devices: ["192.168.0.20"], labels: [:], token: nil, lifetime: nil)
        access.note(.pac, from: "192.168.0.99")
        #expect(access.progress(of: "192.168.0.99") == PhoneProgress())
        access.note(.pac, from: "192.168.0.20")
        #expect(access.progress(of: "192.168.0.20").pac)
        access.revoke("192.168.0.20")
        // A handshake in a tunnel opened before the disconnect can end after it.
        access.note(.tlsSucceeded, from: "192.168.0.20")
        #expect(access.progress(of: "192.168.0.20") == PhoneProgress())
    }

    /// A clock a test moves by hand, as a Mac's sleep moves the continuous
    /// clock while no uptime passes.
    final class HandClock: Sendable {
        private let start = ContinuousClock.now
        private let elapsed = Mutex(Duration.zero)
        func now() -> ContinuousClock.Instant { start + elapsed.withLock { $0 } }
        func advance(_ amount: Duration) { elapsed.withLock { $0 += amount } }
    }

    @Test func aPairingCodeExpiresByTheClockThatKeepsCountingInSleep() {
        for byReset in [false, true] {
            let clock = HandClock()
            let access = PhoneAccess(now: { clock.now() })
            if byReset {
                access.reset(devices: [], labels: [:], token: Self.token, lifetime: .seconds(60))
            } else {
                access.setPairing(token: Self.token, lifetime: .seconds(60))
            }
            clock.advance(.seconds(59))
            #expect(access.pairingPending, "\(byReset)")
            clock.advance(.seconds(2))
            #expect(!access.pairingPending, "\(byReset)")
            #expect(access.pair(token: Self.token, from: "192.168.0.20") == .refused, "\(byReset)")
        }
    }

    /// "Keep the real server" and a rule's unmatched paths go where the
    /// request names; from the phone that is never this Mac itself.
    @Test func aPhoneNeverReachesThisMacThroughTheRequestsOwnHost() async throws {
        let secret = try await FakeServer.start(reply: .text("loopback-only service"))
        var options = EngineOptions()
        options.realServerAddresses = addresses(["rebind.acme.test:80": secret.port, "app.acme.test:80": secret.port])
        let rules = [
            rule("a", "127.0.0.1", .passthrough, headers: [HeaderSetting(name: "X-Dev", value: "1")]),
            rule("b", "rebind.acme.test", .passthrough, headers: [HeaderSetting(name: "X-Dev", value: "1")]),
            rule("c", "app.acme.test/api", .local(port: secret.port)),
        ]
        try await Harness.with(rules, options: options) { harness in
            _ = try await Self.open(harness, devices: ["127.0.0.1"], token: nil)
            let port = try await Self.phonePort(harness)
            for request in ["GET http://rebind.acme.test/ HTTP/1.1\r\nHost: rebind.acme.test\r\n",
                            "GET http://app.acme.test/other HTTP/1.1\r\nHost: app.acme.test\r\n"] {
                let answer = try await Self.exchange(port: port, request + "Connection: close\r\n\r\n")
                #expect(answer.hasPrefix("HTTP/1.1 403"), "\(request)")
            }
            let tunnel = try await TestClient.connect(port: port)
            try await tunnel.send("CONNECT rebind.acme.test:80 HTTP/1.1\r\nHost: rebind.acme.test:80\r\n\r\n")
            try await tunnel.waitFor("200 Connection Established\r\n\r\n")
            tunnel.clear()
            try await tunnel.send("GET / HTTP/1.1\r\nHost: rebind.acme.test\r\nConnection: close\r\n\r\n")
            try await tunnel.waitClosed()
            #expect(tunnel.text.hasPrefix("HTTP/1.1 403"))
            #expect(secret.requests.isEmpty)

            // A rule that sends to this Mac on purpose still does.
            let forwarded = try await Self.exchange(port: port, "GET http://app.acme.test/api HTTP/1.1\r\nHost: app.acme.test\r\nConnection: close\r\n\r\n")
            #expect(forwarded.contains("hello from loopback-only service"))
            // The Mac's own browsers keep reaching it through the same rule.
            let mac = try await harness.client()
            try await mac.send("GET http://rebind.acme.test/ HTTP/1.1\r\nHost: rebind.acme.test\r\nConnection: close\r\n\r\n")
            #expect(try await mac.waitFor("hello from loopback-only service").hasPrefix("HTTP/1.1 200"))
            #expect(secret.requests.count == 2)
        }
        // An address in the URL, connected to as written: no resolver in between.
        // A name the system resolver turns into loopback.
        let byName = rule("d", "localhost", .passthrough, headers: [HeaderSetting(name: "X-Dev", value: "1")])
        try await Harness.with([rules[0], byName]) { harness in
            _ = try await Self.open(harness, devices: ["127.0.0.1"], token: nil)
            let port = try await Self.phonePort(harness)
            for host in ["127.0.0.1", "localhost"] {
                let answer = try await Self.exchange(port: port, "GET http://\(host):\(secret.port)/admin HTTP/1.1\r\nHost: \(host):\(secret.port)\r\nConnection: close\r\n\r\n")
                #expect(answer.hasPrefix("HTTP/1.1 403"), "\(host)")
            }
        }
        #expect(secret.requests.count == 2)
        await secret.stop()
    }

    /// Bound with SO_REUSEADDR, the listener would take a socket on every
    /// address's connections to this one.
    @Test func aPortAnotherSocketHoldsOnEveryAddressIsReportedNotTaken() async throws {
        let other = try await FakeServer.start(on: .only("0.0.0.0"), reply: .text("other"))
        try await Harness.with([]) { harness in
            let answer = try await Self.open(harness, port: other.port)
            #expect(answer.hasPrefix("HTTP/1.1 409"))
            #expect(answer.contains("portInUse"))
            #expect(try await Self.state(harness).open == false)
        }
        await other.stop()
    }

    @Test func theSharesAreCountedApart() {
        let slots = PhoneSlots()
        let first = (0..<PhoneLink.unpairedConnectionsPerAddress).compactMap { _ in slots.enter(device: "192.168.1.50", allowed: false) }
        #expect(first.count == PhoneLink.unpairedConnectionsPerAddress)
        #expect(slots.enter(device: "192.168.1.50", allowed: false) == nil)
        // Addresses not let in fill their own share and no more.
        var others: [PhoneSlots.Slot] = []
        for index in 0..<(PhoneLink.unpairedConnectionLimit * 2) {
            if let slot = slots.enter(device: "192.168.2.\(index)", allowed: false) { others.append(slot) }
        }
        #expect(first.count + others.count == PhoneLink.unpairedConnectionLimit)
        // The paired share is whole while theirs is full, and has its limit.
        let paired = (0..<(PhoneLink.connectionLimit + 1)).compactMap { _ in slots.enter(device: "192.168.1.30", allowed: true) }
        #expect(paired.count == PhoneLink.connectionLimit)
        // Leaving gives the slot back to the same address.
        slots.leave(first[0])
        #expect(slots.enter(device: "192.168.1.50", allowed: false) == .notAllowed("192.168.1.50"))
        slots.leave(paired[0])
        #expect(slots.enter(device: "192.168.1.31", allowed: true) == .allowed)
    }

    @Test(arguments: ["127.0.0.1", "127.8.9.10", "0.0.0.0", "0.1.2.3", "169.254.10.1", "::1", "::", "::ffff:127.0.0.1",
                      "::ffff:192.168.1.20", "64:ff9b::7f00:1", "fe80::1", "febf::1", "192.168.1.20", "2001:db8::20"])
    func addressesOnThisMacAreHeld(text: String) throws {
        let own = [[192, 168, 1, 20], [0x20, 0x01, 0x0d, 0xb8] + Array(repeating: 0, count: 11) + [0x20]] as [[UInt8]]
        #expect(ThisMac.holds(try SocketAddress(ipAddress: text, port: 80), own: own))
    }

    @Test(arguments: ["203.0.113.5", "192.168.1.21", "169.253.1.1", "128.0.0.1", "::ffff:203.0.113.5", "2001:db8::21", "fec0::1"])
    func otherAddressesAreNot(text: String) throws {
        let own = [[192, 168, 1, 20], [0x20, 0x01, 0x0d, 0xb8] + Array(repeating: 0, count: 11) + [0x20]] as [[UInt8]]
        #expect(!ThisMac.holds(try SocketAddress(ipAddress: text, port: 80), own: own))
    }

    @Test func tokensAreComparedWholeAndByLength() {
        #expect(constantTimeEqual(Array("abcd".utf8), Array("abcd".utf8)))
        #expect(!constantTimeEqual(Array("abcd".utf8), Array("abce".utf8)))
        #expect(!constantTimeEqual(Array("abcd".utf8), Array("abc".utf8)))
        #expect(!constantTimeEqual(Array("".utf8), Array("a".utf8)))
    }
}

private func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
    guard !needle.isEmpty, needle.count <= haystack.count else { return false }
    for start in 0...(haystack.count - needle.count) where haystack[start..<(start + needle.count)].elementsEqual(needle) { return true }
    return false
}

/// The answer's raw bytes, for a binary body; the engine closes after it.
private func rawExchange(port: Int, _ request: String) async throws -> [UInt8] {
    let sink = ByteSink()
    let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .channelInitializer { channel in
            channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(sink) }
        }
        .connect(host: "127.0.0.1", port: port).get()
    try await channel.writeAndFlush(channel.allocator.buffer(string: request)).get()
    let deadline = ContinuousClock.now + .seconds(5)
    while !sink.state.withLock({ $0.closed }), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    return sink.state.withLock { $0.bytes }
}

private final class ByteSink: ChannelInboundHandler, Sendable {
    typealias InboundIn = ByteBuffer
    let state = Mutex<(bytes: [UInt8], closed: Bool)>(([], false))
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let buffer = unwrapInboundIn(data)
        state.withLock { $0.bytes.append(contentsOf: buffer.readableBytesView) }
    }
    func channelInactive(context: ChannelHandlerContext) {
        state.withLock { $0.closed = true }
    }
}

private func indexAfterHead(_ bytes: [UInt8]) -> Int? {
    let separator: [UInt8] = [13, 10, 13, 10]
    guard bytes.count >= 4 else { return nil }
    for start in 0...(bytes.count - 4) where Array(bytes[start..<(start + 4)]) == separator { return start + 4 }
    return nil
}
