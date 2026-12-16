import Foundation
import NIOCore
import NIOSSL
import ProxySwitchCore
import Synchronization
import Testing
@testable import ProxySwitchEngine

@Suite struct EngineTests {
    // (a)
    @Test func plainHTTPGoesToTheLocalTargetWithHostRewritten() async throws {
        let target = try await FakeServer.start(reply: .text("local"))
        try await Harness.with([rule("a", "plain.test", .local(port: target.port))]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://plain.test/hello?x=1 HTTP/1.1\r\nHost: plain.test\r\nProxy-Connection: keep-alive\r\n\r\n")
            let response = try await client.waitFor("hello from local")
            #expect(response.hasPrefix("HTTP/1.1 200"))
            let request = try #require(target.requests.first)
            #expect(request.target == "/hello?x=1")
            #expect(request.header("Host") == "localhost:\(target.port)")
            #expect(!request.hasHeader("Proxy-Connection"))
            #expect(!request.headers.contains { $0.name.lowercased().hasPrefix("x-forwarded") })
            await client.close()
        }
        await target.stop()
    }

    // (b)
    @Test func httpsRuleHostIsOpenedWithTheEngineCAAndReachesTheTarget() async throws {
        let target = try await FakeServer.start(reply: .text("local"))
        try await Harness.with([rule("b", "secure.test", .local(port: target.port))]) { harness in
            let client = try await harness.tlsClient(host: "secure.test")
            try await client.send("GET /page?q=2 HTTP/1.1\r\nHost: secure.test\r\n\r\n")
            let response = try await client.waitFor("hello from local")
            #expect(response.hasPrefix("HTTP/1.1 200"))
            let request = try #require(target.requests.first)
            #expect(request.target == "/page?q=2")
            #expect(request.header("Host") == "localhost:\(target.port)")
            await client.close()
        }
        await target.stop()
    }

    // (c)
    @Test(arguments: [false, true])
    func webSocketEchoesBothWaysWithOriginRewritten(secure: Bool) async throws {
        let target = try await FakeServer.start(reply: .webSocketEcho(greeting: "server-hello"))
        try await Harness.with([rule("c", "ws.test", .local(port: target.port), rewriteOrigin: true)]) { harness in
            let client: TestClient
            let upgrade = "Host: ws.test\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nOrigin: \(secure ? "https" : "http")://ws.test\r\n"
                + "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"
            if secure {
                client = try await harness.tlsClient(host: "ws.test")
                try await client.send("GET /socket?token=abc HTTP/1.1\r\n" + upgrade)
            } else {
                client = try await harness.client()
                try await client.send("GET http://ws.test/socket?token=abc HTTP/1.1\r\n" + upgrade)
            }
            let response = try await client.waitFor("server-hello")
            #expect(response.hasPrefix("HTTP/1.1 101"))
            try await client.send("ping-1")
            try await client.waitFor("ping-1")
            try await client.send("ping-2")
            try await client.waitFor("ping-2")
            let request = try #require(target.requests.first)
            #expect(request.target == "/socket?token=abc")
            #expect(request.header("Origin") == "http://localhost:\(target.port)")
            #expect(request.header("Upgrade") == "websocket")
            #expect(request.header("Connection") == "Upgrade")
            await client.close()
        }
        await target.stop()
    }

    // (d)
    @Test func serverSentEventsArriveAsTheyAreSent() async throws {
        let target = try await FakeServer.start(reply: .pushedEvents)
        try await Harness.with([rule("d", "sse.test", .local(port: target.port))]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://sse.test/stream HTTP/1.1\r\nHost: sse.test\r\nAccept: text/event-stream\r\n\r\n")
            try await client.waitFor("text/event-stream")
            // The next event is sent only once the one before reached the
            // client, so a proxy that held events back never gets past one.
            for event in ["one", "two", "three"] {
                target.push(event)
                try await client.waitFor("data: \(event)\n\n")
            }
            #expect(!client.isClosed)
            await client.close()
        }
        await target.stop()
    }

