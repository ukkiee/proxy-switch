import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// CORS, cache off and response headers through a running engine. Expected
/// names and values are the Fetch standard's CORS headers and RFC 9111's
/// no-store; the 204 is an ok status, all a preflight needs (Fetch 4.8).
@Suite struct ResponseRuleEngineTests {
    func apiRule(port: Int, cors: Bool = true, cacheOff: Bool = false, responseHeaders: [ResponseHeader] = [], rewriteOrigin: Bool = false) -> Rule {
        var api = rule("api", "api.test", .local(port: port), rewriteOrigin: rewriteOrigin)
        api.cors = cors
        api.cacheOff = cacheOff
        api.responseHeaders = responseHeaders
        return api
    }

    /// The page that calls the API: its host is a rule host, so its origin is allowed.
    let page = rule("page", "app.test", .local(port: 1))

    /// Header lines of the first response head in `text`.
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

    @Test func aPreflightFromARuleHostIsAnsweredByTheEngine() async throws {
        let target = try await FakeServer.start(reply: .text("api"))
        try await Harness.with([page, apiRule(port: target.port)]) { harness in
            let client = try await harness.client()
            try await client.send("OPTIONS http://api.test/v1/items HTTP/1.1\r\nHost: api.test\r\nOrigin: http://app.test\r\n"
                + "Access-Control-Request-Method: PUT\r\nAccess-Control-Request-Headers: content-type,authorization\r\n\r\n")
            let response = try await client.waitFor("\r\n\r\n")
            let lines = head(response)
            #expect(lines.first == "HTTP/1.1 204 No Content")
            #expect(values("Access-Control-Allow-Origin", in: lines) == ["http://app.test"])
            #expect(values("Access-Control-Allow-Credentials", in: lines) == ["true"])
            #expect(values("Access-Control-Allow-Methods", in: lines) == ["PUT"])
            #expect(values("Access-Control-Allow-Headers", in: lines) == ["content-type, authorization"])
            #expect(values("Access-Control-Max-Age", in: lines) == ["60"])
            #expect(values("Vary", in: lines) == ["Origin"])
            // RFC 9110 8.6: no Content-Length on a 204, and no body to frame.
            #expect(values("Content-Length", in: lines).isEmpty)
            #expect(values("Transfer-Encoding", in: lines).isEmpty)

            // The connection still carries the next request: nothing was left unframed.
            client.clear()
            try await client.send("GET http://api.test/v1/items HTTP/1.1\r\nHost: api.test\r\nOrigin: http://app.test\r\n\r\n")
            try await client.waitFor("hello from api /v1/items")
            #expect(target.requests.map(\.requestLine) == ["GET /v1/items HTTP/1.1"])
            let records = try await harness.requests(count: 2)
            #expect(records.map(\.kind) == [.preflight, .forward])
            #expect(records.first?.status == 204)
            #expect(records.first?.rule?.id == "api")
            await client.close()
        }
        await target.stop()
    }

    @Test func aPreflightFromAnyOtherOriginGoesToTheTarget() async throws {
        let target = try await FakeServer.start(reply: .text("api"))
        try await Harness.with([page, apiRule(port: target.port)]) { harness in
            let client = try await harness.client()
            try await client.send("OPTIONS http://api.test/v1 HTTP/1.1\r\nHost: api.test\r\nOrigin: https://evil.test\r\n"
                + "Access-Control-Request-Method: PUT\r\n\r\n")
            let response = try await client.waitFor("hello from api /v1")
            #expect(response.hasPrefix("HTTP/1.1 200"))
            #expect(values("Access-Control-Allow-Origin", in: head(response)).isEmpty)
            #expect(target.requests.map(\.requestLine) == ["OPTIONS /v1 HTTP/1.1"])
            #expect(try await harness.requests(count: 1).map(\.kind) == [.forward])
            await client.close()
        }
        await target.stop()
    }

