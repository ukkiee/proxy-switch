import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// The address test against what a running engine does with the same request:
/// the same rule, the same kind of handling and status, and the path the target got.
struct AddressTestEngineTests {
    @Test func theTestAnswersWhatTheEngineDoes() async throws {
        let target = try await FakeServer.start(reply: .text("target"))
        var reads = rule("reads", "api.test/v1", .local(port: target.port))
        reads.match = .pattern("api.test/v1", stripPath: true)
        reads.methods = [.GET]
        var writes = rule("writes", "api.test/v1", .local(port: target.port))
        writes.forcedStatus = 500
        writes.methods = [.POST]
        // A preflight to a CORS rule: the engine's 204 for a rule-host page,
        // the forced answer or the target for any other.
        var corsForced = rule("corsForced", "api.test/v2", .local(port: target.port))
        corsForced.cors = true
        corsForced.forcedStatus = 503
        corsForced.forcedBody = #"{"error":"down"}"#
        var corsTarget = rule("corsTarget", "api.test/v3", .local(port: target.port))
        corsTarget.cors = true
        var off = rule("off", "api.test/v1/items", .local(port: target.port))
        off.enabled = false
        let keep = rule("keep", "api.test/keep", .passthrough, headers: [HeaderSetting(name: "X-Test", value: "1")])
        // A GET's name is in its address, so the test and the engine both know it.
        var named = rule("named", "api.test/graphql", .local(port: target.port))
        named.graphQLOperations = ["GetUser"]
        let rules = [off, reads, writes, corsForced, corsTarget, keep, named]
        let book = try RuleBook(ConfigFile(rules: rules))
        let ruleHost = "http://api.test", elsewhere = "http://app.test"
        let cases: [(url: String, method: RuleMethod, preflightFrom: String?)] = [
            ("http://api.test/v1/items?x=1", .GET, nil),
            ("http://api.test/v1/items", .POST, nil),
            ("http://api.test/v1/items", .POST, elsewhere),
            ("http://api.test/v1/items", .POST, ruleHost),
            ("http://api.test/v1/items", .GET, ruleHost),
            ("http://api.test/v2/save", .POST, ruleHost),
            ("http://api.test/v2/save", .POST, elsewhere),
            ("http://api.test/v2/save", .POST, nil),
            ("http://api.test/v3/items", .PUT, ruleHost),
            ("http://api.test/v3/items", .PUT, elsewhere),
            ("http://api.test/v1/items", .DELETE, nil),
            ("http://api.test/other", .GET, nil),
            ("http://api.test/keep/a", .GET, nil),
            ("http://elsewhere.test/", .GET, nil),
            ("http://api.test/graphql?operationName=GetUser", .GET, nil),
            ("http://api.test/graphql?operationName=GetCart", .GET, nil),
            ("http://api.test/graphql", .POST, ruleHost),
        ]
        try await Harness.with(rules) { harness in
            for (index, item) in cases.enumerated() {
                let test = book.test(try #require(RequestURL(string: item.url)), method: item.method, preflight: item.preflightFrom != nil)
                let before = target.requests.count
                let client = try await harness.client()
                let head = item.preflightFrom.map { origin in
                    "OPTIONS \(item.url) HTTP/1.1\r\nHost: \(test.url.host)\r\nOrigin: \(origin)\r\nAccess-Control-Request-Method: \(item.method.rawValue)\r\n"
                } ?? "\(item.method.rawValue) \(item.url) HTTP/1.1\r\nHost: \(test.url.host)\r\n"
                try await client.send(head + "Content-Length: 0\r\nConnection: close\r\n\r\n")
                let record = try #require(try await harness.requests(count: index + 1).last)
                await client.close()
                #expect(record.rule?.id == test.rule.flatMap { test.verdict == .taken ? $0.id : nil }, "\(item)")
                switch test.verdict {
                case .taken:
                    if case .passthrough = test.decision {
                        #expect(record.kind == .passthrough, "\(item)")
                    } else {
                        // Who the test says answers, the engine's kind of handling and status.
                        let answers = try #require(test.answers, "\(item)")
                        switch item.preflightFrom == ruleHost ? answers.ruleHostPage : answers.otherPage {
                        case .preflight:
                            #expect(record.kind == .preflight && record.status == 204, "\(item)")
                        case .forced(let status, let body):
                            #expect(record.kind == (body == nil ? .forced : .forcedBody) && record.status == status, "\(item)")
                        case .target:
                            #expect(record.kind == .forward && record.status == 200, "\(item)")
                        }
                    }
                case .noRule: #expect(record.kind == .noMatch, "\(item)")
                case .notRouted: #expect(record.kind == .refused, "\(item)")
                case .undecidable: #expect(record.kind == .undecidable, "\(item)")
                case .dependsOnGraphQLName: Issue.record("no case leaves the name open: \(item)")
                }
                // Where the test says it goes, the target got exactly that path.
                let reached = target.requests.dropFirst(before).map(\.target)
                let answered = test.answers.map { item.preflightFrom == ruleHost ? $0.ruleHostPage : $0.otherPage }
                if let sent = test.sentTo, case .forward = test.decision, answered == .target {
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