    // (e)
    @Test func aLocalTargetThatIsDownGetsTheErrorPage() async throws {
        // Port 1 has no listener on a Mac and cannot get one without root.
        try await Harness.with([rule("e", "down.test", .local(port: 1))]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://down.test/?t=querysecret HTTP/1.1\r\nHost: evil.test\r\nCookie: s=cookiesecret\r\nAuthorization: Bearer tokensecret\r\n\r\n")
            let response = try await client.waitFor("</html>")
            #expect(response.hasPrefix("HTTP/1.1 502"))
            #expect(response.contains("Proxy Switch"))
            #expect(response.contains("http://localhost:1"))
            #expect(response.contains("::1, 127.0.0.1"))
            // Drawn in the site's origin: no script, and a policy that would stop one.
            #expect(!response.contains("<script"))
            #expect(response.contains("\r\nContent-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'\r\n"))
            #expect(response.contains("\r\nX-Content-Type-Options: nosniff\r\n"))
            // Nothing the request carried, and nothing of the engine's own, comes back.
            for leak in ["querysecret", "cookiesecret", "tokensecret", "evil.test", harness.engine.identity.engineID, harness.engine.identity.pacPath, harness.configPath] {
                #expect(!response.contains(leak), "\(leak)")
            }
            let record = try #require(try await harness.requests(count: 1).last)
            #expect(record.status == 502)
            #expect(record.failure == "connectFailed")
            await client.close()
        }
    }

    // (f)
    @Test(arguments: ["::1", "127.0.0.1"])
    func aLocalTargetOnEitherLoopbackIsReached(host: String) async throws {
        let target = try await FakeServer.start(on: .only(host), reply: .text(host))
        try await Harness.with([rule("f", "family.test", .local(port: target.port))]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://family.test/ HTTP/1.1\r\nHost: family.test\r\n\r\n")
            try await client.waitFor("hello from \(host)")
            #expect(target.requests.count == 1)
            await client.close()
        }
        await target.stop()
    }

    // A fake server holds [::1] at its own port, so no other listener there
    // answers in its place (`Listen.bothLoopbacks`).
    @Test func aFakeServerHoldsBothLoopbacksOnOnePort() async throws {
        let target = try await FakeServer.start(reply: .text("both"))
        let ipv6Missing = fakeListeners.withLock { $0.ipv6Missing }
        let bound = target.channels.compactMap { $0.localAddress.flatMap { address in address.ipAddress.map { ($0, address.port) } } }
        #expect(Set(bound.map(\.0)) == (ipv6Missing == nil ? ["127.0.0.1", "::1"] : ["127.0.0.1"]), "\(ipv6Missing ?? "")")
        #expect(bound.allSatisfy { $0.1 == target.port })
        await target.stop()
    }

    // (g)
    @Test func noMatchAndPassthroughGoToTheRealServerUnchanged() async throws {
        let realCA = try TestCA.make()
        let secureReal = try await FakeServer.start(tls: try realCA.serverContext(for: "real.test"), reply: .text("real-https"))
        let plainReal = try await FakeServer.start(reply: .text("real-http"))
        let local = try await FakeServer.start(reply: .text("local"))
        var options = EngineOptions()
        options.realServerAddresses = addresses(["real.test:443": secureReal.port, "real.test:80": plainReal.port])
        options.upstreamTrustRoots = .certificates([realCA.root])
        let rules = [rule("keep", "real.test/keep", .passthrough), rule("app", "real.test/app", .local(port: local.port))]
        try await Harness.with(rules, options: options) { harness in
            let noMatch = try await harness.tlsClient(host: "real.test")
            try await noMatch.send("GET /other?z=9 HTTP/1.1\r\nHost: real.test\r\nOrigin: https://real.test\r\n\r\n")
            try await noMatch.waitFor("hello from real-https /other?z=9")
            let passthrough = try await harness.tlsClient(host: "real.test")
            try await passthrough.send("GET /keep/x HTTP/1.1\r\nHost: real.test\r\n\r\n")
            try await passthrough.waitFor("hello from real-https /keep/x")
            #expect(secureReal.requests.allSatisfy { $0.header("Host") == "real.test" })
            #expect(secureReal.requests.first?.header("Origin") == "https://real.test")

            let plain = try await harness.client()
            try await plain.send("GET http://real.test/other HTTP/1.1\r\nHost: real.test\r\n\r\n")
            try await plain.waitFor("hello from real-http /other")
            #expect(plainReal.requests.first?.header("Host") == "real.test")
            #expect(local.requests.isEmpty)

            let kinds = try await harness.requests(count: 3).map(\.kind)
            #expect(kinds == [.noMatch, .passthrough, .noMatch])
            for client in [noMatch, passthrough, plain] { await client.close() }
        }
        for server in [secureReal, plainReal, local] { await server.stop() }
    }

