import Foundation
import NIOCore
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// Request framing and the resource limits on what clients and targets send.
@Suite struct LimitsTests {
    // The forwarded request carries one framing the engine chose, never the
    // client's own Transfer-Encoding or Content-Length text.
    @Test(arguments: [
        ("POST", "Transfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n"),
        ("GET", "Transfer-Encoding: Chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n"),
    ])
    func aChunkedBodyIsForwardedAsPlainChunked(method: String, rest: String) async throws {
        let target = try await FakeServer.start(reply: .text("local"))
        try await Harness.with([rule("f", "frame.test", .local(port: target.port))]) { harness in
            let client = try await harness.client()
            try await client.send("\(method) http://frame.test/a HTTP/1.1\r\nHost: frame.test\r\n" + rest)
            try await client.waitFor("hello from local /a")
            let request = try #require(target.requests.first)
            #expect(request.headers.filter { $0.name.lowercased() == "transfer-encoding" }.map(\.value) == ["chunked"])
            #expect(!request.hasHeader("Content-Length"))
            await client.close()
        }
        await target.stop()
    }

    /// `printf hello | gzip -n`: the 25 bytes a client compressing its body sends.
    static let gzippedHello: [UInt8] = [
        0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0xcb, 0x48,
        0xcd, 0xc9, 0xc9, 0x07, 0x00, 0x86, 0xa6, 0x10, 0x36, 0x05, 0x00, 0x00, 0x00,
    ]

    // The decoder takes the chunks off and leaves the gzip bytes; forwarding
    // them as plain chunked would hand the target compressed bytes it was
    // never told about.
    @Test func aBodyWithACodingBesidesChunkedIsRefusedWith501() async throws {
        let target = try await FakeServer.start(reply: .echoBody(delay: .zero))
        try await Harness.with([rule("f", "frame.test", .local(port: target.port))]) { harness in
            let client = try await harness.client()
            let size = String(Self.gzippedHello.count, radix: 16)
            var bytes = Array("POST http://frame.test/a HTTP/1.1\r\nHost: frame.test\r\nTransfer-Encoding: gzip, chunked\r\n\r\n\(size)\r\n".utf8)
            bytes += Self.gzippedHello + Array("\r\n0\r\n\r\n".utf8)
            try await client.send(bytes: bytes)
            try await client.waitClosed(timeout: .seconds(3))
            #expect(client.text.hasPrefix("HTTP/1.1 501"))
            #expect(target.requests.isEmpty)
            let record = try #require(try await harness.requests(count: 1).last)
            #expect(record.status == 501)
            #expect(record.failure == "unsupportedTransferCoding")
        }
        await target.stop()
    }

    @Test func aBodyWithALengthIsForwardedWithThatLengthOnly() async throws {
        let target = try await FakeServer.start(reply: .text("local"))
        try await Harness.with([rule("f", "frame.test", .local(port: target.port))]) { harness in
            let client = try await harness.client()
            try await client.send("POST http://frame.test/a HTTP/1.1\r\nHost: frame.test\r\nContent-Length: 5\r\n\r\nhello")
            try await client.waitFor("hello from local /a")
            let request = try #require(target.requests.first)
            #expect(request.headers.filter { $0.name.lowercased() == "content-length" }.map(\.value) == ["5"])
            #expect(!request.hasHeader("Transfer-Encoding"))
            await client.close()
        }
        await target.stop()
    }

    @Test func aTargetSendingInformationalHeadsWithoutEndGetsCutOff() async throws {
        let target = try await FakeServer.start(reply: .informational(200))
        var options = EngineOptions()
        options.maxInformationalResponses = 3
        try await Harness.with([rule("i", "hints.test", .local(port: target.port))], options: options) { harness in
            let client = try await harness.client()
            try await client.send("GET http://hints.test/ HTTP/1.1\r\nHost: hints.test\r\n\r\n")
            let response = try await client.waitFor("HTTP/1.1 502", timeout: .seconds(3))
            #expect(response.components(separatedBy: "HTTP/1.1 103").count - 1 == 3)
            #expect(try await harness.requests(count: 1).last?.failure == "tooManyInformational")
            await client.close()
        }
        await target.stop()
    }

    @Test func aRequestBodyThatStopsArrivingTimesOut() async throws {
        let target = try await FakeServer.start(reply: .silent)
        var options = EngineOptions()
        options.requestBodyIdleTimeout = .milliseconds(200)
        try await Harness.with([rule("s", "slow.test", .local(port: target.port))], options: options) { harness in
            let client = try await harness.client()
            try await client.send("POST http://slow.test/up HTTP/1.1\r\nHost: slow.test\r\nContent-Length: 100\r\n\r\nabc")
            try await client.waitClosed(timeout: .seconds(3))
            #expect(client.text.hasPrefix("HTTP/1.1 408"))
            #expect(try await harness.requests(count: 1).last?.failure == "requestBodyTimeout")
        }
        await target.stop()
    }

