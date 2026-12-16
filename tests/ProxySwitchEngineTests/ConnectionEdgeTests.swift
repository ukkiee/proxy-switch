import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import ProxySwitchCore
import Synchronization
import Testing
@testable import ProxySwitchEngine

/// A count a writer task and the test both see.
final class Tally: Sendable {
    private let value = Mutex(0)
    func set(_ count: Int) { value.withLock { $0 = count } }
    var count: Int { value.withLock { $0 } }
}

func until(_ what: String, timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else { throw TestFailure.timedOut(what) }
        try await Task.sleep(for: .milliseconds(5))
    }
}

@Suite struct ConnectionEdgeTests {
    /// Every deadline short, so a test sees each one fire.
    static var quick: EngineOptions {
        var options = EngineOptions()
        options.firstRequestTimeout = .milliseconds(300)
        options.keepAliveIdleTimeout = .milliseconds(300)
        options.responseHeadTimeout = .milliseconds(300)
        options.tlsHandshakeTimeout = .milliseconds(300)
        return options
    }

    @Test func aURLOverTheRegexLimitIsRefusedAndNeverReachesARealServer() async throws {
        let local = try await FakeServer.start(reply: .text("local"))
        let real = try await FakeServer.start(reply: .text("real"))
        var options = EngineOptions()
        options.realServerAddresses = addresses(["long.test:80": real.port])
        let regex = Rule(id: "re", match: .regex(#"http://long[.]test/.*"#, hosts: ["long.test"], stripPrefix: nil), target: .local(port: local.port))
        try await Harness.with([regex], options: options) { harness in
            func url(bytes: Int) -> String {
                let base = "http://long.test/?q="
                return base + String(repeating: "a", count: bytes - base.utf8.count)
            }
            let atLimit = try await harness.client()
            try await atLimit.send("GET \(url(bytes: 8192)) HTTP/1.1\r\nHost: long.test\r\n\r\n")
            try await atLimit.waitFor("hello from local")
            let over = try await harness.client()
            try await over.send("GET \(url(bytes: 8193)) HTTP/1.1\r\nHost: long.test\r\n\r\n")
            let refused = try await over.waitFor("</html>")
            #expect(refused.hasPrefix("HTTP/1.1 414"))
            #expect(refused.contains("8192"))
            #expect(local.requests.count == 1)
            #expect(real.requests.isEmpty)
            let record = try #require(try await harness.requests(count: 2).last)
            #expect(record.status == 414)
            #expect(record.rule?.id == "re")
            #expect(record.failure == "urlTooLongForRegex")
            for client in [atLimit, over] { await client.close() }
        }
        for server in [local, real] { await server.stop() }
    }

    @Test func aPipelinedPOSTKeepsItsBodyWhileTheGETBeforeItIsAnswered() async throws {
        let target = try await FakeServer.start(reply: .echoBody(delay: .milliseconds(200)))
        try await Harness.with([rule("pipe", "pipe.test", .local(port: target.port))]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://pipe.test/first HTTP/1.1\r\nHost: pipe.test\r\n\r\n"
                                  + "POST http://pipe.test/second HTTP/1.1\r\nHost: pipe.test\r\nContent-Length: 5\r\n\r\nhello")
            let both = try await client.waitFor("body=hello")
            let first = try #require(both.range(of: "no body"))
            let second = try #require(both.range(of: "body=hello"))
            #expect(first.upperBound <= second.lowerBound)
            await client.close()
        }
        await target.stop()
    }

    @Test func anUploadWaitsInSocketBuffersWhileTheTargetsTLSIsUnfinished() async throws {
        let stagingCA = try TestCA.make()
        let server = try await StallingTLSServer.start(tls: try stagingCA.serverContext(for: "stall.test"))
        var options = EngineOptions()
        options.realServerAddresses = addresses(["stall.test:443": server.port])
        options.upstreamTrustRoots = .certificates([stagingCA.root])
        let size = 32 * 1024 * 1024
        try await Harness.with([rule("up", "up.test", .remote("https://stall.test"))], options: options) { harness in
            let client = try await harness.client()
            try await client.send("POST http://up.test/upload HTTP/1.1\r\nHost: up.test\r\nContent-Length: \(size)\r\n\r\n")
            let sent = Tally()
            let writer = Task {
                let chunk = [UInt8](repeating: 0x62, count: 64 * 1024)
                var total = 0
                while total < size {
                    try await client.send(bytes: chunk)
                    total += chunk.count
                    sent.set(total)
                }
            }
            try await until("the target accepts") { server.connections == 1 }
            try await Task.sleep(for: .seconds(1))
            let taken = sent.count
            #expect(taken < size / 2, "the engine took \(taken) bytes before TLS was done")
            try await server.release()
            try await writer.value
            try await client.waitFor("ok", timeout: .seconds(20))
            #expect(server.received == size)
            await client.close()
        }
        await server.stop()
    }

    @Test func aClientThatSendsNothingIsClosed() async throws {
        try await Harness.with([rule("i", "idle.test", .local(port: 1))], options: Self.quick) { harness in
            let client = try await harness.client()
            try await client.waitClosed(timeout: .seconds(3))
            #expect(client.text.isEmpty)
        }
    }

    @Test func anIdleKeepAliveConnectionIsClosed() async throws {
        let target = try await FakeServer.start(reply: .text("local"))
        try await Harness.with([rule("k", "keep.test", .local(port: target.port))], options: Self.quick) { harness in
            let client = try await harness.client()
            try await client.send("GET http://keep.test/ HTTP/1.1\r\nHost: keep.test\r\n\r\n")
            try await client.waitFor("hello from local")
            #expect(!client.text.contains("Connection: close"))
            try await client.waitClosed(timeout: .seconds(3))
        }
        await target.stop()
    }

    @Test func aTargetThatNeverAnswersGetsA504() async throws {
        let target = try await FakeServer.start(reply: .silent)
        try await Harness.with([rule("s", "slow.test", .local(port: target.port))], options: Self.quick) { harness in
            let client = try await harness.client()
            try await client.send("GET http://slow.test/ HTTP/1.1\r\nHost: slow.test\r\n\r\n")
            let response = try await client.waitFor("</html>", timeout: .seconds(3))
            #expect(response.hasPrefix("HTTP/1.1 504"))
            #expect(try await harness.requests(count: 1).last?.failure == "noResponse")
            await client.close()
        }
        await target.stop()
    }

    @Test func aTargetWhoseTLSNeverFinishesGetsA502() async throws {
        let stagingCA = try TestCA.make()
        let server = try await StallingTLSServer.start(tls: try stagingCA.serverContext(for: "stall.test"))
        var options = Self.quick
        options.realServerAddresses = addresses(["stall.test:443": server.port])
        options.upstreamTrustRoots = .certificates([stagingCA.root])
        try await Harness.with([rule("t", "tls.test", .remote("https://stall.test"))], options: options) { harness in
            let client = try await harness.client()
            try await client.send("GET http://tls.test/ HTTP/1.1\r\nHost: tls.test\r\n\r\n")
            let response = try await client.waitFor("</html>", timeout: .seconds(3))
            #expect(response.hasPrefix("HTTP/1.1 502"))
            #expect(try await harness.requests(count: 1).last?.failure == "tlsTimeout")
            await client.close()
        }
        await server.stop()
    }

    @Test func streamsAndWebSocketsOutliveTheDeadlines() async throws {
        let events = try await FakeServer.start(reply: .pushedEvents)
        let socket = try await FakeServer.start(reply: .webSocketEcho(greeting: "server-hello"))
        let rules = [rule("e", "events.test", .local(port: events.port)), rule("w", "socket.test", .local(port: socket.port))]
        try await Harness.with(rules, options: Self.quick) { harness in
            let stream = try await harness.client()
            try await stream.send("GET http://events.test/ HTTP/1.1\r\nHost: events.test\r\n\r\n")
            try await stream.waitFor("text/event-stream")
            let ws = try await harness.client()
            try await ws.send("GET http://socket.test/ HTTP/1.1\r\nHost: socket.test\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                              + "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n")
            try await ws.waitFor("server-hello")
            for round in 1...2 {
                try await Task.sleep(for: .milliseconds(700))
                events.push("e\(round)")
                try await stream.waitFor("data: e\(round)")
                try await ws.send("ping-\(round)")
                try await ws.waitFor("ping-\(round)")
            }
            #expect(!stream.isClosed)
            #expect(!ws.isClosed)
            for client in [stream, ws] { await client.close() }
        }
        for server in [events, socket] { await server.stop() }
    }

    @Test func aRefusedWebSocketUpgradeClosesTheConnection() async throws {
        let target = try await FakeServer.start(reply: .status(403))
        try await Harness.with([rule("w", "ws.test", .local(port: target.port))]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://ws.test/socket HTTP/1.1\r\nHost: ws.test\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                                  + "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n")
            let response = try await client.waitFor("status 403")
            #expect(response.hasPrefix("HTTP/1.1 403"))
            #expect(response.contains("Connection: close"))
            try await client.waitClosed(timeout: .seconds(3))
        }
        await target.stop()
    }

    @Test func headAnswersMadeByTheEngineCarryNoBody() async throws {
        try await Harness.with([rule("h", "down.test", .local(port: 1))]) { harness in
            let requests = [
                ("HEAD http://down.test/ HTTP/1.1\r\nHost: down.test\r\nConnection: close\r\n\r\n", "HTTP/1.1 502"),
                ("HEAD /nope HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", "HTTP/1.1 404"),
                ("HEAD \(harness.engine.identity.requestsPath) HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", "HTTP/1.1 405"),
            ]
            for (request, status) in requests {
                let client = try await harness.client()
                try await client.send(request)
                try await client.waitClosed()
                let text = client.text
                #expect(text.hasPrefix(status), "\(text)")
                #expect(text.contains("Content-Length:"))
                #expect(text.hasSuffix("\r\n\r\n"), "a body followed the head: \(text)")
            }
        }
    }

    @Test func expectContinueRelaysTheTargets100AndTheBodyGoesThrough() async throws {
        let target = try await FakeServer.start(reply: .expectContinue)
        try await Harness.with([rule("x", "up.test", .local(port: target.port))]) { harness in
            let client = try await harness.client()
            try await client.send("POST http://up.test/x HTTP/1.1\r\nHost: up.test\r\nExpect: 100-continue\r\nContent-Length: 5\r\n\r\n")
            try await client.waitFor("100 Continue", timeout: .seconds(3))
            try await client.send("hello")
            let response = try await client.waitFor("body=hello")
            #expect(response.hasPrefix("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200"))
            #expect(try await harness.requests(count: 1).last?.status == 200)
            await client.close()
        }
        await target.stop()
    }

    @Test func reloadsRunOneAtATimeSoTheLastFileWins() async throws {
        let ca = try TestCA.make()
        let fs = GatedFileSystem(ConfigFile(rules: [rule("a", "old.test", .local(port: 1))]).encoded())
        let proxy = try ProxyContext(configPath: "/c.json", book: try RuleBook(ConfigFile()), authority: ca.authority,
                                     options: EngineOptions(), identity: .random(), fileSystem: fs, group: MultiThreadedEventLoopGroup.singleton)
        let first = Task.detached { proxy.reload() }
        try await until("the first read") { fs.reads == 1 }
        fs.set(ConfigFile(rules: [rule("b", "new.test", .local(port: 1))]).encoded())
        let second = Task.detached { proxy.reload() }
        // Room for an unserialized second reload to read and apply first.
        try await Task.sleep(for: .milliseconds(200))
        fs.release()
        _ = await first.value
        _ = await second.value
        #expect(proxy.rules.routes(host: "new.test"))
        #expect(!proxy.rules.routes(host: "old.test"))
    }

    @Test func theAdminReloadReadsTheFileOffTheEventLoop() async throws {
        let configPath = try temporaryDirectory() + "/settings.json"
        try writeConfig([rule("r", "r.test", .local(port: 1))], to: configPath)
        let ca = try TestCA.make()
        let fs = LoopNotingFileSystem(LocalFileSystem())
        let engine = try await Engine.start(configPath: configPath, authority: ca.authority, fileSystem: fs)
        let admin = try await TestClient.connect(port: engine.port)
        try await admin.send("POST \(engine.identity.reloadPath) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 0\r\n\r\n")
        try await admin.waitFor("\"reloaded\":true")
        #expect(fs.readsOnALoop == [false, false])
        await admin.close()
        await engine.stop()
    }
}