    @Test func aRemoteTargetIsReachedOverVerifiedTLSWithItsOwnHost() async throws {
        let stagingCA = try TestCA.make()
        let staging = try await FakeServer.start(tls: try stagingCA.serverContext(for: "staging.test"), reply: .text("staging"))
        var options = EngineOptions()
        options.realServerAddresses = addresses(["staging.test:443": staging.port])
        options.upstreamTrustRoots = .certificates([stagingCA.root])
        try await Harness.with([rule("r", "app.test", .remote("https://staging.test"))], options: options) { harness in
            let client = try await harness.tlsClient(host: "app.test")
            try await client.send("GET /api?v=1 HTTP/1.1\r\nHost: app.test\r\n\r\n")
            try await client.waitFor("hello from staging /api?v=1")
            #expect(staging.requests.first?.header("Host") == "staging.test")
            await client.close()
        }
        await staging.stop()
    }

    @Test func plainHTTPInsideACONNECTIsReadWithoutTLS() async throws {
        let target = try await FakeServer.start(reply: .text("local"))
        try await Harness.with([rule("t", "tunnel.test", .local(port: target.port))]) { harness in
            let client = try await harness.client()
            try await client.send("CONNECT tunnel.test:80 HTTP/1.1\r\nHost: tunnel.test:80\r\n\r\n")
            try await client.waitFor("\r\n\r\n")
            client.clear()
            try await client.send("GET /inside HTTP/1.1\r\nHost: tunnel.test\r\n\r\n")
            try await client.waitFor("hello from local /inside")
            #expect(try await harness.requests(count: 1).last?.url == "http://tunnel.test/inside")
            await client.close()
        }
        await target.stop()
    }

    // (g) The real server's certificate is still checked.
    @Test func aRealServerWithAnUntrustedCertificateIsRefused() async throws {
        let strangerCA = try TestCA.make()
        let real = try await FakeServer.start(tls: try strangerCA.serverContext(for: "real.test"), reply: .text("stranger"))
        var options = EngineOptions()
        options.realServerAddresses = addresses(["real.test:443": real.port])
        try await Harness.with([rule("app", "real.test/app", .local(port: 1))], options: options) { harness in
            let client = try await harness.tlsClient(host: "real.test")
            try await client.send("GET /other HTTP/1.1\r\nHost: real.test\r\n\r\n")
            let response = try await client.waitFor("</html>")
            #expect(response.hasPrefix("HTTP/1.1 502"))
            #expect(!response.contains("hello from stranger"))
            #expect(try await harness.requests(count: 1).last?.failure == "tlsFailed")
            await client.close()
        }
        await real.stop()
    }

