import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// Requests the engine answers itself, from their head to their one record:
/// also when the body never ends, when the client leaves, and when it waits
/// to be told to send. Nothing of them reaches a target.
@Suite struct RefusedRequestTests {
    /// Why the engine answers, and what the client sends up to where its body stops.
    enum Refusal: String, CaseIterable, Sendable {
        case tooLarge, encoded, codingUnderNames, coding, urlTooLong, forced, preflight, notARuleHost

        var kind: RequestRecord.Kind {
            switch self {
            case .tooLarge, .encoded, .codingUnderNames, .urlTooLong: .undecidable
            case .coding: .forward
            case .forced: .forced
            case .preflight: .preflight
            case .notARuleHost: .refused
            }
        }
        var status: Int {
            switch self {
            case .tooLarge: 413
            case .encoded: 415
            case .codingUnderNames, .coding: 501
            case .urlTooLong: 414
            case .forced: 503
            case .preflight: 204
            case .notARuleHost: 403
            }
        }
        private var url: String {
            switch self {
            case .tooLarge, .encoded, .codingUnderNames: "http://api.test/graphql"
            case .coding: "http://api.test/plain"
            case .urlTooLong: "http://regex.test/" + String(repeating: "a", count: RuleBook.regexInputLimit)
            case .forced: "http://api.test/forced"
            case .preflight: "http://api.test/cors"
            case .notARuleHost: "http://other.test/"
            }
        }
        /// A chunked request whose head asks for whatever the refusal needs.
        func head(_ more: String = "") -> String {
            let coding = self == .coding || self == .codingUnderNames ? "gzip, chunked" : "chunked"
            return (self == .preflight ? "OPTIONS" : "POST") + " \(url) HTTP/1.1\r\nHost: \(URLComponents(string: url)?.host ?? "")\r\nTransfer-Encoding: \(coding)\r\n"
                + (self == .encoded ? "Content-Encoding: gzip\r\n" : "")
                + (self == .preflight ? "Origin: http://api.test\r\nAccess-Control-Request-Method: POST\r\n" : "") + more + "\r\n"
        }
        /// Chunks after which the engine knows its answer.
        var firstChunks: String {
            guard self == .tooLarge else { return "1\r\n{\r\n" }
            let size = GraphQLOperation.bodyLimit + 1
            return String(size, radix: 16) + "\r\n{" + String(repeating: " ", count: size - 1) + "\r\n"
        }
    }

    func with(_ options: EngineOptions = EngineOptions(), _ body: (Harness, CapturingServer) async throws -> Void) async throws {
        let target = try await CapturingServer.start(name: "target")
        let to = RuleTarget.local(port: target.port)
        var named = rule("named", "api.test/graphql", to), forced = rule("forced", "api.test/forced", to), cors = rule("cors", "api.test/cors", to)
        named.graphQLOperations = ["GetUser"]
        forced.forcedStatus = 503
        cors.cors = true
        let regex = Rule(id: "regex", match: .regex("http://regex.test/.*", hosts: ["regex.test"], stripPrefix: nil), target: to)
        try await Harness.with([named, rule("rest", "api.test/graphql", to), rule("plain", "api.test/plain", to), forced, cors, regex], options: options) { harness in
            try await body(harness, target)
        }
        await target.stop()
    }

    /// Waits a little after the first record, for a second one that must not come.
    func onlyRecord(_ harness: Harness) async throws -> RequestRecord {
        _ = try await harness.requests(count: 1)
        try await Task.sleep(for: .milliseconds(50))
        let records = harness.engine.recentRequests()
        #expect(records.count == 1)
        return try #require(records.first)
    }

    @Test(arguments: Refusal.allCases)
    func aBodyThatStopsAfterTheAnswerIsSettledIsRecordedOnce(_ refusal: Refusal) async throws {
        var options = EngineOptions()
        options.requestBodyIdleTimeout = .milliseconds(200)
        try await with(options) { harness, target in
            let client = try await harness.client()
            try await client.send(refusal.head() + refusal.firstChunks)
            #expect(try await client.waitFor("\r\n\r\n").hasPrefix("HTTP/1.1 408 "))
            try await client.waitClosed()
            let record = try await onlyRecord(harness)
            #expect(record.kind == refusal.kind && record.status == 408 && record.failure == "requestBodyTimeout")
            #expect(target.received.isEmpty)
        }
    }