    @Test func theResponseOpensToTheBrowsersOriginEvenWithOriginRewritten() async throws {
        let target = try await FakeServer.start(reply: .headers(["Access-Control-Allow-Origin: *", "Vary: Accept-Encoding", "X-Total: 3", "Set-Cookie: s=1"],
                                                                body: "[]"))
        try await Harness.with([page, apiRule(port: target.port, rewriteOrigin: true)]) { harness in
            let client = try await harness.tlsClient(host: "api.test")
            try await client.send("GET /v1/items HTTP/1.1\r\nHost: api.test\r\nOrigin: https://app.test\r\n\r\n")
            let response = try await client.waitFor("\r\n\r\n[]")
            let lines = head(response)
            #expect(values("Access-Control-Allow-Origin", in: lines) == ["https://app.test"])
            #expect(values("Access-Control-Allow-Credentials", in: lines) == ["true"])
            #expect(values("Vary", in: lines) == ["Accept-Encoding", "Origin"])
            let exposed = try #require(values("Access-Control-Expose-Headers", in: lines).first).components(separatedBy: ", ")
            #expect(exposed.contains("X-Total"))
            #expect(!exposed.contains { $0.lowercased() == "set-cookie" })
            #expect(values("Set-Cookie", in: lines) == ["s=1"])
            // An Origin from another host stays as sent; only the CORS answer looks at the page.
            #expect(target.requests.first?.header("Origin") == "https://app.test")
            await client.close()
        }
        await target.stop()
    }

    @Test func aRequestWithoutOriginGetsTheTargetsHeadersAsSent() async throws {
        let target = try await FakeServer.start(reply: .headers(["Access-Control-Allow-Origin: *"], body: "ok"))
        try await Harness.with([page, apiRule(port: target.port)]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://api.test/ HTTP/1.1\r\nHost: api.test\r\n\r\n")
            let lines = head(try await client.waitFor("\r\n\r\nok"))
            #expect(values("Access-Control-Allow-Origin", in: lines) == ["*"])
            #expect(values("Access-Control-Allow-Credentials", in: lines).isEmpty)
            #expect(values("Vary", in: lines).isEmpty)
            await client.close()
        }
        await target.stop()
    }

    @Test func cacheOffDropsConditionalsAndMarksTheResponseNoStore() async throws {
        let target = try await FakeServer.start(reply: .headers([
            "ETag: \"abc\"", "Last-Modified: Wed, 21 Oct 2026 07:28:00 GMT", "Expires: Thu, 01 Dec 2027 16:00:00 GMT",
            "Cache-Control: public, max-age=31536000, immutable", "Content-Type: text/javascript",
        ], body: "x"))
        try await Harness.with([apiRule(port: target.port, cors: false, cacheOff: true)]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://api.test/app.js HTTP/1.1\r\nHost: api.test\r\nIf-None-Match: \"abc\"\r\n"
                + "If-Modified-Since: Wed, 21 Oct 2026 07:28:00 GMT\r\nIf-Match: \"abc\"\r\n\r\n")
            let lines = head(try await client.waitFor("\r\n\r\nx"))
            #expect(values("Cache-Control", in: lines) == ["no-store"])
            for gone in ["ETag", "Last-Modified", "Expires"] { #expect(values(gone, in: lines).isEmpty) }
            #expect(values("Content-Type", in: lines) == ["text/javascript"])
            let request = try #require(target.requests.first)
            #expect(!request.hasHeader("If-None-Match"))
            #expect(!request.hasHeader("If-Modified-Since"))
            #expect(request.header("If-Match") == "\"abc\"")
            await client.close()
        }
        await target.stop()
    }

    @Test func responseHeadersReplaceTheTargetsAndTheBodyPassesAsItCame() async throws {
        // Not real gzip: the engine never decodes, so any bytes under the header must come through as they are.
        let target = try await FakeServer.start(reply: .headers(["x-served-by: target", "Content-Encoding: gzip"], body: "GZ-BYTES"))
        let set = [ResponseHeader(name: "X-Served-By", value: "dev"), ResponseHeader(name: "X-Frame-Options", value: "DENY")]
        try await Harness.with([apiRule(port: target.port, cors: false, responseHeaders: set)]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://api.test/ HTTP/1.1\r\nHost: api.test\r\nAccept-Encoding: gzip\r\n\r\n")
            let response = try await client.waitFor("GZ-BYTES")
            let lines = head(response)
            #expect(values("X-Served-By", in: lines) == ["dev"])
            #expect(values("X-Frame-Options", in: lines) == ["DENY"])
            #expect(values("Content-Encoding", in: lines) == ["gzip"])
            #expect(values("Content-Length", in: lines) == ["8"])
            #expect(response.hasSuffix("\r\n\r\nGZ-BYTES"))
            await client.close()
        }
        await target.stop()
    }

