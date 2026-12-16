import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// Requests per rule: counted apart from the log's ring, for what a rule took.
@Suite struct RuleHitsTests {
    private func record(_ kind: RequestRecord.Kind, rule: String?, at time: Date = Date(timeIntervalSince1970: 1_000),
                        failure: RequestFailure? = nil) -> RequestRecord {
        RequestRecord(time: time, method: "GET", url: "https://app.example.com/", kind: kind, rule: rule.map { .init(id: $0, name: nil) },
                      target: nil, status: 200, durationMilliseconds: 1, failure: failure?.rawValue)
    }

    @Test func theRingDroppingRecordsAndClearingLeaveTheCounts() {
        let log = RequestLog()
        let start = Date(timeIntervalSince1970: 1_000)
        for second in 0..<(RequestLog.capacity + 50) {
            log.append(record(.forward, rule: "a", at: start.addingTimeInterval(Double(second))))
        }
        #expect(log.records().count == RequestLog.capacity)
        log.clear()
        #expect(log.records().isEmpty)
        #expect(log.ruleHits.snapshot() == ["a": RuleHit(count: RequestLog.capacity + 50, lastAt: start.addingTimeInterval(Double(RequestLog.capacity + 49)))])
    }

    /// Records arrive when an exchange ends; a long one that began first must not move the time back.
    @Test func theLastTimeIsTheLatestNotTheLastAppended() {
        let log = RequestLog()
        let later = Date(timeIntervalSince1970: 2_000)
        log.append(record(.forward, rule: "a", at: later))
        log.append(record(.forward, rule: "a", at: later.addingTimeInterval(-60)))
        #expect(log.ruleHits.snapshot()["a"] == RuleHit(count: 2, lastAt: later))
    }

    @Test func whatARuleTookCountsAndNothingElse() {
        let log = RequestLog()
        log.append(record(.forward, rule: "forward"))
        log.append(record(.forward, rule: "down", failure: .connectFailed))
        log.append(record(.passthrough, rule: "keep"))
        log.append(record(.forced, rule: "forced"))
        log.append(record(.forced, rule: "forcedLeft", failure: .clientClosed))
        log.append(record(.preflight, rule: "cors"))
        log.append(record(.undecidable, rule: "regex", failure: .regexTimedOut))
        log.append(record(.forward, rule: "coding", failure: .unsupportedTransferCoding))
        log.append(record(.noMatch, rule: nil))
        log.append(record(.refused, rule: nil))
        log.append(record(.engine, rule: nil))
        #expect(Set(log.ruleHits.snapshot().keys) == ["forward", "down", "keep", "forced", "forcedLeft", "cors"])
        #expect(log.ruleHits.snapshot().values.allSatisfy { $0.count == 1 })
    }

    /// Through a running engine: a local target, one that is down, a
    /// passthrough rule; a rule host's unmatched path, a refused host, the
    /// reach check and a rule with no request count for nothing. The admin path answers the same counts,
    /// and a reload that deletes a rule drops its count.
    @Test func anEngineCountsWhatItsRulesTookAndAnswersOnItsAdminPath() async throws {
        let realCA = try TestCA.make()
        let real = try await FakeServer.start(tls: try realCA.serverContext(for: "real.test"), reply: .text("real"))
        let local = try await FakeServer.start(reply: .text("local"))
        let gone = try await FakeServer.start(reply: .text("gone"))
        let downPort = gone.port
        await gone.stop()
        var options = EngineOptions()
        options.realServerAddresses = addresses(["real.test:443": real.port])
        options.upstreamTrustRoots = .certificates([realCA.root])
        // real.test is a rule host only through a rule that sends somewhere.
        let rules = [rule("keep", "real.test/keep", .passthrough), rule("realApp", "real.test/app", .local(port: local.port)),
                     rule("app", "app.test", .local(port: local.port)),
                     rule("down", "down.test", .local(port: downPort))]
        try await Harness.with(rules, options: options) { harness in
            let plain = try await harness.client()
            try await plain.send("GET http://app.test/one HTTP/1.1\r\nHost: app.test\r\n\r\n")
            try await plain.waitFor("hello from local")
            plain.clear()
            try await plain.send("GET http://app.test/two HTTP/1.1\r\nHost: app.test\r\n\r\n")
            try await plain.waitFor("hello from local")
            let down = try await harness.client()
            try await down.send("GET http://down.test/ HTTP/1.1\r\nHost: down.test\r\n\r\n")
            try await down.waitFor("\r\n\r\n")
            let keep = try await harness.tlsClient(host: "real.test")
            try await keep.send("GET /keep/x HTTP/1.1\r\nHost: real.test\r\n\r\n")
            try await keep.waitFor("hello from real")
            keep.clear()
            try await keep.send("GET /other HTTP/1.1\r\nHost: real.test\r\n\r\n")
            try await keep.waitFor("hello from real")
            let refused = try await harness.client()
            try await refused.send("GET http://elsewhere.test/ HTTP/1.1\r\nHost: elsewhere.test\r\n\r\n")
            try await refused.waitFor("403")
            let check = try await harness.client()
            try await check.send("GET http://app.test\(harness.engine.identity.verifyPath) HTTP/1.1\r\nHost: app.test\r\n\r\n")
            try await check.waitFor("engineID")

            let records = try await harness.requests(count: 7)
            #expect(records.contains { $0.rule?.id == "down" && $0.failure == RequestFailure.connectFailed.rawValue })
            let hits = harness.engine.ruleHits()
            #expect(hits.mapValues(\.count) == ["app": 2, "down": 1, "keep": 1])
            let appTimes = records.filter { $0.rule?.id == "app" }.map(\.time)
            let latest = try #require(appTimes.max())
            #expect(hits["app"]?.lastAt == latest)

            let admin = try await harness.client()
            try await admin.send("GET \(harness.engine.identity.ruleHitsPath) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            let answer = try await admin.waitFor("}}")
            #expect(answer.hasPrefix("HTTP/1.1 200"))
            let body = try #require(answer.range(of: "\r\n\r\n").map { String(answer[$0.upperBound...]) })
            let read = try #require(RuleHits.decode(Data(body.utf8)))
            #expect(read.mapValues(\.count) == hits.mapValues(\.count))

            try writeConfig(rules.filter { $0.id != "down" }, to: harness.configPath)
            guard case .success = harness.engine.reload() else {
                Issue.record("reload failed")
                return
            }
            #expect(harness.engine.ruleHits().mapValues(\.count) == ["app": 2, "keep": 1])
            for client in [plain, down, keep, refused, check, admin] { await client.close() }
        }
        await real.stop()
        await local.stop()
    }
}