    // (h)
    @Test func aPassthroughRuleWithHeadersSetsThem() async throws {
        let real = try await FakeServer.start(reply: .text("real"))
        var options = EngineOptions()
        options.realServerAddresses = addresses(["hdr.test:80": real.port])
        let rules = [rule("h", "hdr.test", .passthrough, rewriteOrigin: true, headers: [HeaderSetting(name: "X-Debug", value: "1")])]
        try await Harness.with(rules, options: options) { harness in
            #expect(harness.engine.rules.routes(host: "hdr.test"))
            let client = try await harness.client()
            try await client.send("GET http://hdr.test/x HTTP/1.1\r\nHost: hdr.test\r\nOrigin: http://hdr.test\r\nX-Debug: 0\r\n\r\n")
            try await client.waitFor("hello from real /x")
            let request = try #require(real.requests.first)
            #expect(request.header("X-Debug") == "1")
            #expect(request.headers.filter { $0.name.lowercased() == "x-debug" }.count == 1)
            #expect(request.header("Host") == "hdr.test")
            #expect(request.header("Origin") == "http://hdr.test")
            await client.close()
        }
        await real.stop()
    }

    /// The rules file's language is what the engine's words follow, from
    /// start and again on every reload. Watched through the option: the
    /// process-wide pick it sets by default is shared with every test running
    /// beside this one, and each engine start there sets it too.
    @Test func theRulesFilesLanguageIsFollowedOnStartAndOnReload() async throws {
        let followed = LanguagesFollowed()
        var options = EngineOptions()
        options.followLanguage = { followed.add($0) }
        let configPath = try temporaryDirectory() + "/settings.json"
        try ConfigFile(language: .english).encoded().write(to: URL(fileURLWithPath: configPath))
        let ca = try TestCA.make()
        let engine = try await Engine.start(configPath: configPath, authority: ca.authority, options: options)
        #expect(followed.all == [.english])
        try ConfigFile(language: .korean).encoded().write(to: URL(fileURLWithPath: configPath))
        if case .failure(let failure) = engine.reload() { Issue.record("reload failed: \(failure)") }
        #expect(followed.all == [.english, .korean])
        await engine.stop()
    }

    // (i) The engine's port is reachable by every local account and process:
    // it serves only the hosts the rules route, never as an open proxy.
    @Test func aCONNECTOrPlainRequestOutsideTheRuleHostsIsRefused() async throws {
        let real = try await FakeServer.start(reply: .text("outside"))
        var options = EngineOptions()
        options.realServerAddresses = addresses(["outside.test:443": real.port, "outside.test:80": real.port])
        try await Harness.with([rule("x", "inside.test", .local(port: 1))], options: options) { harness in
            let connect = try await harness.client()
            try await connect.send("CONNECT outside.test:443 HTTP/1.1\r\nHost: outside.test:443\r\n\r\n")
            let refused = try await connect.waitFor("\r\n\r\n")
            #expect(refused.hasPrefix("HTTP/1.1 403"))
            let record = try #require(try await harness.requests(count: 1).last)
            #expect(record.kind.rawValue == "refused")
            #expect(record.method == "CONNECT")
            #expect(record.status == 403)

            let ipv6 = try await harness.client()
            try await ipv6.send("CONNECT [::1]:443 HTTP/1.1\r\nHost: [::1]:443\r\n\r\n")
            #expect(try await ipv6.waitFor("\r\n\r\n").hasPrefix("HTTP/1.1 403"))

            let plain = try await harness.client()
            try await plain.send("GET http://outside.test/t HTTP/1.1\r\nHost: outside.test\r\n\r\n")
            #expect(try await plain.waitFor("\r\n\r\n").hasPrefix("HTTP/1.1 403"))
            #expect(try await harness.requests(count: 3).last?.kind.rawValue == "refused")
            #expect(real.requests.isEmpty)
            for client in [connect, ipv6, plain] { await client.close() }
        }
        await real.stop()
    }

    // (j)
    @Test func aClientHelloOnTheProxyPortIsClosedWithoutAnswer() async throws {
        try await Harness.with([rule("x", "inside.test", .local(port: 1))]) { harness in
            let client = try await harness.client()
            try await client.send(bytes: [0x16, 0x03, 0x01, 0x00, 0x05, 0x01, 0x00, 0x00, 0x01, 0x00])
            try await client.waitClosed()
            #expect(client.text.isEmpty)
        }
    }

