import Foundation
import NIOCore
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// Whether the target got the rule's request body, as the record says it.
@Suite struct RequestDeliveryTests {
    func queryRule(_ target: RuleTarget) -> Rule {
        var api = rule("q", "api.test", target)
        api.replaceRequestBody = RequestBodySetting(text: "made")
        return api
    }

    /// The same request to the same https server, its certificate trusted or
    /// not. Refused in the handshake, the body stayed in the engine.
    @Test(arguments: [true, false])
    func aBodyCountsAsReplacedOnlyOnceTheTLSTargetGotIt(_ trusted: Bool) async throws {
        let serverCA = try TestCA.make(), strangerCA = try TestCA.make()
        let target = try await FakeServer.start(tls: try serverCA.serverContext(for: "real.test"), reply: .echoBody(delay: .zero))
        var options = EngineOptions()
        options.realServerAddresses = addresses(["real.test:443": target.port])
        options.upstreamTrustRoots = .certificates([(trusted ? serverCA : strangerCA).root])
        try await Harness.with([queryRule(.remote("https://real.test"))], options: options) { harness in
            let client = try await harness.client()
            try await client.send("QUERY http://api.test/a HTTP/1.1\r\nHost: api.test\r\nContent-Length: 5\r\n\r\nhello")
            try await client.waitFor(trusted ? "body=made" : "</html>")
            #expect(target.requests.count == (trusted ? 1 : 0))
            let record = try #require(try await harness.requests(count: 1).last)
            #expect(record.failure == (trusted ? nil : "tlsFailed"))
            #expect(record.requestBodyReplaced == (trusted ? true : nil))
            await client.close()
        }
        await target.stop()
    }

    /// The target took the connection and never finished TLS.
    @Test func aBodyHeldForAnUnfinishedHandshakeWasNotReplaced() async throws {
        let stagingCA = try TestCA.make()
        let server = try await StallingTLSServer.start(tls: try stagingCA.serverContext(for: "stall.test"))
        var options = EngineOptions()
        options.tlsHandshakeTimeout = .milliseconds(300)
        options.realServerAddresses = addresses(["stall.test:443": server.port])
        options.upstreamTrustRoots = .certificates([stagingCA.root])
        try await Harness.with([queryRule(.remote("https://stall.test"))], options: options) { harness in
            let client = try await harness.client()
            try await client.send("QUERY http://api.test/a HTTP/1.1\r\nHost: api.test\r\nContent-Length: 5\r\n\r\nhello")
            try await client.waitFor("</html>")
            let record = try #require(try await harness.requests(count: 1).last)
            #expect(record.failure == "tlsTimeout")
            #expect(record.requestBodyReplaced == nil)
            await client.close()
        }
        await server.stop()
    }

    /// The target got the whole request and gave no answer: it has the body.
    @Test func aBodyTheTargetNeverAnsweredWasStillReplaced() async throws {
        let target = try await FakeServer.start(reply: .silent)
        var options = EngineOptions()
        options.responseHeadTimeout = .milliseconds(300)
        try await Harness.with([queryRule(.local(port: target.port))], options: options) { harness in
            let client = try await harness.client()
            try await client.send("QUERY http://api.test/a HTTP/1.1\r\nHost: api.test\r\nContent-Length: 5\r\n\r\nhello")
            try await client.waitFor("</html>")
            let record = try #require(try await harness.requests(count: 1).last)
            #expect(record.failure == "noResponse")
            #expect(record.requestBodyReplaced == true)
            await client.close()
        }
        await target.stop()
    }
}

/// Who answers a client that holds its body back for "100 Continue": the
/// target when the expectation reaches it, else the engine, once.
@Suite struct ExpectContinueTests {
    static let waiting = "POST http://api.test/a HTTP/1.1\r\nHost: api.test\r\nExpect: 100-continue\r\nContent-Length: 5\r\n\r\n"
    static let interim = "HTTP/1.1 100 Continue\r\n\r\n"

    func times(_ text: String) -> Int { text.components(separatedBy: "100 Continue").count - 1 }

    func dropping(_ names: [String], port: Int) -> Rule {
        var api = rule("api", "api.test", .local(port: port))
        api.dropHeaders = names
        return api
    }

    @Test(arguments: [true, false])
    func theClientIsToldToSendOnce(_ dropped: Bool) async throws {
        let target = try await FakeServer.start(reply: .expectContinue)
        try await Harness.with([dropping(dropped ? ["expect"] : ["X-Other"], port: target.port)]) { harness in
            let client = try await harness.client()
            try await client.send(Self.waiting)
            try await client.waitFor(Self.interim)
            try await client.send("hello")
            let text = try await client.waitFor("body=hello")
            #expect(times(text) == 1)
            #expect(target.requests.first?.hasHeader("Expect") == !dropped)
            await client.close()
        }
        await target.stop()
    }

    /// A target may send its 100 unasked; the engine has given one already.
    @Test func aTargetsOwnContinueIsNotASecondOne() async throws {
        let target = try await FakeServer.start(reply: .raw(Self.interim + "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nmade"))
        try await Harness.with([dropping(["Expect"], port: target.port)]) { harness in
            let client = try await harness.client()
            // The fake answers whole at the head, so the body is never asked for.
            try await client.send(Self.waiting)
            #expect(times(try await client.waitFor("made")) == 1)
            await client.close()
        }
        await target.stop()
    }

    /// HTTP/1.0 has no interim answers (RFC 9110 15.2).
    @Test func anHTTP10ClientGetsNoContinue() async throws {
        let target = try await FakeServer.start(reply: .expectContinue)
        try await Harness.with([dropping(["Expect"], port: target.port)]) { harness in
            let client = try await harness.client()
            try await client.send(Self.waiting.replacingOccurrences(of: "HTTP/1.1", with: "HTTP/1.0") + "hello")
            #expect(times(try await client.waitFor("body=hello")) == 0)
            await client.close()
        }
        await target.stop()
    }

    /// A forced answer never asks the target and comes once the request is
    /// whole, so the engine is the one that says to send it.
    @Test func aForcedAnswerTellsTheClientToSendToo() async throws {
        var api = rule("api", "api.test", .local(port: 1))
        api.forcedStatus = 503
        try await Harness.with([api]) { harness in
            let client = try await harness.client()
            try await client.send(Self.waiting)
            try await client.waitFor(Self.interim)
            try await client.send("hello")
            #expect(times(try await client.waitFor("HTTP/1.1 503")) == 1)
            await client.close()
        }
    }
}