    @Test(arguments: Refusal.allCases)
    func aClientThatLeavesAfterTheAnswerIsSettledIsRecordedOnce(_ refusal: Refusal) async throws {
        try await with { harness, target in
            let client = try await harness.client()
            try await client.send(refusal.head() + refusal.firstChunks)
            try await Task.sleep(for: .milliseconds(100))
            #expect(harness.engine.recentRequests().isEmpty)
            await client.close()
            let record = try await onlyRecord(harness)
            #expect(record.kind == refusal.kind && record.status == nil && record.failure == "clientClosed")
            #expect(target.received.isEmpty)
        }
    }

    /// The client keeps its body until it is told to send it, and the engine
    /// answers once the body is read: one of them has to go first.
    @Test(arguments: Refusal.allCases)
    func aClientWaitingForContinueGetsTheAnswerAndOneRecord(_ refusal: Refusal) async throws {
        try await with { harness, target in
            let client = try await harness.client()
            try await client.send(refusal.head("Expect: 100-continue\r\n"))
            try await client.waitFor("HTTP/1.1 100 Continue\r\n\r\n")
            client.clear()
            try await client.send(refusal.firstChunks + "0\r\n\r\n")
            #expect(try await client.waitFor("\r\n\r\n").hasPrefix("HTTP/1.1 \(refusal.status) "))
            let record = try await onlyRecord(harness)
            #expect(record.kind == refusal.kind && record.status == refusal.status)
            #expect(target.received.isEmpty)
            await client.close()
        }
    }

    /// A slow body does not move the time a request came in, whichever way it is answered.
    @Test(arguments: Refusal.allCases)
    func theRecordHasTheTimeTheRequestCameIn(_ refusal: Refusal) async throws {
        try await with { harness, _ in
            let client = try await harness.client()
            let sent = Date()
            try await client.send(refusal.head() + refusal.firstChunks)
            try await Task.sleep(for: .milliseconds(600))
            try await client.send("0\r\n\r\n")
            let record = try await onlyRecord(harness)
            #expect(record.status == refusal.status)
            #expect(record.time.timeIntervalSince(sent) < 0.4, "\(record.time.timeIntervalSince(sent))s late")
            #expect(record.durationMilliseconds >= 550)
            await client.close()
        }
    }

    /// What came after the first chunk is no chunk: the engine says so itself, so the record is not of a client that left.
    @Test(arguments: Refusal.allCases)
    func aBodyThatDoesNotParseIsAnsweredAndRecordedAsThat(_ refusal: Refusal) async throws {
        try await with { harness, target in
            let client = try await harness.client()
            try await client.send(refusal.head() + refusal.firstChunks + "Z\r\n")
            #expect(try await client.waitFor("bad request").hasPrefix("HTTP/1.1 400 "))
            try await client.waitClosed()
            let record = try await onlyRecord(harness)
            #expect(record.kind == refusal.kind && record.status == 400 && record.failure == "badRequestBody", "\(record)")
            #expect(target.received.isEmpty)
        }
    }

    /// The same while a name is looked for, and while the body goes to a target.
    @Test(arguments: ["graphql", "forward"])
    func aBodyThatStopsParsingOnItsWayIsRecordedWithIts400(_ path: String) async throws {
        try await with { harness, target in
            _ = target
            let client = try await harness.client()
            try await client.send("POST http://api.test/\(path == "graphql" ? path : "plain") HTTP/1.1\r\nHost: api.test\r\nTransfer-Encoding: chunked\r\n\r\n1\r\n{\r\nZ\r\n")
            #expect(try await client.waitFor("bad request").components(separatedBy: "HTTP/1.1 ").count == 2)
            try await client.waitClosed()
            let record = try await onlyRecord(harness)
            #expect(record.status == 400 && record.failure == "badRequestBody", "\(record)")
        }
    }

    /// The client already has the target's head: the connection ends, with no second answer inside the first.
    @Test func aBodyThatStopsParsingAfterTheAnswerBeganOnlyEndsTheConnection() async throws {
        let target = try await FakeServer.start(reply: .pushedEvents)
        try await Harness.with([rule("events", "api.test", .local(port: target.port))]) { harness in
            let client = try await harness.client()
            try await client.send("POST http://api.test/ HTTP/1.1\r\nHost: api.test\r\nTransfer-Encoding: chunked\r\n\r\n1\r\n{\r\n")
            try await client.waitFor("text/event-stream")
            try await client.send("Z\r\n")
            try await client.waitClosed()
            #expect(client.text.components(separatedBy: "HTTP/1.1 ").count == 2, "\(client.text)")
            let record = try await onlyRecord(harness)
            #expect(record.status == 200 && record.failure == "badRequestBody")
        }
        await target.stop()
    }