    // (k)
    @Test func servesThePACFileAndTheReachCheck() async throws {
        let target = try await FakeServer.start(reply: .text("local"))
        try await Harness.with([rule("k", "pac.test", .local(port: target.port))]) { harness in
            let identity = harness.engine.identity
            let pac = try await harness.client()
            try await pac.send("GET \(identity.pacPath) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            let script = try await pac.waitFor("}\n")
            #expect(script.hasPrefix("HTTP/1.1 200"))
            #expect(script.contains("application/x-ns-proxy-autoconfig"))
            #expect(script.contains("PROXY 127.0.0.1:\(harness.engine.port)"))
            #expect(script.contains("\"pac.test\""))
            #expect(harness.engine.pacURL == "http://127.0.0.1:\(harness.engine.port)\(identity.pacPath)")

            let wrong = try await harness.client()
            try await wrong.send("GET /0000.pac HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            #expect(try await wrong.waitFor("not found").hasPrefix("HTTP/1.1 404"))

            let plainCheck = try await harness.client()
            try await plainCheck.send("GET http://pac.test\(identity.verifyPath) HTTP/1.1\r\nHost: pac.test\r\n\r\n")
            #expect(try await plainCheck.waitFor(identity.engineID).hasPrefix("HTTP/1.1 200"))

            let secureCheck = try await harness.tlsClient(host: "pac.test")
            try await secureCheck.send("GET \(identity.verifyPath) HTTP/1.1\r\nHost: pac.test\r\n\r\n")
            #expect(try await secureCheck.waitFor(identity.engineID).hasPrefix("HTTP/1.1 200"))
            #expect(target.requests.isEmpty)
            #expect(try await harness.requests(count: 2).map(\.kind) == [.engine, .engine])
            for client in [pac, wrong, plainCheck, secureCheck] { await client.close() }
        }
        await target.stop()
    }

    // (l)
    @Test func theRequestListKeepsNoHeaderValuesBodiesOrQueries() async throws {
        let target = try await FakeServer.start(reply: .text("local"))
        try await Harness.with([rule("l", "log.test", .local(port: target.port))]) { harness in
            let client = try await harness.client()
            try await client.send("POST http://log.test/submit?token=q-secret HTTP/1.1\r\nHost: log.test\r\nAuthorization: Bearer h-secret\r\n"
                                  + "Content-Length: 13\r\n\r\nbody-b-secret")
            try await client.waitFor("hello from local")
            let admin = try await harness.client()
            try await admin.send("GET \(harness.engine.identity.requestsPath) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            let listing = try await admin.waitFor("]}")
            #expect(listing.contains("http://log.test/submit"))
            #expect(listing.contains("\"rule\":{\"id\":\"l\"}"))
            #expect(listing.contains("\"status\":200"))
            for secret in ["q-secret", "h-secret", "b-secret"] { #expect(!listing.contains(secret)) }
            for client in [client, admin] { await client.close() }
        }
        await target.stop()
    }

    @Test func deleteOnTheRequestPathClearsTheList() async throws {
        let target = try await FakeServer.start(reply: .text("local"))
        try await Harness.with([rule("l", "log.test", .local(port: target.port))]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://log.test/one HTTP/1.1\r\nHost: log.test\r\n\r\n")
            try await client.waitFor("hello from local")
            #expect(try await harness.requests(count: 1).map(\.sequence) == [1])
            let admin = try await harness.client()
            try await admin.send("DELETE \(harness.engine.identity.requestsPath) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 0\r\n\r\n")
            #expect(try await admin.waitFor("]}").hasPrefix("HTTP/1.1 200"))
            #expect(harness.engine.recentRequests().isEmpty)
            await client.close()
            let again = try await harness.client()
            try await again.send("GET http://log.test/two HTTP/1.1\r\nHost: log.test\r\n\r\n")
            try await again.waitFor("hello from local")
            let after = try await harness.requests(count: 1)
            #expect(after.map(\.url) == ["http://log.test/two"])
            #expect(after.map(\.sequence) == [2])
            for client in [again, admin] { await client.close() }
        }
        await target.stop()
    }

    // (m)
    @Test func aBadSettingsFileOnReloadKeepsTheRunningRules() async throws {
        try await Harness.with([rule("m", "keep.test", .local(port: 1))]) { harness in
            try Data("{ not json".utf8).write(to: URL(fileURLWithPath: harness.configPath))
            let admin = try await harness.client()
            try await admin.send("POST \(harness.engine.identity.reloadPath) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 0\r\n\r\n")
            let refused = try await admin.waitFor("\"reloaded\":false}")
            #expect(refused.hasPrefix("HTTP/1.1 422"))
            #expect(refused.contains("\"kind\":\"configInvalid\""))
            #expect(harness.engine.rules.routes(host: "keep.test"))

            try writeConfig([rule("n", "next.test", .local(port: 1))], to: harness.configPath)
            guard case .success = harness.engine.reload() else {
                Issue.record("a valid file should load")
                return
            }
            #expect(!harness.engine.rules.routes(host: "keep.test"))
            #expect(harness.engine.rules.routes(host: "next.test"))
            await admin.close()
        }
    }

    // A client that does not read must stop the engine from reading the
    // target, so a large body waits in socket buffers instead of engine memory.
    @Test func aClientThatStopsReadingStopsTheUpstream() async throws {
        let size = 64 * 1024 * 1024
        let target = try await FakeServer.start(reply: .bulk(size))
        try await Harness.with([rule("p", "bulk.test", .local(port: target.port))]) { harness in
            let client = try await TestClient.connect(port: harness.engine.port, autoRead: false)
            try await client.send("GET http://bulk.test/big HTTP/1.1\r\nHost: bulk.test\r\n\r\n")
            // Progress first, then a count that holds still while nobody reads.
            var last = -1
            var steady = 0
            let stallDeadline = ContinuousClock.now + .seconds(10)
            while steady < 3, ContinuousClock.now < stallDeadline {
                try await Task.sleep(for: .milliseconds(200))
                let now = target.bulkWritten
                steady = now > 0 && now == last ? steady + 1 : 0
                last = now
            }
            let stalled = target.bulkWritten
            #expect(steady == 3, "the target never stopped writing")
            #expect(stalled > 0)
            #expect(stalled < size / 4, "the target wrote \(stalled) bytes while nobody read")
            try await client.channel.setOption(ChannelOptions.autoRead, value: true).get()
            client.channel.read()
            let deadline = ContinuousClock.now + .seconds(20)
            while client.byteCount < size, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let head = try #require(client.text.range(of: "\r\n\r\n"))
            let headBytes = client.text[..<head.upperBound].utf8.count
            #expect(target.bulkWritten == size)
            #expect(client.byteCount - headBytes == size)
            #expect(client.text.hasPrefix("HTTP/1.1 200"))
            #expect(client.text.contains("Content-Length: \(size)"))
            await client.close()
        }
        await target.stop()
    }

    @Test func aMalformedRequestGetsA400AndTheEngineKeepsServing() async throws {
        let target = try await FakeServer.start(reply: .text("local"))
        try await Harness.with([rule("z", "ok.test", .local(port: target.port))]) { harness in
            let bad = try await harness.client()
            try await bad.send("GARBAGE\u{0}\u{1} nonsense\r\n\r\n")
            try await bad.waitClosed()
            #expect(bad.text.hasPrefix("HTTP/1.1 400 "), "\(bad.text)")
            let good = try await harness.client()
            try await good.send("GET http://ok.test/ HTTP/1.1\r\nHost: ok.test\r\n\r\n")
            try await good.waitFor("hello from local")
            await good.close()
        }
        await target.stop()
    }
}

final class LanguagesFollowed: Sendable {
    private let choices = Mutex<[LanguageChoice]>([])
    var all: [LanguageChoice] { choices.withLock { $0 } }
    func add(_ choice: LanguageChoice) { choices.withLock { $0.append(choice) } }
}
