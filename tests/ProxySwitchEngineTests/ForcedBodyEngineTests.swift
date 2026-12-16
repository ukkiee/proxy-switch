import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// A forced answer with the rule's set body, through a running engine. The
/// target is never asked; a HEAD gets the same head and no body.
@Suite struct ForcedBodyEngineTests {
    let json = #"{"error":"maintenance","retry":30}"#

    func apiRule(port: Int, id: String = "api", host: String = "api.test", status: Int = 503, body: String?, cors: Bool = false,
                 cacheOff: Bool = false, delay: Int? = nil, headers: [ResponseHeader] = []) -> Rule {
        var api = rule(id, host, .local(port: port))
        api.forcedStatus = status
        api.forcedBody = body
        api.cors = cors
        api.cacheOff = cacheOff
        api.delayMilliseconds = delay
        api.responseHeaders = headers
        return api
    }

    func head(_ text: String) -> [String] {
        let end = text.range(of: "\r\n\r\n")?.lowerBound ?? text.endIndex
        return text[..<end].components(separatedBy: "\r\n")
    }

    func body(_ text: String) -> String {
        text.range(of: "\r\n\r\n").map { String(text[$0.upperBound...]) } ?? ""
    }

    func values(_ name: String, in lines: [String]) -> [String] {
        lines.compactMap { line in
            guard let colon = line.firstIndex(of: ":"), line[..<colon].lowercased() == name.lowercased() else { return nil }
            return line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
    }

    @Test func theBodyGoesOutWithItsTypeAndLengthAndTheConnectionCarriesOn() async throws {
        let target = try await FakeServer.start(reply: .text("api"))
        let korean = "점검 중이에요"
        try await Harness.with([apiRule(port: target.port, body: json), apiRule(port: target.port, id: "ko", host: "ko.test", status: 404, body: korean)]) { harness in
            let client = try await harness.client()
            for _ in 0..<2 {
                try await client.send("GET http://api.test/v1 HTTP/1.1\r\nHost: api.test\r\n\r\n")
                let text = try await client.waitFor(json)
                let lines = head(text)
                #expect(lines.first == "HTTP/1.1 503 Service Unavailable")
                #expect(values("Content-Type", in: lines) == ["application/json"])
                #expect(values("Content-Length", in: lines) == [String(json.utf8.count)])
                #expect(values("Cache-Control", in: lines) == ["no-store"])
                #expect(values("Transfer-Encoding", in: lines).isEmpty)
                #expect(body(text) == json)
                client.clear()
            }
            try await client.send("GET http://ko.test/ HTTP/1.1\r\nHost: ko.test\r\n\r\n")
            let text = try await client.waitFor(korean)
            #expect(values("Content-Type", in: head(text)) == ["text/plain; charset=utf-8"])
            #expect(values("Content-Length", in: head(text)) == [String(korean.utf8.count)])
            #expect(body(text) == korean)
            #expect(target.requests.isEmpty)
            let records = try await harness.requests(count: 3)
            #expect(records.map(\.kind) == [.forcedBody, .forcedBody, .forcedBody])
            #expect(records.map(\.status) == [503, 503, 404])
            #expect(records.allSatisfy { $0.target == nil && $0.failure == nil })
            await client.close()
        }
        await target.stop()
    }

    @Test func aHEADGetsTheSameHeadAndNoBody() async throws {
        let target = try await FakeServer.start(reply: .text("api"))
        try await Harness.with([apiRule(port: target.port, body: json)]) { harness in
            let client = try await harness.client()
            try await client.send("HEAD http://api.test/v1 HTTP/1.1\r\nHost: api.test\r\n\r\n")
            let lines = head(try await client.waitFor("\r\n\r\n"))
            #expect(lines.first == "HTTP/1.1 503 Service Unavailable")
            #expect(values("Content-Length", in: lines) == [String(json.utf8.count)])
            #expect(values("Content-Type", in: lines) == ["application/json"])
            try await Task.sleep(for: .milliseconds(100))
            #expect(body(client.text).isEmpty)
            client.clear()
            // Had body bytes gone out after the HEAD's head, they would read as this answer's start.
            try await client.send("GET http://api.test/v1 HTTP/1.1\r\nHost: api.test\r\n\r\n")
            let text = try await client.waitFor(json)
            #expect(text.hasPrefix("HTTP/1.1 503 Service Unavailable\r\n"))
            #expect(body(text) == json)
            #expect(target.requests.isEmpty)
            await client.close()
        }
        await target.stop()
    }

    @Test func aPreflightIsStillAnsweredAtOnceAndTheBodiedAnswerTakesTheRulesOptions() async throws {
        let target = try await FakeServer.start(reply: .text("api"))
        let page = rule("page", "app.test", .local(port: 1))
        let api = apiRule(port: target.port, status: 200, body: "<p>hi</p>", cors: true, cacheOff: true, delay: 300,
                          headers: [ResponseHeader(name: "Content-Type", value: "text/html; charset=utf-8")])
        try await Harness.with([page, api]) { harness in
            let client = try await harness.client()
            let asked = ContinuousClock.now
            try await client.send("OPTIONS http://api.test/v1 HTTP/1.1\r\nHost: api.test\r\nOrigin: http://app.test\r\n"
                + "Access-Control-Request-Method: POST\r\n\r\n")
            let preflight = head(try await client.waitFor("\r\n\r\n"))
            #expect(preflight.first == "HTTP/1.1 204 No Content")
            #expect(values("Content-Length", in: preflight).isEmpty)
            #expect(ContinuousClock.now - asked < .milliseconds(250))
            client.clear()
            let sent = ContinuousClock.now
            try await client.send("POST http://api.test/v1 HTTP/1.1\r\nHost: api.test\r\nOrigin: http://app.test\r\nContent-Length: 3\r\n\r\nabc")
            let text = try await client.waitFor("<p>hi</p>")
            #expect(ContinuousClock.now - sent >= .milliseconds(300))
            let lines = head(text)
            #expect(lines.first == "HTTP/1.1 200 OK")
            #expect(values("Content-Type", in: lines) == ["text/html; charset=utf-8"])
            #expect(values("Content-Length", in: lines) == ["9"])
            #expect(values("Cache-Control", in: lines) == ["no-store"])
            #expect(values("Access-Control-Allow-Origin", in: lines) == ["http://app.test"])
            #expect(body(text) == "<p>hi</p>")
            #expect(try await harness.requests(count: 2).map(\.kind) == [.preflight, .forcedBody])
            #expect(target.requests.isEmpty)
            await client.close()
        }
        await target.stop()
    }
}
