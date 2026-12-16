import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// A rule's delay and forced status through a running engine. A forced
/// answer never reaches the target and has no body (RFC 9110 8.6 for the
/// 204's framing); a delay waits before the target is asked.
@Suite struct DelayStatusEngineTests {
    func apiRule(port: Int, delay: Int? = nil, status: Int? = nil, cors: Bool = false) -> Rule {
        var api = rule("api", "api.test", .local(port: port))
        api.delayMilliseconds = delay
        api.forcedStatus = status
        api.cors = cors
        return api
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

    @Test func aForcedStatusIsAnsweredByTheEngineAndTheTargetIsNeverAsked() async throws {
        let target = try await FakeServer.start(reply: .text("api"))
        try await Harness.with([apiRule(port: target.port, status: 503)]) { harness in
            let client = try await harness.client()
            for _ in 0..<2 {
                try await client.send("GET http://api.test/v1/items HTTP/1.1\r\nHost: api.test\r\n\r\n")
                let lines = head(try await client.waitFor("\r\n\r\n"))
                #expect(lines.first == "HTTP/1.1 503 Service Unavailable")
                #expect(values("Content-Length", in: lines) == ["0"])
                #expect(values("Cache-Control", in: lines) == ["no-store"])
                #expect(values("Transfer-Encoding", in: lines).isEmpty)
                // The same connection carries the next request.
                client.clear()
            }
            #expect(target.requests.isEmpty)
            let records = try await harness.requests(count: 2)
            #expect(records.map(\.kind) == [.forced, .forced])
            #expect(records.map(\.status) == [503, 503])
            #expect(records.allSatisfy { $0.target == nil && $0.failure == nil && $0.rule?.id == "api" })
            await client.close()
        }
        await target.stop()
    }

    @Test func aForced204HasNoFraming() async throws {
        let target = try await FakeServer.start(reply: .text("api"))
        try await Harness.with([apiRule(port: target.port, status: 204)]) { harness in
            let client = try await harness.client()
            try await client.send("POST http://api.test/v1 HTTP/1.1\r\nHost: api.test\r\nContent-Length: 5\r\n\r\nhello")
            let lines = head(try await client.waitFor("\r\n\r\n"))
            #expect(lines.first == "HTTP/1.1 204 No Content")
            #expect(values("Content-Length", in: lines).isEmpty)
            #expect(values("Transfer-Encoding", in: lines).isEmpty)
            client.clear()
            try await client.send("GET http://api.test/v2 HTTP/1.1\r\nHost: api.test\r\n\r\n")
            #expect(head(try await client.waitFor("\r\n\r\n")).first == "HTTP/1.1 204 No Content")
            #expect(target.requests.isEmpty)
            await client.close()
        }
        await target.stop()
    }

    @Test func aCORSRulesPreflightIsAnsweredAtOnceAndItsForcedAnswerIsReadable() async throws {
        let target = try await FakeServer.start(reply: .text("api"))
        let page = rule("page", "app.test", .local(port: 1))
        try await Harness.with([page, apiRule(port: target.port, delay: 2000, status: 503, cors: true)]) { harness in
            let client = try await harness.client()
            let asked = ContinuousClock.now
            try await client.send("OPTIONS http://api.test/v1 HTTP/1.1\r\nHost: api.test\r\nOrigin: http://app.test\r\n"
                + "Access-Control-Request-Method: PUT\r\n\r\n")
            #expect(head(try await client.waitFor("\r\n\r\n")).first == "HTTP/1.1 204 No Content")
            #expect(ContinuousClock.now - asked < .milliseconds(1500))
            client.clear()
            try await client.send("GET http://api.test/v1 HTTP/1.1\r\nHost: api.test\r\nOrigin: http://app.test\r\n\r\n")
            let lines = head(try await client.waitFor("\r\n\r\n"))
            #expect(lines.first == "HTTP/1.1 503 Service Unavailable")
            #expect(values("Access-Control-Allow-Origin", in: lines) == ["http://app.test"])
            #expect(values("Access-Control-Allow-Credentials", in: lines) == ["true"])
            #expect(try await harness.requests(count: 2).map(\.kind) == [.preflight, .forced])
            #expect(target.requests.isEmpty)
            await client.close()
        }
        await target.stop()
    }

    @Test func aDelayWaitsBeforeTheTargetAndTheBodyArrivesWhole() async throws {
        let target = try await FakeServer.start(reply: .echoBody(delay: .zero))
        try await Harness.with([apiRule(port: target.port, delay: 400)]) { harness in
            let client = try await harness.client()
            let asked = ContinuousClock.now
            try await client.send("POST http://api.test/v1 HTTP/1.1\r\nHost: api.test\r\nContent-Length: 11\r\n\r\nhello world")
            _ = try await client.waitFor("body=hello world")
            #expect(ContinuousClock.now - asked >= .milliseconds(400))
            #expect(target.requests.map(\.requestLine) == ["POST /v1 HTTP/1.1"])
            let record = try #require(try await harness.requests(count: 1).first)
            #expect(record.kind == .forward && record.status == 200 && record.durationMilliseconds >= 400)
            await client.close()
        }
        await target.stop()
    }

    @Test func aDelayedForcedAnswerWaitsToo() async throws {
        let target = try await FakeServer.start(reply: .text("api"))
        try await Harness.with([apiRule(port: target.port, delay: 400, status: 404)]) { harness in
            let client = try await harness.client()
            let asked = ContinuousClock.now
            try await client.send("GET http://api.test/v1 HTTP/1.1\r\nHost: api.test\r\n\r\n")
            #expect(head(try await client.waitFor("\r\n\r\n")).first == "HTTP/1.1 404 Not Found")
            #expect(ContinuousClock.now - asked >= .milliseconds(400))
            #expect(target.requests.isEmpty)
            await client.close()
        }
        await target.stop()
    }

    @Test(arguments: [nil, 503] as [Int?])
    func aClientThatLeavesDuringTheDelayIsLoggedAndTheTargetNeverAsked(_ status: Int?) async throws {
        let target = try await FakeServer.start(reply: .text("api"))
        try await Harness.with([apiRule(port: target.port, delay: 600, status: status)]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://api.test/v1 HTTP/1.1\r\nHost: api.test\r\n\r\n")
            try await Task.sleep(for: .milliseconds(150))
            await client.close()
            try await Task.sleep(for: .milliseconds(900))
            #expect(target.requests.isEmpty)
            let records = try await harness.requests(count: 1)
            #expect(records.map(\.kind) == [status == nil ? .forward : .forced])
            #expect(records.first?.failure == RequestFailure.clientClosed.rawValue)
            #expect(records.first?.status == nil)
        }
        await target.stop()
    }
}