    // Reads held back for the target's TLS handshake are not the client's
    // silence: the deadline counts only the time the engine was reading.
    @Test func timeSpentWithReadsHeldDoesNotCountAgainstTheBody() async throws {
        let stagingCA = try TestCA.make()
        let server = try await StallingTLSServer.start(tls: try stagingCA.serverContext(for: "stall.test"))
        var options = EngineOptions()
        options.requestBodyIdleTimeout = .seconds(1)
        options.tlsHandshakeTimeout = .seconds(10)
        options.realServerAddresses = addresses(["stall.test:443": server.port])
        options.upstreamTrustRoots = .certificates([stagingCA.root])
        try await Harness.with([rule("u", "upload.test", .remote("https://stall.test"))], options: options) { harness in
            let client = try await harness.client()
            try await client.send("POST http://upload.test/up HTTP/1.1\r\nHost: upload.test\r\nContent-Length: 5\r\n\r\nhe")
            try await Task.sleep(for: .milliseconds(750))
            try await server.release()
            for _ in 0..<100 where server.received < 2 { try await Task.sleep(for: .milliseconds(10)) }
            #expect(server.received == 2)
            // Past the one second from "he", but well inside it counting only
            // the time since reads resumed.
            try await Task.sleep(for: .milliseconds(400))
            #expect(!client.text.contains("408"))
            try await client.send("llo")
            let response = try await client.waitFor("\r\n\r\n", timeout: .seconds(3))
            #expect(response.hasPrefix("HTTP/1.1 200"))
            #expect(server.received == 5)
            await client.close()
        }
        await server.stop()
    }

    // Streams filling the limit leave room for the engine's own paths: the
    // reach check after a wake must get through, or the Controller stops the
    // engine and cuts the very streams that filled it.
    @Test func streamsAtTheLimitLeaveRoomForThePACFileAndTheReachCheck() async throws {
        let events = try await FakeServer.start(reply: .pushedEvents)
        var options = EngineOptions()
        options.maxClientConnections = 2
        try await Harness.with([rule("e", "events.test", .local(port: events.port))], options: options) { harness in
            var streams: [TestClient] = []
            for _ in 0..<2 {
                let stream = try await harness.client()
                try await stream.send("GET http://events.test/ HTTP/1.1\r\nHost: events.test\r\n\r\n")
                try await stream.waitFor("text/event-stream")
                streams.append(stream)
            }
            let pac = try await harness.client()
            try await pac.send("GET \(harness.engine.identity.pacPath) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            try await pac.waitFor("FindProxyForURL")
            let reach = try await harness.client()
            try await reach.send("GET http://events.test\(harness.engine.identity.verifyPath) HTTP/1.1\r\nHost: events.test\r\n\r\n")
            try await reach.waitFor(harness.engine.identity.engineID)
            #expect(reach.text.hasPrefix("HTTP/1.1 200"))
            // A spare slot does not carry an ordinary request.
            let extra = try await harness.client()
            try await extra.send("GET http://events.test/ HTTP/1.1\r\nHost: events.test\r\n\r\n")
            try await extra.waitClosed(timeout: .seconds(3))
            #expect(extra.text.isEmpty)
            events.push("still-here")
            for stream in streams {
                try await stream.waitFor("data: still-here")
                #expect(!stream.isClosed)
                await stream.close()
            }
            for client in [pac, reach] { await client.close() }
        }
        await events.stop()
    }

    @Test func connectionsOverTheLimitAreClosedAndAFreedSlotIsReused() async throws {
        var options = EngineOptions()
        options.maxClientConnections = 2
        options.reservedConnections = 0
        try await Harness.with([rule("c", "cap.test", .local(port: 1))], options: options) { harness in
            let request = "GET \(harness.engine.identity.pacPath) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
            // Each answered before the next connects: the two event loops may
            // otherwise set connections up in a different order than they came.
            let first = try await harness.client()
            try await first.send(request)
            try await first.waitFor("FindProxyForURL")
            let second = try await harness.client()
            try await second.send(request)
            try await second.waitFor("FindProxyForURL")
            // A connection closed on arrival can also fail its connect with a
            // reset, when the close lands before the connect is finished.
            if let third = try? await harness.client() {
                try await third.waitClosed(timeout: .seconds(3))
                #expect(third.text.isEmpty)
            }
            #expect(!second.isClosed)
            await first.close()
            var served = false
            for _ in 0..<50 where !served {
                guard let next = try? await harness.client() else { continue }
                try? await next.send(request)
                served = (try? await next.waitFor("FindProxyForURL", timeout: .milliseconds(200))) != nil
                await next.close()
            }
            #expect(served)
            await second.close()
        }
    }
}
