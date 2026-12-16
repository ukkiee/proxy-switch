import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// Rules split by method on one host, through a running engine.
extension ForcedBodyEngineTests {
    @Test func readsReachTheTargetWhileWritesGetTheForcedAnswerAndItsPreflight() async throws {
        let target = try await FakeServer.start(reply: .text("from target"))
        let page = rule("page", "app.test", .local(port: 1))
        var writes = apiRule(port: target.port, id: "writes", status: 500, body: #"{"error":"save failed"}"#, cors: true)
        writes.methods = [.POST]
        var reads = rule("reads", "api.test", .local(port: target.port))
        reads.methods = [.GET]
        try await Harness.with([page, writes, reads]) { harness in
            let client = try await harness.client()
            try await client.send("GET http://api.test/v1 HTTP/1.1\r\nHost: api.test\r\n\r\n")
            #expect(head(try await client.waitFor("from target")).first == "HTTP/1.1 200 OK")
            client.clear()
            try await client.send("OPTIONS http://api.test/v1 HTTP/1.1\r\nHost: api.test\r\nOrigin: http://app.test\r\n"
                + "Access-Control-Request-Method: POST\r\n\r\n")
            let preflight = head(try await client.waitFor("\r\n\r\n"))
            #expect(preflight.first == "HTTP/1.1 204 No Content")
            #expect(values("Access-Control-Allow-Methods", in: preflight) == ["POST"])
            client.clear()
            try await client.send("POST http://api.test/v1 HTTP/1.1\r\nHost: api.test\r\nOrigin: http://app.test\r\nContent-Length: 2\r\n\r\n{}")
            let text = try await client.waitFor("save failed")
            #expect(head(text).first == "HTTP/1.1 500 Internal Server Error")
            client.clear()
            // Neither rule takes DELETE: it goes to the host it names, as an unmatched request does.
            try await client.send("DELETE http://api.test/v1 HTTP/1.1\r\nHost: api.test\r\n\r\n")
            let records = try await harness.requests(count: 4)
            #expect(records.map(\.kind) == [.forward, .preflight, .forcedBody, .noMatch])
            #expect(records.map(\.rule?.id) == ["reads", "writes", "writes", nil])
            #expect(target.requests.map(\.requestLine) == ["GET /v1 HTTP/1.1"])
            // A rule the method passed over took nothing: the GET counts only for
            // reads, the DELETE for neither; the preflight counts for the rule its
            // asked method chose.
            #expect(harness.engine.ruleHits().mapValues(\.count) == ["reads": 1, "writes": 2])
            await client.close()
        }
        await target.stop()
    }
}