    /// The rule never got a request the engine can send on, however the client's side of it ends.
    @Test(arguments: ["whole", "stops", "leaves", "breaks"])
    func aRefusedTransferCodingCountsForNoRule(_ end: String) async throws {
        var options = EngineOptions()
        options.requestBodyIdleTimeout = .milliseconds(200)
        try await with(options) { harness, target in
            let client = try await harness.client()
            try await client.send(Refusal.coding.head() + Refusal.coding.firstChunks)
            switch end {
            case "whole": try await client.send("0\r\n\r\n")
            case "breaks": try await client.send("Z\r\n")
            case "leaves":
                try await Task.sleep(for: .milliseconds(50))
                await client.close()
            default: break
            }
            #expect(try await onlyRecord(harness).rule?.id == "plain")
            #expect(harness.engine.ruleHits().isEmpty)
            #expect(target.received.isEmpty)
            await client.close()
        }
    }

    /// The requests that came during the first one's delay run as soon as its answer is out, here two regexes for as long as they may.
    @Test func anAnswersTimeEndsBeforeTheNextRequestIsLookedAt() async throws {
        var first = rule("first", "slow.example.com/forced", .local(port: 1))
        (first.forcedStatus, first.delayMilliseconds) = (503, 100)
        let regex = Rule(id: "regex", match: .regex(#"http://slow\.example\.com/(a|aa)+b"#, hosts: ["slow.example.com"], stripPrefix: nil), target: .local(port: 1))
        try await Harness.with([first, regex]) { harness in
            let client = try await harness.client()
            func get(_ path: String) -> String { "GET http://slow.example.com/\(path) HTTP/1.1\r\nHost: slow.example.com\r\n\r\n" }
            let slow = get(String(repeating: "a", count: 38) + "c")
            try await client.send(get("forced") + slow + slow)
            let records = try await harness.requests(count: 3)
            #expect(records.map(\.status) == [503, 500, 500])
            let regexTime = records.filter { $0.rule?.id == "regex" }.map(\.durationMilliseconds).min() ?? 0
            #expect(regexTime >= 30)
            #expect((records.first { $0.rule?.id == "first" }?.durationMilliseconds ?? .max) < 100 + regexTime, "\(records.map(\.durationMilliseconds))")
            await client.close()
        }
    }

    // MARK: With a GraphQL name

    /// The rules below the one that asked for the name may still not tell where the request goes.
    @Test func aRequestRefusedAfterItsNameWasReadKeepsTheName() async throws {
        var user = rule("user", "api.test", .local(port: 1))
        user.graphQLOperations = ["GetUser"]
        let regex = Rule(id: "regex", match: .regex("http://api.test/.*", hosts: ["api.test"], stripPrefix: nil), target: .local(port: 1))
        try await Harness.with([user, regex]) { harness in
            let client = try await harness.client()
            let body = #"{"operationName":"GetCart"}"#
            try await client.send("POST http://api.test/\(String(repeating: "a", count: RuleBook.regexInputLimit)) HTTP/1.1\r\nHost: api.test\r\n"
                + "Content-Length: \(body.utf8.count)\r\n\r\n" + body)
            #expect(try await client.waitFor("</html>").hasPrefix("HTTP/1.1 414 "))
            let record = try await onlyRecord(harness)
            #expect(record.rule?.id == "regex" && record.failure == "urlTooLongForRegex" && record.graphqlOperation == "GetCart")
            await client.close()
        }
    }

    /// A regex that cannot be run on the URL stops only what could be its
    /// rule's: the head of these requests already says they are not.
    @Test func aRequestItsHeadRulesOutPassesARegexThatCannotBeRun() async throws {
        let rest = try await CapturingServer.start(name: "rest"), echo = try await FakeServer.start(reply: .webSocketEcho(greeting: "hi"))
        func rules(rest port: Int) -> [Rule] {
            [Rule(id: "regex", match: .regex("(http|ws)://api.test/.*", hosts: ["api.test"], stripPrefix: nil), target: .local(port: 1), graphQLOperations: ["GetUser"]),
             rule("rest", "api.test", .local(port: port))]
        }
        let path = "/graphql?a=" + String(repeating: "a", count: RuleBook.regexInputLimit), url = "http://api.test" + path
        try await Harness.with(rules(rest: rest.port)) { harness in
            let client = try await harness.client()
            let requests = ["GET \(url)&operationName=GetCart HTTP/1.1\r\nHost: api.test\r\n\r\n",
                            "GET \(url) HTTP/1.1\r\nHost: api.test\r\n\r\n",
                            "POST \(url) HTTP/1.1\r\nHost: api.test\r\nContent-Length: 0\r\n\r\n",
                            // The same length to the decoder.
                            "POST \(url) HTTP/1.1\r\nHost: api.test\r\nContent-Length: 00\r\n\r\n",
                            "POST \(url) HTTP/1.1\r\nHost: api.test\r\nContent-Length: 0 \r\n\r\n",
                            "POST http://api.test/graphql HTTP/1.1\r\nHost: api.test\r\nContent-Length: 000\r\nContent-Encoding: gzip\r\n\r\n",
                            "OPTIONS \(url) HTTP/1.1\r\nHost: api.test\r\nOrigin: http://api.test\r\nAccess-Control-Request-Method: OPTIONS\r\n\r\n"]
            for request in requests {
                client.clear()
                try await client.send(request)
                try await client.waitFor("from rest")
            }
            // The name it takes, and a body that may have it.
            client.clear()
            try await client.send("GET \(url)&operationName=GetUser HTTP/1.1\r\nHost: api.test\r\n\r\n")
            try await client.waitFor("HTTP/1.1 414 ")
            try await client.waitFor("</html>")
            client.clear()
            try await client.send("POST \(url) HTTP/1.1\r\nHost: api.test\r\nContent-Length: 2\r\n\r\n{}")
            try await client.waitFor("HTTP/1.1 414 ")
            client.clear()
            try await client.send("POST \(url) HTTP/1.1\r\nHost: api.test\r\nContent-Length: 02\r\n\r\n{}")
            try await client.waitFor("HTTP/1.1 414 ")
            #expect(try await harness.requests(count: 10).map(\.rule?.id) == [String](repeating: "rest", count: 7) + ["regex", "regex", "regex"])
            await client.close()
        }
        try await Harness.with(rules(rest: echo.port)) { harness in
            let client = try await harness.client()
            try await client.send("GET \(url)&operationName=GetUser HTTP/1.1\r\nHost: api.test\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n")
            try await client.waitFor("101 Switching Protocols")
            await client.close()
            #expect(try await harness.requests(count: 1).first?.rule?.id == "rest")
        }
        await rest.stop()
        await echo.stop()
    }

    /// The log keeps a name only when a rule asked for it.
    @Test func aRegexRuleWithoutNamesLeavesTheNameUnread() async throws {
        let regex = Rule(id: "regex", match: .regex("http://api.test/.*", hosts: ["api.test"], stripPrefix: nil), target: .local(port: 1))
        try await Harness.with([regex]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://api.test/graphql?operationName=GetUser&a=\(String(repeating: "a", count: RuleBook.regexInputLimit)) HTTP/1.1\r\n"
                + "Host: api.test\r\n\r\n")
            #expect(try await client.waitFor("</html>").hasPrefix("HTTP/1.1 414 "))
            let record = try await onlyRecord(harness)
            #expect(record.rule?.id == "regex" && record.graphqlOperation == nil)
            await client.close()
        }
    }

    /// Its first bytes reach the target while the rest of its body is still to come.
    @Test func aPreflightForAnOptionsRequestIsNotHeldForAName() async throws {
        try await with { harness, target in
            let client = try await harness.client()
            try await client.send("OPTIONS http://api.test/graphql HTTP/1.1\r\nHost: api.test\r\nOrigin: http://api.test\r\n"
                + "Access-Control-Request-Method: OPTIONS\r\nContent-Length: 500\r\n\r\n{")
            for _ in 0..<400 where target.received.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            #expect(target.received.hasPrefix("OPTIONS /graphql "))
            await client.close()
            #expect(try await harness.requests(count: 1).first?.rule?.id == "rest")
        }
    }
}
