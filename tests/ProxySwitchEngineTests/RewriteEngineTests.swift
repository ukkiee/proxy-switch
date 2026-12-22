import Foundation
import NIOCore
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// Request and response rewrites through a running engine: bodies replaced
/// on the wire, and a passthrough rule's changes to the real server's answer.
/// Expected lengths are the UTF-8 lengths of the rule's own text; the framing
/// is checked by a second request on the same connection, which a wrongly
/// framed answer would corrupt.
@Suite struct RewriteEngineTests {
    let replacement = #"{"name":"테스트"}"#

    func apiRule(port: Int, requestBody: String? = nil, responseBody: String? = nil, responseHeaders: [ResponseHeader] = [],
                 responseCookies: [String] = []) -> Rule {
        var api = rule("api", "api.test", .local(port: port))
        api.replaceRequestBody = requestBody.map { RequestBodySetting(text: $0) }
        api.replaceResponseBody = responseBody
        api.responseHeaders = responseHeaders
        api.responseCookies = responseCookies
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

    func waitUntil(_ what: String, timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { throw TestFailure.timedOut(what) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func theRulesRequestBodyReplacesTheClientsHoweverItWasFramed() async throws {
        let target = try await FakeServer.start(reply: .echoBody(delay: .zero))
        try await Harness.with([apiRule(port: target.port, requestBody: replacement)]) { harness in
            let client = try await harness.client()
            try await client.send("POST http://api.test/a HTTP/1.1\r\nHost: api.test\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nhello")
            #expect(body(try await client.waitFor("body=" + replacement)) == "body=" + replacement)
            client.clear()
            try await client.send("PUT http://api.test/b HTTP/1.1\r\nHost: api.test\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n")
            #expect(body(try await client.waitFor("body=" + replacement)) == "body=" + replacement)
            client.clear()
            // DELETE is not a method a replaced body goes with (RuleBook.requestBodyMethods): its own body passes.
            try await client.send("DELETE http://api.test/c HTTP/1.1\r\nHost: api.test\r\nContent-Length: 5\r\n\r\nhello")
            #expect(body(try await client.waitFor("body=hello")) == "body=hello")
            for request in target.requests.prefix(2) {
                // One framing header only: the client's own must not follow the rule's.
                #expect(request.headers.filter { ["content-length", "transfer-encoding"].contains($0.name.lowercased()) }.map(\.value)
                    == [String(replacement.utf8.count)])
                #expect(request.header("Content-Type") == "application/json")
                #expect(!request.hasHeader("Transfer-Encoding"))
            }
            let records = try await harness.requests(count: 3)
            #expect(records.map(\.requestBodyReplaced) == [true, true, nil])
            #expect(records.map(\.kind) == [.forward, .forward, .forward])
            await client.close()
        }
        await target.stop()
    }

    @Test func aClientWaitingForContinueIsToldToSendByTheEngine() async throws {
        let target = try await FakeServer.start(reply: .expectContinue)
        try await Harness.with([apiRule(port: target.port, requestBody: replacement)]) { harness in
            let client = try await harness.client()
            try await client.send("POST http://api.test/a HTTP/1.1\r\nHost: api.test\r\nExpect: 100-continue\r\nContent-Length: 5\r\n\r\n")
            try await client.waitFor("HTTP/1.1 100 Continue\r\n\r\n")
            try await client.send("hello")
            let text = try await client.waitFor("body=" + replacement)
            #expect(text.components(separatedBy: "100 Continue").count == 2)
            #expect(target.requests.first.map { !$0.hasHeader("Expect") } == true)
            await client.close()
        }
        await target.stop()
    }

    enum UnendingTarget: String, CaseIterable, Sendable {
        case lengthed, gzippedChunksWithoutEnd, eventStream

        var reply: FakeServer.Reply {
            switch self {
            case .lengthed:
                .headers(["Content-Type: text/html", "ETag: \"v1\"", "Accept-Ranges: bytes"], body: "<p>original</p>")
            case .gzippedChunksWithoutEnd:
                .raw("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Encoding: gzip\r\nTransfer-Encoding: chunked\r\n\r\n4\r\nabcd\r\n")
            case .eventStream:
                .pushedEvents
            }
        }

        /// The target's connection stays open until someone closes it.
        var holdsItsConnection: Bool { self != .lengthed }
    }

    @Test(arguments: UnendingTarget.allCases)
    func theRulesResponseBodyGoesOutAtOnceAndTheTargetIsLeft(_ kind: UnendingTarget) async throws {
        let target = try await FakeServer.start(reply: kind.reply)
        try await Harness.with([apiRule(port: target.port, responseBody: replacement)]) { harness in
            let client = try await harness.client()
            for round in 1...2 {
                try await client.send("GET http://api.test/r\(round) HTTP/1.1\r\nHost: api.test\r\nIf-None-Match: \"v1\"\r\nRange: bytes=0-1\r\n\r\n")
                let text = try await client.waitFor(replacement)
                let lines = head(text)
                #expect(lines.first == "HTTP/1.1 200 OK")
                #expect(values("Content-Length", in: lines) == [String(replacement.utf8.count)])
                #expect(values("Content-Type", in: lines) == ["application/json"])
                #expect(values("Cache-Control", in: lines) == ["no-store"])
                for gone in ["Content-Encoding", "Transfer-Encoding", "ETag", "Accept-Ranges"] { #expect(values(gone, in: lines).isEmpty) }
                #expect(body(text) == replacement)
                client.clear()
            }
            #expect(target.requests.allSatisfy { !$0.hasHeader("If-None-Match") && !$0.hasHeader("Range") })
            if kind.holdsItsConnection { try await waitUntil("the target's connections closed") { target.openStreams == 2 && target.activeStreams == 0 } }
            let records = try await harness.requests(count: 2)
            #expect(records.map(\.responseBodyReplaced) == [true, true])
            #expect(records.map(\.status) == [200, 200])
            #expect(records.allSatisfy { $0.failure == nil && $0.responseBodyNotReplacedStatus == nil })
            await client.close()
        }
        await target.stop()
    }

    @Test func aHEADGetsTheReplacedBodysHeadAlone() async throws {
        let target = try await FakeServer.start(reply: .raw("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 15\r\n\r\n"))
        try await Harness.with([apiRule(port: target.port, responseBody: replacement)]) { harness in
            let client = try await harness.client()
            try await client.send("HEAD http://api.test/ HTTP/1.1\r\nHost: api.test\r\n\r\n")
            let lines = head(try await client.waitFor("\r\n\r\n"))
            #expect(lines.first == "HTTP/1.1 200 OK")
            #expect(values("Content-Length", in: lines) == [String(replacement.utf8.count)])
            try await Task.sleep(for: .milliseconds(100))
            #expect(body(client.text).isEmpty)
            client.clear()
            // Body bytes after the HEAD's head would read as this answer's start.
            try await client.send("GET http://api.test/ HTTP/1.1\r\nHost: api.test\r\n\r\n")
            let text = try await client.waitFor(replacement)
            #expect(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(body(text) == replacement)
            #expect(try await harness.requests(count: 2).map(\.responseBodyReplaced) == [true, true])
            await client.close()
        }
        await target.stop()
    }

    @Test(arguments: [204, 304])
    func aStatusWithoutABodyKeepsItAndTakesTheRestOfTheRule(_ status: Int) async throws {
        let line = status == 204 ? "HTTP/1.1 204 No Content" : "HTTP/1.1 304 Not Modified"
        let target = try await FakeServer.start(reply: .raw(line + "\r\nETag: \"v1\"\r\n\r\n"))
        let api = apiRule(port: target.port, responseBody: replacement, responseHeaders: [ResponseHeader(name: "X-Rule", value: "1")],
                          responseCookies: ["flag=on; Path=/"])
        try await Harness.with([api]) { harness in
            let client = try await harness.client()
            for _ in 1...2 {
                try await client.send("GET http://api.test/ HTTP/1.1\r\nHost: api.test\r\n\r\n")
                let text = try await client.waitFor("\r\n\r\n")
                let lines = head(text)
                #expect(lines.first == line)
                #expect(values("X-Rule", in: lines) == ["1"])
                #expect(values("Set-Cookie", in: lines) == ["flag=on; Path=/"])
                #expect(values("ETag", in: lines) == ["\"v1\""])
                #expect(values("Content-Length", in: lines).isEmpty)
                try await Task.sleep(for: .milliseconds(100))
                #expect(body(client.text).isEmpty)
                client.clear()
            }
            let records = try await harness.requests(count: 2)
            #expect(records.map(\.responseBodyReplaced) == [false, false])
            #expect(records.map(\.responseBodyNotReplacedStatus) == [status, status])
            await client.close()
        }
        await target.stop()
    }

    @Test func aPassthroughRuleRewritesTheRealServersHeadLineByLine() async throws {
        let real = try await FakeServer.start(reply: .headers([
            "Set-Cookie: a=1; Path=/", "Set-Cookie: old=1; Path=/", "Set-Cookie: b=2; Expires=Wed, 21 Oct 2026 07:28:00 GMT",
            "X-Secret: s", "Cache-Control: max-age=60",
        ], body: "real"))
        var options = EngineOptions()
        options.realServerAddresses = addresses(["real.test:80": real.port])
        var keep = rule("keep", "real.test/keep", .passthrough)
        keep.dropHeaders = ["X-Drop"]
        keep.dropResponseHeaders = ["X-Secret"]
        keep.responseHeaders = [ResponseHeader(name: "X-Rule", value: "1")]
        keep.responseCookies = ["flag=on; Path=/"]
        keep.dropResponseCookies = ["old"]
        try await Harness.with([keep, rule("app", "real.test/app", .local(port: 1))], options: options) { harness in
            let client = try await harness.client()
            try await client.send("GET http://real.test/keep/x HTTP/1.1\r\nHost: real.test\r\nX-Drop: 1\r\n\r\n")
            let text = try await client.waitFor("\r\n\r\nreal")
            let lines = head(text)
            // Each line stays whole: the comma inside Expires must not split or join lines.
            #expect(values("Set-Cookie", in: lines) == ["a=1; Path=/", "b=2; Expires=Wed, 21 Oct 2026 07:28:00 GMT", "flag=on; Path=/"])
            #expect(values("X-Secret", in: lines).isEmpty)
            #expect(values("X-Rule", in: lines) == ["1"])
            #expect(values("Cache-Control", in: lines) == ["no-store"])
            #expect(body(text) == "real")
            #expect(real.requests.first.map { !$0.hasHeader("X-Drop") } == true)
            let records = try await harness.requests(count: 1)
            #expect(records.first?.kind == .passthrough)
            #expect(records.first?.responseBodyReplaced == nil)
            await client.close()
        }
        await real.stop()
    }

    @Test func aPassthroughRuleReplacesBothBodiesOnTheRealServer() async throws {
        let real = try await FakeServer.start(reply: .echoBody(delay: .zero))
        var options = EngineOptions()
        options.realServerAddresses = addresses(["real.test:80": real.port])
        var sendRule = rule("send", "real.test/send", .passthrough)
        sendRule.replaceRequestBody = RequestBodySetting(text: replacement)
        var answer = rule("answer", "real.test/answer", .passthrough)
        answer.replaceResponseBody = "made up"
        try await Harness.with([sendRule, answer, rule("app", "real.test/app", .local(port: 1))], options: options) { harness in
            let client = try await harness.client()
            try await client.send("POST http://real.test/send HTTP/1.1\r\nHost: real.test\r\nContent-Length: 5\r\n\r\nhello")
            #expect(body(try await client.waitFor("body=" + replacement)) == "body=" + replacement)
            client.clear()
            try await client.send("GET http://real.test/answer HTTP/1.1\r\nHost: real.test\r\n\r\n")
            let text = try await client.waitFor("made up")
            #expect(values("Content-Length", in: head(text)) == ["7"])
            #expect(values("Cache-Control", in: head(text)) == ["no-store"])
            #expect(body(text) == "made up")
            let records = try await harness.requests(count: 2)
            #expect(records.map(\.kind) == [.passthrough, .passthrough])
            #expect(records.map(\.requestBodyReplaced) == [true, nil])
            #expect(records.map(\.responseBodyReplaced) == [nil, true])
            await client.close()
        }
        await real.stop()
    }

    @Test func aForcedAnswerCarriesTheRulesSetCookieLines() async throws {
        var api = rule("api", "api.test", .local(port: 1))
        api.forcedStatus = 503
        api.responseCookies = ["flag=on; Path=/"]
        try await Harness.with([api]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://api.test/ HTTP/1.1\r\nHost: api.test\r\n\r\n")
            let lines = head(try await client.waitFor("\r\n\r\n"))
            #expect(lines.first == "HTTP/1.1 503 Service Unavailable")
            #expect(values("Set-Cookie", in: lines) == ["flag=on; Path=/"])
            await client.close()
        }
    }

    @Test func newRecordFieldsAreLeftOutOfTheJSONWhenUnset() throws {
        var record = RequestRecord(time: Date(timeIntervalSince1970: 0), method: "GET", url: "http://a.test/", kind: .forward, rule: nil,
                                   target: nil, status: 304, durationMilliseconds: 1, failure: nil)
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any]
        #expect(plain.map { Set($0.keys).isDisjoint(with: ["requestBodyReplaced", "responseBodyReplaced", "responseBodyNotReplacedStatus"]) } == true)
        record.note(responseBody: .notReplaced(status: 304))
        let noted = try JSONDecoder().decode(RequestRecord.self, from: JSONEncoder().encode(record))
        #expect(noted.responseBodyReplaced == false)
        #expect(noted.responseBodyNotReplacedStatus == 304)
    }
}
