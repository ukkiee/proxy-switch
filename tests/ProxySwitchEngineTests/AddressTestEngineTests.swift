import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// The address test against what a running engine does with the same request:
/// the same rule, the same kind of handling, and the path the target got.
struct AddressTestEngineTests {
    @Test func theTestAnswersWhatTheEngineDoes() async throws {
        let target = try await FakeServer.start(reply: .text("target"))
        var reads = rule("reads", "api.test/v1", .local(port: target.port))
        reads.match = .pattern("api.test/v1", stripPath: true)
        reads.methods = [.GET]
        var writes = rule("writes", "api.test/v1", .local(port: target.port))
        writes.forcedStatus = 500
        writes.methods = [.POST]
        var off = rule("off", "api.test/v1/items", .local(port: target.port))
        off.enabled = false
        let keep = rule("keep", "api.test/keep", .passthrough, headers: [HeaderSetting(name: "X-Test", value: "1")])
        let rules = [off, reads, writes, keep]
        let book = try RuleBook(ConfigFile(rules: rules))
        let cases: [(url: String, method: RuleMethod, preflight: Bool)] = [
            ("http://api.test/v1/items?x=1", .GET, false),
            ("http://api.test/v1/items", .POST, false),
            ("http://api.test/v1/items", .POST, true),
            ("http://api.test/v1/items", .DELETE, false),
            ("http://api.test/other", .GET, false),
            ("http://api.test/keep/a", .GET, false),
            ("http://elsewhere.test/", .GET, false),
        ]
        try await Harness.with(rules) { harness in
            for (index, item) in cases.enumerated() {
                let test = book.test(try #require(RequestURL(string: item.url)), method: item.method, preflight: item.preflight)
                let before = target.requests.count
                let client = try await harness.client()
                let head = item.preflight
                    ? "OPTIONS \(item.url) HTTP/1.1\r\nHost: \(test.url.host)\r\nOrigin: http://app.test\r\nAccess-Control-Request-Method: \(item.method.rawValue)\r\n"
                    : "\(item.method.rawValue) \(item.url) HTTP/1.1\r\nHost: \(test.url.host)\r\n"
                try await client.send(head + "Content-Length: 0\r\nConnection: close\r\n\r\n")
                let record = try #require(try await harness.requests(count: index + 1).last)
                await client.close()
                #expect(record.rule?.id == test.rule.flatMap { test.verdict == .taken ? $0.id : nil }, "\(item)")
                switch test.verdict {
                case .taken:
                    if case .passthrough = test.decision {
                        #expect(record.kind == .passthrough, "\(item)")
                    } else {
                        #expect([.forward, .forced, .forcedBody, .preflight].contains(record.kind), "\(item)")
                    }
                case .noRule: #expect(record.kind == .noMatch, "\(item)")
                case .notRouted: #expect(record.kind == .refused, "\(item)")
                case .undecidable: #expect(record.kind == .undecidable, "\(item)")
                }
                // Where the test says it goes, the target got exactly that path.
                let reached = target.requests.dropFirst(before).map(\.target)
                if let sent = test.sentTo, case .forward = test.decision {
                    let parts = try #require(URLComponents(string: sent))
                    #expect(reached == [parts.percentEncodedPath + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")], "\(item)")
                } else {
                    #expect(reached.isEmpty, "\(item)")
                }
            }
        }
        await target.stop()
    }
}
