import Foundation
import NIOCore
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// Location and Set-Cookie through a running engine. Expected values come
/// from the design's table (only the target's own origin goes back to the
/// site, and only when it routes back to the same rule) and RFC 6265bis-21
/// 5.7 for the cookies a browser would drop.
@Suite struct AddressFixEngineTests {
    func head(_ text: String) -> [String] {
        let end = text.range(of: "\r\n\r\n")?.lowerBound ?? text.endIndex
        return text[..<end].components(separatedBy: "\r\n")
    }

    func values(_ name: String, in lines: [String]) -> [String] {
        lines.compactMap { line in
            guard let colon = line.firstIndex(of: ":"), line[..<colon].lowercased() == name.lowercased() else { return nil }
            return line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
    }

    /// The response head for one request to app.test through the engine, the
    /// target answering with `lines` ("{port}" is its own port). `rules` get that port.
    func answer(_ lines: [String], rules: (Int) -> [Rule], path: String = "/start", secure: Bool = true) async throws -> (head: [String], requests: [ReceivedRequest], port: Int) {
        let target = try await FakeServer.start(reply: .headersNamingPort(lines, body: "ok"))
        var out: [String] = []
        try await Harness.with(rules(target.port)) { harness in
            let client: TestClient
            if secure {
                client = try await harness.tlsClient(host: "app.test")
                try await client.send("GET \(path) HTTP/1.1\r\nHost: app.test\r\n\r\n")
            } else {
                client = try await harness.client()
                try await client.send("GET http://app.test\(path) HTTP/1.1\r\nHost: app.test\r\n\r\n")
            }
            out = head(try await client.waitFor("\r\n\r\nok"))
            await client.close()
        }
        let requests = target.requests
        await target.stop()
        return (out, requests, target.port)
    }

    func app(_ port: Int) -> [Rule] { [rule("app", "app.test", .local(port: port))] }

    @Test func absoluteLocationsNamingTheTargetComeBackToTheSite() async throws {
        for host in ["localhost", "127.0.0.1", "[::1]"] {
            let (lines, _, _) = try await answer(["Location: http://\(host):{port}/login?next=%2F"], rules: app)
            #expect(values("Location", in: lines) == ["https://app.test/login?next=%2F"], "\(host)")
        }
    }

    @Test func relativeAndOtherSiteLocationsStay() async throws {
        for sent in ["login", "/login", "https://idp.example.com/authorize?redirect_uri=http://localhost:3000/cb"] {
            let (lines, _, _) = try await answer(["Location: " + sent], rules: app)
            #expect(values("Location", in: lines) == [sent])
        }
    }

    @Test func aStrippedPrefixIsPutBackOnTheLocation() async throws {
        let admin = { (port: Int) in [Rule(id: "admin", match: .pattern("app.test/admin", stripPath: true), target: .local(port: port))] }
        let (relative, requests, _) = try await answer(["Location: /login"], rules: admin, path: "/admin/users")
        #expect(requests.map(\.target) == ["/users"])
        #expect(values("Location", in: relative) == ["/admin/login"])
        let (absolute, _, _) = try await answer(["Location: http://localhost:{port}/login"], rules: admin, path: "/admin/users")
        #expect(values("Location", in: absolute) == ["https://app.test/admin/login"])
    }

    @Test func aLocationThatWouldLeaveTheRuleStays() async throws {
        let part = { (port: Int) in [rule("part", "app.test/app", .local(port: port))] }
        let (lines, _, port) = try await answer(["Location: http://localhost:{port}/login"], rules: part, path: "/app/home")
        #expect(values("Location", in: lines) == ["http://localhost:\(port)/login"])
    }

    @Test func eachSetCookieLineIsFixedOnItsOwnOverHttps() async throws {
        let (lines, _, _) = try await answer([
            "Set-Cookie: a=1; Domain=localhost; Path=/",
            "Set-Cookie: b=2; SameSite=None",
            "Set-Cookie: __Host-c=3; Domain=app.test; Path=/; Secure",
            "Set-Cookie: d=4; Expires=Wed, 21 Oct 2026 07:28:00 GMT; HttpOnly",
            "Set-Cookie: e=5; Domain=app.test",
        ], rules: app)
        #expect(values("Set-Cookie", in: lines) == [
            "a=1; Path=/", "b=2; SameSite=None; Secure", "__Host-c=3; Path=/; Secure",
            "d=4; Expires=Wed, 21 Oct 2026 07:28:00 GMT; HttpOnly", "e=5; Domain=app.test",
        ])
    }

    @Test func overHttpSecureIsNotAdded() async throws {
        let (lines, _, _) = try await answer([
            "Set-Cookie: a=1; Domain=localhost", "Set-Cookie: b=2; SameSite=None", "Location: http://localhost:{port}/next",
        ], rules: app, secure: false)
        #expect(values("Set-Cookie", in: lines) == ["a=1", "b=2; SameSite=None"])
        #expect(values("Location", in: lines) == ["http://app.test/next"])
    }

    @Test func aRuleThatKeepsAddressesPassesBothAsSent() async throws {
        let kept = { (port: Int) -> [Rule] in
            var one = rule("app", "app.test", .local(port: port))
            one.keepResponseAddresses = true
            return [one]
        }
        let (lines, _, port) = try await answer(["Location: http://localhost:{port}/login", "Set-Cookie: a=1; Domain=localhost; SameSite=None"], rules: kept)
        #expect(values("Location", in: lines) == ["http://localhost:\(port)/login"])
        #expect(values("Set-Cookie", in: lines) == ["a=1; Domain=localhost; SameSite=None"])
    }

    // The real server's answer reaches the browser untouched, whether a
    // passthrough rule sent it there or no rule matched.
    @Test func theRealServersAnswerIsNotTouched() async throws {
        let sent = ["Location: http://localhost:3000/login", "Set-Cookie: a=1; Domain=localhost; SameSite=None"]
        let real = try await FakeServer.start(reply: .headers(sent, body: "ok"))
        var options = EngineOptions()
        options.realServerAddresses = addresses(["app.test:80": real.port])
        // The forward rule makes app.test a routed host; /keep is the passthrough
        // exception and /other matches no rule.
        let rules = [rule("keep", "app.test/keep", .passthrough), rule("admin", "app.test/admin", .local(port: 1))]
        try await Harness.with(rules, options: options) { harness in
            for path in ["/keep", "/other"] {
                let client = try await harness.client()
                try await client.send("GET http://app.test\(path) HTTP/1.1\r\nHost: app.test\r\n\r\n")
                let lines = head(try await client.waitFor("\r\n\r\nok"))
                #expect(values("Location", in: lines) == ["http://localhost:3000/login"], "\(path)")
                #expect(values("Set-Cookie", in: lines) == ["a=1; Domain=localhost; SameSite=None"], "\(path)")
                await client.close()
            }
            #expect(try await harness.requests(count: 2).map(\.kind) == [.passthrough, .noMatch])
        }
        await real.stop()
    }
}
