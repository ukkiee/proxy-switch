import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// A passthrough rule that answers directly or holds its request back,
/// through a running engine with a fake server in the real one's place.
@Suite struct PassthroughAnswerEngineTests {
    let json = #"{"error":"maintenance"}"#

    func kept(delay: Int? = nil, status: Int? = nil, body: String? = nil, cors: Bool = false) -> Rule {
        var one = rule("keep", "real.test/api", .passthrough)
        one.delayMilliseconds = delay
        one.forcedStatus = status
        one.forcedBody = body
        one.cors = cors
        return one
    }

    func options(_ real: FakeServer) -> EngineOptions {
        var options = EngineOptions()
        options.realServerAddresses = addresses(["real.test:80": real.port, "real.test:443": real.port])
        return options
    }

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

    @Test func aForcedStatusNeverConnectsToTheRealServer() async throws {
        let real = try await FakeServer.start(reply: .text("real"))
        try await Harness.with([kept(status: 503, body: json)], options: options(real)) { harness in
            let client = try await harness.client()
            try await client.send("POST http://real.test/api HTTP/1.1\r\nHost: real.test\r\nContent-Length: 5\r\n\r\nhello")
            let text = try await client.waitFor(json)
            #expect(head(text).first == "HTTP/1.1 503 Service Unavailable")
            #expect(values("Content-Type", in: head(text)) == ["application/json"])
            #expect(values("Cache-Control", in: head(text)) == ["no-store"])
            client.clear()
            // The forced status alone routes the host, so a CONNECT to it is taken.
            let secure = try await harness.tlsClient(host: "real.test")
            try await secure.send("GET /api HTTP/1.1\r\nHost: real.test\r\n\r\n")
            #expect(head(try await secure.waitFor(json)).first == "HTTP/1.1 503 Service Unavailable")
            let records = try await harness.requests(count: 2)
            #expect(records.map(\.kind) == [.forcedBody, .forcedBody])
            #expect(records.allSatisfy { $0.target == nil && $0.failure == nil && $0.rule?.id == "keep" })
            await client.close()
            await secure.close()
        }
        #expect(real.connections == 0)
        await real.stop()
    }

    @Test func aDelayWaitsBeforeConnectingAndTheRequestGoesAsSent() async throws {
        let real = try await FakeServer.start(reply: .text("real"))
        try await Harness.with([kept(delay: 700)], options: options(real)) { harness in
            let client = try await harness.client()
            let asked = ContinuousClock.now
            try await client.send("GET http://real.test/api/x?q=1 HTTP/1.1\r\nHost: real.test\r\nOrigin: http://app.test\r\n"
                + "Referer: http://app.test/page\r\n\r\n")
            try await Task.sleep(for: .milliseconds(300))
            #expect(real.connections == 0)
            _ = try await client.waitFor("hello from real")
            #expect(ContinuousClock.now - asked >= .milliseconds(700))
            let sent = try #require(real.requests.first)
            #expect(sent.requestLine == "GET /api/x?q=1 HTTP/1.1")
            #expect(sent.header("Host") == "real.test")
            #expect(sent.header("Origin") == "http://app.test")
            #expect(sent.header("Referer") == "http://app.test/page")
            let record = try #require(try await harness.requests(count: 1).first)
            #expect(record.kind == .passthrough && record.status == 200 && record.durationMilliseconds >= 700)
            await client.close()
        }
        await real.stop()
    }

    // The CORS origins are another server rule's: the rule hosts and localhost.
    @Test(arguments: ["http://app.test", "http://localhost:5173"])
    func corsAnswersThePreflightAtOnceAndLetsThePageReadTheDirectAnswer(_ origin: String) async throws {
        let real = try await FakeServer.start(reply: .text("real"))
        let page = rule("page", "app.test", .local(port: 1))
        try await Harness.with([page, kept(delay: 2000, status: 503, cors: true)], options: options(real)) { harness in
            let client = try await harness.client()
            let asked = ContinuousClock.now
            try await client.send("OPTIONS http://real.test/api HTTP/1.1\r\nHost: real.test\r\nOrigin: \(origin)\r\n"
                + "Access-Control-Request-Method: PUT\r\n\r\n")
            let preflight = head(try await client.waitFor("\r\n\r\n"))
            #expect(preflight.first == "HTTP/1.1 204 No Content")
            #expect(values("Access-Control-Allow-Origin", in: preflight) == [origin])
            #expect(values("Access-Control-Allow-Methods", in: preflight) == ["PUT"])
            #expect(ContinuousClock.now - asked < .milliseconds(1500))
            client.clear()
            try await client.send("PUT http://real.test/api HTTP/1.1\r\nHost: real.test\r\nOrigin: \(origin)\r\nContent-Length: 0\r\n\r\n")
            let lines = head(try await client.waitFor("\r\n\r\n"))
            #expect(lines.first == "HTTP/1.1 503 Service Unavailable")
            #expect(values("Access-Control-Allow-Origin", in: lines) == [origin])
            #expect(values("Access-Control-Allow-Credentials", in: lines) == ["true"])
            #expect(try await harness.requests(count: 2).map(\.kind) == [.preflight, .forced])
            client.clear()
            try await client.send("GET http://real.test/api HTTP/1.1\r\nHost: real.test\r\nOrigin: http://elsewhere.test\r\n\r\n")
            #expect(values("Access-Control-Allow-Origin", in: head(try await client.waitFor("\r\n\r\n"))).isEmpty)
            await client.close()
        }
        #expect(real.connections == 0)
        await real.stop()
    }

    @Test func withoutCORSThePreflightGetsTheForcedStatus() async throws {
        let real = try await FakeServer.start(reply: .text("real"))
        let page = rule("page", "app.test", .local(port: 1))
        try await Harness.with([page, kept(status: 503)], options: options(real)) { harness in
            let client = try await harness.client()
            try await client.send("OPTIONS http://real.test/api HTTP/1.1\r\nHost: real.test\r\nOrigin: http://app.test\r\n"
                + "Access-Control-Request-Method: PUT\r\n\r\n")
            let lines = head(try await client.waitFor("\r\n\r\n"))
            #expect(lines.first == "HTTP/1.1 503 Service Unavailable")
            #expect(values("Access-Control-Allow-Origin", in: lines).isEmpty)
            #expect(try await harness.requests(count: 1).map(\.kind) == [.forced])
            await client.close()
        }
        #expect(real.connections == 0)
        await real.stop()
    }
}