    @Test func eventsStillArriveOneByOneWithEverySettingOn() async throws {
        let target = try await FakeServer.start(reply: .pushedEvents)
        let api = apiRule(port: target.port, cacheOff: true, responseHeaders: [ResponseHeader(name: "X-Served-By", value: "dev")])
        try await Harness.with([page, api]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://api.test/stream HTTP/1.1\r\nHost: api.test\r\nOrigin: http://app.test\r\nAccept: text/event-stream\r\n\r\n")
            let lines = head(try await client.waitFor("\r\n\r\n"))
            #expect(values("Access-Control-Allow-Origin", in: lines) == ["http://app.test"])
            #expect(values("Cache-Control", in: lines) == ["no-store"])
            #expect(values("X-Served-By", in: lines) == ["dev"])
            for event in ["one", "two", "three"] {
                target.push(event)
                try await client.waitFor("data: \(event)\n\n")
            }
            #expect(!client.isClosed)
            await client.close()
        }
        await target.stop()
    }

    @Test func aWebSocketUpgradeIsRelayedUntouched() async throws {
        let target = try await FakeServer.start(reply: .webSocketEcho(greeting: "server-hello"))
        let api = apiRule(port: target.port, cacheOff: true, responseHeaders: [ResponseHeader(name: "X-Served-By", value: "dev")])
        try await Harness.with([page, api]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://api.test/socket HTTP/1.1\r\nHost: api.test\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                + "Origin: http://app.test\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n")
            let response = try await client.waitFor("server-hello")
            let lines = head(response)
            #expect(lines == ["HTTP/1.1 101 Switching Protocols", "Upgrade: websocket", "Connection: Upgrade"])
            try await client.send("ping-1")
            try await client.waitFor("ping-1")
            await client.close()
        }
        await target.stop()
    }

    @Test func passthroughAndNoMatchAnswersReachTheBrowserAsSent() async throws {
        let real = try await FakeServer.start(reply: .headers(["Access-Control-Allow-Origin: *", "ETag: \"r\"", "Cache-Control: max-age=60"], body: "real"))
        let local = try await FakeServer.start(reply: .text("local"))
        var options = EngineOptions()
        options.realServerAddresses = addresses(["real.test:80": real.port])
        var app = rule("app", "real.test/app", .local(port: local.port))
        app.cors = true
        app.cacheOff = true
        app.responseHeaders = [ResponseHeader(name: "X-Served-By", value: "dev")]
        let keep = rule("keep", "real.test/keep", .passthrough, headers: [HeaderSetting(name: "X-Debug", value: "1")])
        try await Harness.with([keep, app], options: options) { harness in
            for path in ["/keep/x", "/other"] {
                let client = try await harness.client()
                try await client.send("GET http://real.test\(path) HTTP/1.1\r\nHost: real.test\r\nOrigin: http://real.test\r\nIf-None-Match: \"r\"\r\n\r\n")
                let lines = head(try await client.waitFor("\r\n\r\nreal"))
                #expect(values("Access-Control-Allow-Origin", in: lines) == ["*"])
                #expect(values("ETag", in: lines) == ["\"r\""])
                #expect(values("Cache-Control", in: lines) == ["max-age=60"])
                #expect(values("Vary", in: lines).isEmpty)
                #expect(values("X-Served-By", in: lines).isEmpty)
                await client.close()
            }
            #expect(real.requests.allSatisfy { $0.header("If-None-Match") == "\"r\"" })
            #expect(real.requests.count == 2)
            #expect(try await harness.requests(count: 2).map(\.kind) == [.passthrough, .noMatch])
        }
        for server in [real, local] { await server.stop() }
    }
}
