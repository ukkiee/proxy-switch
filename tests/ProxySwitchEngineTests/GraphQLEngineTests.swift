import Foundation
import NIOCore
import NIOPosix
import ProxySwitchCore
import Synchronization
import Testing
@testable import ProxySwitchEngine

/// Rules limited to some GraphQL names, through a running engine: which
/// requests are held for their name, that what is held goes on byte for byte,
/// and that a request whose name cannot be read goes nowhere.
@Suite struct GraphQLEngineTests {
    let limit = GraphQLOperation.bodyLimit

    func named(_ id: String, _ names: Set<String>?, port: Int) -> Rule {
        var one = rule(id, "api.test/graphql", .local(port: port))
        one.graphQLOperations = names
        return one
    }

    func post(_ body: String, _ headers: [String] = [], path: String = "/graphql") -> String {
        "POST http://api.test\(path) HTTP/1.1\r\nHost: api.test\r\n" + headers.map { $0 + "\r\n" }.joined()
            + "Content-Length: \(body.utf8.count)\r\n\r\n" + body
    }

    func operation(_ name: String) -> String { #"{"operationName":"\#(name)","query":"query \#(name) { a }"}"# }

    func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw TestFailure.timedOut(what) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Two fake servers: the rule for GetUser's and the one below it for the rest.
    func withTwoRules(options: EngineOptions = EngineOptions(), _ change: (inout Rule) -> Void = { _ in },
                      _ body: (Harness, _ user: CapturingServer, _ rest: CapturingServer) async throws -> Void) async throws {
        let user = try await CapturingServer.start(name: "user"), rest = try await CapturingServer.start(name: "rest")
        var first = named("user", ["GetUser"], port: user.port)
        change(&first)
        try await Harness.with([first, named("rest", nil, port: rest.port)], options: options) { harness in
            try await body(harness, user, rest)
        }
        await user.stop()
        await rest.stop()
    }

    // MARK: Choosing

    @Test func theNameChoosesTheRuleAndOnlyAReadNameIsRecorded() async throws {
        try await withTwoRules { harness, user, rest in
            let client = try await harness.client()
            let cases: [(request: String, taker: String, name: String?)] = [
                (post(operation("GetUser")), "user", "GetUser"),
                (post(#"{"query":"query GetUser { a }"}"#), "user", "GetUser"),
                (post(operation("GetCart")), "rest", "GetCart"),
                (post(#"{"query":"{ a }"}"#), "rest", nil),
                // A batch, a form and a body that is no JSON have no name.
                (post("[" + operation("GetUser") + "]"), "rest", nil),
                (post("--b\r\nContent-Disposition: form-data; name=\"operations\"\r\n\r\n{}\r\n--b--\r\n",
                      ["Content-Type: multipart/form-data; boundary=b"]), "rest", nil),
                (post("{ not json }"), "rest", nil),
                ("POST http://api.test/graphql HTTP/1.1\r\nHost: api.test\r\n\r\n", "rest", nil),
                ("GET http://api.test/graphql?operationName=GetUser HTTP/1.1\r\nHost: api.test\r\n\r\n", "user", "GetUser"),
                ("GET http://api.test/graphql?query=%7Ba%7D HTTP/1.1\r\nHost: api.test\r\n\r\n", "rest", nil),
            ]
            for item in cases {
                client.clear()
                try await client.send(item.request)
                try await client.waitFor("from " + item.taker)
            }
            let records = try await harness.requests(count: cases.count)
            #expect(records.map(\.rule?.id) == cases.map(\.taker))
            #expect(records.map(\.graphqlOperation) == cases.map(\.name))
            #expect(records.allSatisfy { $0.failure == nil && $0.kind == .forward })
            #expect(harness.engine.ruleHits().mapValues(\.count) == ["user": 3, "rest": 7])
            // Neither the query nor the variables stay in the record.
            let stored = String(decoding: try JSONEncoder().encode(records), as: UTF8.self)
            #expect(!stored.contains("query") && !stored.contains("{ a }"))
            await client.close()
        }
    }

    @Test func aPreflightGoesByTheRuleAndTheRequestAfterItGetsTheRulesCORS() async throws {
        try await withTwoRules { $0.cors = true } _: { harness, user, rest in
            let client = try await harness.client()
            try await client.send("OPTIONS http://api.test/graphql HTTP/1.1\r\nHost: api.test\r\nOrigin: http://api.test\r\n"
                + "Access-Control-Request-Method: POST\r\n\r\n")
            try await client.waitFor("from rest")
            client.clear()
            try await client.send(post(operation("GetUser"), ["Origin: http://api.test"]))
            let text = try await client.waitFor("from user")
            #expect(text.lowercased().contains("access-control-allow-origin: http://api.test"))
            await client.close()
        }
    }

    @Test func aWebSocketHasNoNameAndGoesOn() async throws {
        let echo = try await FakeServer.start(reply: .webSocketEcho(greeting: "hi"))
        try await Harness.with([named("user", ["GetUser"], port: 1), named("rest", nil, port: echo.port)]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://api.test/graphql?operationName=GetUser HTTP/1.1\r\nHost: api.test\r\n"
                + "Connection: Upgrade\r\nUpgrade: websocket\r\n\r\n")
            try await client.waitFor("101 Switching Protocols")
            await client.close()
            #expect(try await harness.requests(count: 1).first?.rule?.id == "rest")
        }
        await echo.stop()
    }

    // MARK: What the target gets

    /// Unusual spacing, odd escapes and the length header arrive as sent, in however many parts.
    @Test func aHeldBodyReachesTheTargetByteForByte() async throws {
        try await withTwoRules { harness, user, rest in
            var body = Array("\u{FEFF} {\r\n \"variables\" : {\"raw\":\"\u{1}\\ud83d\\/".utf8)
            body += Array((#"" , "n": 1.50e+1}, "operationName" : "GetUser"}"# + " \n").utf8)
            let client = try await harness.client()
            try await client.send("POST http://api.test/graphql HTTP/1.1\r\nHost: api.test\r\nX-A: 1\r\ncontent-length: \(body.count)\r\n\r\n")
            for start in stride(from: 0, to: body.count, by: 7) {
                try await client.send(bytes: Array(body[start..<min(start + 7, body.count)]))
                try await Task.sleep(for: .milliseconds(2))
            }
            try await client.waitFor("from user")
            let got = try #require(user.requests.first)
            #expect(got.body == body)
            #expect(got.values("content-length") == [String(body.count)])
            #expect(got.values("transfer-encoding").isEmpty)
            #expect(got.values("x-a") == ["1"])
            #expect(rest.requests.isEmpty)
            await client.close()
        }
    }

    @Test func aChunkedBodyStaysChunkedAndWhole() async throws {
        try await withTwoRules { harness, user, rest in
            for (name, server) in [("GetUser", user), ("GetCart", rest)] {
                let body = operation(name)
                let client = try await harness.client()
                try await client.send("POST http://api.test/graphql HTTP/1.1\r\nHost: api.test\r\nTransfer-Encoding: chunked\r\n\r\n")
                for piece in [body.prefix(1), body.dropFirst().prefix(20), body.dropFirst(21)] {
                    try await client.send(String(piece.utf8.count, radix: 16) + "\r\n" + piece + "\r\n")
                    try await Task.sleep(for: .milliseconds(5))
                }
                #expect(server.requests.isEmpty, "sent on before the name was known")
                try await client.send("0\r\n\r\n")
                try await client.waitFor("from " + server.name)
                let got = try #require(server.requests.first)
                #expect(got.values("transfer-encoding") == ["chunked"])
                #expect(got.values("content-length").isEmpty)
                #expect(String(decoding: got.body, as: UTF8.self) == body)
                await client.close()
            }
        }
    }

    @Test func aClientWaitingForContinueIsToldOnceByTheEngine() async throws {
        try await withTwoRules { harness, user, rest in
            for (name, server) in [("GetUser", user), ("GetCart", rest)] {
                let body = operation(name)
                let client = try await harness.client()
                try await client.send("POST http://api.test/graphql HTTP/1.1\r\nHost: api.test\r\nExpect: 100-continue\r\nContent-Length: \(body.utf8.count)\r\n\r\n")
                try await client.waitFor("HTTP/1.1 100 Continue\r\n\r\n")
                #expect(user.requests.isEmpty && rest.requests.isEmpty)
                try await client.send(body)
                let text = try await client.waitFor("from " + server.name)
                #expect(text.components(separatedBy: "100 Continue").count == 2)
                // Met already: the target is not asked again.
                #expect(try #require(server.requests.first).values("expect").isEmpty)
                #expect(server.requests.first?.body == Array(body.utf8))
                await client.close()
                user.forget()
            }
        }
    }

    @Test func pipelinedRequestsAreAnsweredInOrder() async throws {
        try await withTwoRules { harness, user, rest in
            let client = try await harness.client()
            try await client.send(post(operation("GetUser"), path: "/graphql?1") + post(operation("GetCart"), path: "/graphql?2")
                + post("[]", path: "/graphql?3") + post(operation("GetUser"), path: "/graphql?4"))
            let text = try await client.waitFor("?4 from user")
            let order = ["?1 from user", "?2 from rest", "?3 from rest", "?4 from user"].map { text.range(of: $0)?.lowerBound }
            #expect(order.allSatisfy { $0 != nil })
            #expect(order.compactMap { $0 } == order.compactMap { $0 }.sorted())
            #expect(user.requests.map(\.body) == [Array(operation("GetUser").utf8), Array(operation("GetUser").utf8)])
            #expect(rest.requests.map(\.body) == [Array(operation("GetCart").utf8), Array("[]".utf8)])
            await client.close()
        }
    }

    // MARK: Only what must be held

    /// The rest of the body is never sent, so what reaches the target did not wait for it.
    @Test(arguments: [
        ("/graphql", "[", "rest"),
        ("/graphql", " \r\n --boundary", "rest"),
        ("/rest", "{\"operationName\":", "other"),
    ])
    func aRequestThatNeedsNoNameIsSentOnBeforeItsBodyEnds(path: String, start: String, taker: String) async throws {
        let user = try await CapturingServer.start(name: "user"), rest = try await CapturingServer.start(name: "rest")
        let rules = [named("user", ["GetUser"], port: user.port), named("rest", nil, port: rest.port),
                     rule("other", "api.test/rest", .local(port: rest.port))]
        try await Harness.with(rules) { harness in
            let client = try await harness.client()
            try await client.send("POST http://api.test\(path) HTTP/1.1\r\nHost: api.test\r\nContent-Length: 5000\r\n\r\n" + start)
            try await waitUntil("the first bytes at the target") { rest.received.hasSuffix(start) }
            #expect(user.received.isEmpty)
            await client.close()
            #expect(try await harness.requests(count: 1).first?.rule?.id == taker)
        }
        await user.stop()
        await rest.stop()
    }

    @Test func aRequestItsRuleOrderSettlesWithoutANameIsSentOnBeforeItsBodyEnds() async throws {
        let target = try await CapturingServer.start(name: "all")
        try await Harness.with([named("all", nil, port: target.port), named("user", ["GetUser"], port: 1)]) { harness in
            let client = try await harness.client()
            try await client.send("POST http://api.test/graphql HTTP/1.1\r\nHost: api.test\r\nContent-Length: 5000\r\n\r\n{\"a\"")
            try await waitUntil("the first bytes at the target") { target.received.hasSuffix("{\"a\"") }
            await client.close()
        }
        await target.stop()
    }

    // MARK: A name that cannot be read

    @Test func aBodyAtTheLimitIsReadAndOneByteMoreGoesNowhere() async throws {
        try await withTwoRules { harness, user, rest in
            func body(_ size: Int) -> String {
                let frame = #"{"operationName":"GetCart","query":""}"#
                return frame.replacingOccurrences(of: #""query":"""#, with: #""query":"\#(String(repeating: "a", count: size - frame.utf8.count))""#)
            }
            let client = try await harness.client()
            try await client.send(post(body(limit)))
            try await client.waitFor("from rest")
            #expect(rest.requests.first?.body.count == limit)
            rest.forget()
            client.clear()
            try await client.send(post(body(limit + 1), ["Accept: text/html"]))
            let text = try await client.waitFor("</html>")
            #expect(text.hasPrefix("HTTP/1.1 413 "))
            #expect(text.contains(String(limit)))
            let record = try #require(try await harness.requests(count: 2).last)
            #expect(record.kind == .undecidable && record.status == 413 && record.failure == "graphqlBodyTooLarge")
            #expect(record.rule?.id == "user" && record.target == nil && record.graphqlOperation == nil)
            #expect(user.received.isEmpty && rest.received.isEmpty)
            await client.close()
        }
    }

    /// Read past to its end, as before any answer of the engine's own, so the connection carries the next request.
    @Test func aBodyFarPastTheLimitIsRefusedAndTheConnectionGoesOn() async throws {
        try await withTwoRules { harness, user, rest in
            let client = try await harness.client()
            try await client.send("POST http://api.test/graphql HTTP/1.1\r\nHost: api.test\r\nTransfer-Encoding: chunked\r\n\r\n")
            let part = String(repeating: " ", count: 256 * 1024)
            try await client.send("1\r\n{\r\n")
            for _ in 0..<12 { try await client.send("40000\r\n" + part + "\r\n") }
            #expect(user.received.isEmpty && rest.received.isEmpty)
            try await client.send("0\r\n\r\n" + post(operation("GetUser")))
            #expect(try await client.waitFor("from user").hasPrefix("HTTP/1.1 413 "))
            #expect(try await harness.requests(count: 2).map(\.failure) == ["graphqlBodyTooLarge", nil])
            await client.close()
        }
    }

    @Test(arguments: [false, true])
    func anEncodedBodyGoesNowhere(waitsForContinue: Bool) async throws {
        try await withTwoRules { harness, user, rest in
            let client = try await harness.client()
            let head = "POST http://api.test/graphql HTTP/1.1\r\nHost: api.test\r\nContent-Encoding: gzip\r\nContent-Length: 4\r\n"
            if waitsForContinue {
                try await client.send(head + "Expect: 100-continue\r\n\r\n")
                try await client.waitFor("100 Continue")
                client.clear()
                try await client.send("\u{1}\u{2}\u{3}\u{4}")
            } else {
                try await client.send(head + "\r\n\u{1}\u{2}\u{3}\u{4}")
            }
            #expect(try await client.waitFor("\r\n\r\n").hasPrefix("HTTP/1.1 415 "))
            let record = try #require(try await harness.requests(count: 1).last)
            #expect(record.kind == .undecidable && record.status == 415 && record.failure == "graphqlBodyEncoded")
            #expect(user.received.isEmpty && rest.received.isEmpty)
            // "identity" is no coding, so the body is the JSON itself.
            client.clear()
            try await client.send(post(operation("GetUser"), ["Content-Encoding: identity"]))
            try await client.waitFor("from user")
            await client.close()
        }
    }

    // MARK: A body that stops

    @Test func aClientLeavingMidBodyIsRecordedAndNothingIsSent() async throws {
        try await withTwoRules { harness, user, rest in
            let client = try await harness.client()
            try await client.send("POST http://api.test/graphql HTTP/1.1\r\nHost: api.test\r\nContent-Length: 500\r\n\r\n" + operation("GetUser"))
            try await Task.sleep(for: .milliseconds(50))
            #expect(harness.engine.recentRequests().isEmpty)
            await client.close()
            let record = try #require(try await harness.requests(count: 1).first)
            #expect(record.failure == "clientClosed" && record.status == nil && record.rule?.id == "user")
            #expect(user.received.isEmpty && rest.received.isEmpty)
        }
    }

    @Test func aBodyThatStopsArrivingIsAnswered408() async throws {
        var options = EngineOptions()
        options.requestBodyIdleTimeout = .milliseconds(200)
        try await withTwoRules(options: options) { harness, user, rest in
            let client = try await harness.client()
            try await client.send("POST http://api.test/graphql HTTP/1.1\r\nHost: api.test\r\nContent-Length: 500\r\n\r\n{")
            #expect(try await client.waitFor("\r\n\r\n").hasPrefix("HTTP/1.1 408 "))
            try await client.waitClosed()
            let records = try await harness.requests(count: 1)
            #expect(records.map(\.failure) == ["requestBodyTimeout"] && records.first?.status == 408)
            #expect(user.received.isEmpty && rest.received.isEmpty)
        }
    }

    /// The request is judged by the rules that asked for its name; the next one by the new ones.
    @Test func rulesSavedWhileABodyIsHeldTakeEffectFromTheNextRequest() async throws {
        try await withTwoRules { harness, user, rest in
            let body = operation("GetUser"), client = try await harness.client()
            try await client.send("POST http://api.test/graphql HTTP/1.1\r\nHost: api.test\r\nContent-Length: \(body.utf8.count)\r\n\r\n{")
            try await Task.sleep(for: .milliseconds(50))
            try writeConfig([named("rest", nil, port: rest.port)], to: harness.configPath)
            _ = try await harness.engine.reload()
            try await client.send(String(body.dropFirst()))
            try await client.waitFor("from user")
            client.clear()
            try await client.send(post(body))
            try await client.waitFor("from rest")
            await client.close()
        }
    }

    // MARK: With the rule's other settings

    @Test func theRulesOwnBodyReplacesTheHeldOne() async throws {
        try await withTwoRules { $0.replaceRequestBody = RequestBodySetting(text: #"{"query":"{ b }"}"#) } _: { harness, user, rest in
            let client = try await harness.client()
            try await client.send(post(operation("GetUser")))
            try await client.waitFor("from user")
            #expect(user.requests.first.map { String(decoding: $0.body, as: UTF8.self) } == #"{"query":"{ b }"}"#)
            client.clear()
            try await client.send(post(operation("GetCart")))
            try await client.waitFor("from rest")
            #expect(rest.requests.first?.body == Array(operation("GetCart").utf8))
            #expect(try await harness.requests(count: 2).map(\.requestBodyReplaced) == [true, nil])
            await client.close()
        }
    }

    @Test func oneMutationIsAnswered500AfterItsDelayAndNeverReachesATarget() async throws {
        try await withTwoRules {
            $0.forcedStatus = 500
            $0.forcedBody = #"{"errors":[{"message":"down"}]}"#
            $0.delayMilliseconds = 300
        } _: { harness, user, rest in
            let client = try await harness.client()
            let started = ContinuousClock.now
            try await client.send(post(operation("GetUser")))
            #expect(try await client.waitFor("down").hasPrefix("HTTP/1.1 500 "))
            #expect(ContinuousClock.now - started >= .milliseconds(300))
            client.clear()
            try await client.send(post(operation("GetCart")))
            #expect(try await client.waitFor("from rest").hasPrefix("HTTP/1.1 200 "))
            let records = try await harness.requests(count: 2)
            #expect(records.map(\.kind) == [.forcedBody, .forward])
            #expect(records.map(\.graphqlOperation) == ["GetUser", "GetCart"])
            #expect(user.received.isEmpty)
            await client.close()
        }
    }

    @Test func oneNamesResponseBodyIsReplaced() async throws {
        try await withTwoRules { $0.replaceResponseBody = #"{"data":{"user":null}}"# } _: { harness, user, rest in
            let client = try await harness.client()
            try await client.send(post(operation("GetUser")))
            let text = try await client.waitFor(#"{"data":{"user":null}}"#)
            #expect(!text.contains("from user") && user.requests.count == 1)
            await client.close()
        }
    }

    /// A target that reads slower than the client sends gets everything: what
    /// was held goes ahead of what came after it.
    @Test func aLargeBodySentOnFromItsFirstByteArrivesWholeAndInOrder() async throws {
        try await withTwoRules { harness, user, rest in
            let body = "[" + (0..<400_000).map { String($0 % 10) + "," }.joined() + "0]"
            let client = try await harness.client()
            try await client.send(post(body))
            try await client.waitFor("from rest", timeout: .seconds(20))
            #expect(rest.requests.first.map { $0.body == Array(body.utf8) } == true)
            await client.close()
        }
    }
}

/// A target that keeps every byte it gets and answers each whole request
/// "<path> from <name>", so a test compares what arrived with what was sent.
final class CapturingServer: @unchecked Sendable {
    struct Request: Sendable {
        let headers: [(name: String, value: String)]
        /// Chunk framing taken off.
        let body: [UInt8]

        func values(_ name: String) -> [String] { headers.filter { $0.name.lowercased() == name }.map(\.value) }
    }

    let name: String
    let port: Int
    private let channels: [Channel]
    fileprivate let state: Capture

    fileprivate final class Capture: Sendable {
        let held = Mutex<(bytes: [UInt8], requests: [Request])>(([], []))
    }

    private init(name: String, port: Int, channels: [Channel], state: Capture) {
        (self.name, self.port, self.channels, self.state) = (name, port, channels, state)
    }

    static func start(name: String) async throws -> CapturingServer {
        let state = Capture()
        let channels = try await bindListeners(.bothLoopbacks) {
            ServerBootstrap(group: group).childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(CaptureHandler(name: name, state: state)) }
            }
        }
        return CapturingServer(name: name, port: try #require(channels.first?.localAddress?.port), channels: channels, state: state)
    }

    /// Whole requests, in the order they ended.
    var requests: [Request] { state.held.withLock { $0.requests } }
    /// Every byte so far, a request still arriving included.
    var received: String { state.held.withLock { String(decoding: $0.bytes, as: UTF8.self) } }
    func forget() { state.held.withLock { $0 = ([], []) } }

    func stop() async {
        for channel in channels { try? await channel.close() }
    }
}

private final class CaptureHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer
    let name: String
    let state: CapturingServer.Capture
    var pending: [UInt8] = []

    init(name: String, state: CapturingServer.Capture) {
        self.name = name
        self.state = state
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let bytes = Array(unwrapInboundIn(data).readableBytesView)
        state.held.withLock { $0.bytes += bytes }
        pending += bytes
        while let (request, path) = takeRequest() {
            state.held.withLock { $0.requests.append(request) }
            let text = path + " from " + name
            context.writeAndFlush(wrapOutboundOut(context.channel.allocator.buffer(string:
                "HTTP/1.1 200 OK\r\nContent-Length: \(text.utf8.count)\r\n\r\n" + text)), promise: nil)
        }
    }

    /// The first whole request in `pending`, taken off it.
    private func takeRequest() -> (CapturingServer.Request, path: String)? {
        guard let end = pending.firstRange(of: Array("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: pending[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let headers = lines.dropFirst().compactMap { line -> (name: String, value: String)? in
            line.firstIndex(of: ":").map { (String(line[..<$0]), line[line.index(after: $0)...].trimmingCharacters(in: .whitespaces)) }
        }
        func value(_ name: String) -> String? { headers.first { $0.name.lowercased() == name }?.value }
        var at = end.upperBound
        var body: [UInt8] = []
        if value("transfer-encoding") != nil {
            while true {
                guard let line = pending[at...].firstRange(of: Array("\r\n".utf8)),
                      let size = Int(String(decoding: pending[at..<line.lowerBound], as: UTF8.self), radix: 16),
                      pending.count >= line.upperBound + size + 2 else { return nil }
                body += pending[line.upperBound..<line.upperBound + size]
                at = line.upperBound + size + 2
                if size == 0 { break }
            }
        } else {
            let length = value("content-length").flatMap(Int.init) ?? 0
            guard pending.count >= at + length else { return nil }
            body = Array(pending[at..<at + length])
            at += length
        }
        pending.removeFirst(at)
        return (CapturingServer.Request(headers: headers, body: body), lines[0].split(separator: " ").dropFirst().first.map(String.init) ?? "")
    }
}
