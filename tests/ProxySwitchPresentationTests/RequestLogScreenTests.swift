import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// The log screen's search, filters, order, summary, held rows, the rule a
/// request starts, and the fetching that runs only while the screen shows.
@Suite struct RequestLogScreenTests {
    /// Engine records, oldest first, each with its sequence number.
    static func records(_ items: [(seq: Int, url: String, rule: String?, status: Int?, ms: Int, kind: String)]) -> JSONValue {
        .array(items.map { item in
            .object([
                "sequence": .int(item.seq), "time": .string("2026-12-16T00:00:00Z"), "method": .string("GET"), "url": .string(item.url),
                "kind": .string(item.kind), "rule": item.rule.map { .object(["id": .string($0)]) } ?? .null,
                "target": item.rule == nil ? .null : .string("http://localhost:3000"),
                "status": item.status.map(JSONValue.int) ?? .null, "failure": item.status == nil ? .string("connectFailed") : .null,
                "durationMilliseconds": .int(item.ms),
            ])
        })
    }

    static let rules = [
        Rule(id: "api", name: "API", match: .pattern("api.example.com", stripPath: false), target: .local(port: 3000)),
        Rule(id: "slow", match: .pattern("slow.example.com", stripPath: false), target: .local(port: 3001), delayMilliseconds: 2000),
    ]

    /// Newest first: 6 is the newest.
    static var rows: [RequestRow] {
        RequestLog.rows(records([
            (1, "https://api.example.com/v1/orders", "api", 200, 120, "forward"),
            (2, "https://api.example.com/v1/payments", "api", 502, 900, "forward"),
            (3, "https://slow.example.com/report", "slow", 200, 2500, "forward"),
            (4, "https://shop.acme.test/cart", nil, 403, 0, "refused"),
            (5, "https://API.example.com/v2/Products", "gone", nil, 1500, "forward"),
            (6, "https://app.example.com/", nil, 200, 40, "noMatch"),
        ]), rules: rules, timeZone: TimeZone(identifier: "UTC")!)
    }

    static func summary(_ summary: RequestSummary) -> String { "\(summary.count) \(summary.problems) \(summary.slowest ?? "-")" }
    static func summary(_ count: Int, _ problems: Int, _ slowest: String?) -> String { "\(count) \(problems) \(slowest ?? "-")" }

    @Test func rowsKeepTheEngineSequenceAsTheirId() {
        #expect(Self.rows.map(\.id) == [6, 5, 4, 3, 2, 1])
    }

    @Test func searchMatchesHostAndPathWithoutCase() {
        var query = RequestQuery()
        query.search = "  Api.EXAMPLE "
        #expect(query.rows(Self.rows).map(\.id) == [5, 2, 1])
        query.search = "products"
        #expect(query.rows(Self.rows).map(\.id) == [5])
        query.search = "example.com/v1"
        #expect(query.rows(Self.rows).map(\.id) == [2, 1])
        query.search = ""
        #expect(query.rows(Self.rows).count == 6)
    }

    @Test func searchFilterAndRuleNarrowTogether() {
        var query = RequestQuery()
        query.search = "api"
        query.filter = .problems
        #expect(query.rows(Self.rows).map(\.id) == [5, 2])
        query.rule = RequestRuleFilter(id: "api", title: "API")
        #expect(query.rows(Self.rows).map(\.id) == [2])
        #expect(Self.summary(RequestSummary(query.rows(Self.rows))) == Self.summary(1, 1, "900ms"))
        query.filter = .followedRule
        query.search = ""
        #expect(query.rows(Self.rows).map(\.id) == [2, 1])
        #expect(query.narrowsBeyondFilter)
    }

    /// The rule is found by the recorded id, also once it is deleted.
    @Test func aDeletedRuleStillFilters() {
        var query = RequestQuery()
        query.rule = RequestRuleFilter(id: "gone", title: "x")
        #expect(query.rows(Self.rows).map(\.id) == [5])
        #expect(Self.rows.first { $0.id == 5 }?.rule == .deleted(nil))
    }

    /// Slowest goes by the time beyond the rule's delay, as the slow mark does:
    /// 2500ms with a 2000ms delay is 500ms over, behind 900ms and 1500ms.
    @Test func slowestOrderLeavesTheRulesDelayOut() {
        var query = RequestQuery()
        query.order = .slowest
        #expect(query.rows(Self.rows).map(\.id) == [5, 2, 3, 1, 6, 4])
        #expect(Self.summary(RequestSummary(Self.rows)) == Self.summary(6, 3, "1500ms"))
        query.filter = .problems
        #expect(query.rows(Self.rows).map(\.id) == [5, 2, 4])
    }

    @Test func slowestTiesKeepTheNewestFirst() {
        let rows = RequestLog.rows(Self.records([(1, "https://a.test/", nil, 200, 50, "noMatch"), (2, "https://b.test/", nil, 200, 50, "noMatch")]),
                                   rules: [], timeZone: TimeZone(identifier: "UTC")!)
        var query = RequestQuery()
        query.order = .slowest
        #expect(query.rows(rows).map(\.id) == [2, 1])
    }

    @Test func anEmptySummaryHasNoSlowest() {
        #expect(Self.summary(RequestSummary([])) == Self.summary(0, 0, nil))
    }

    // MARK: Held rows

    /// Outside #expect, which cannot call a mutating method.
    func receive(_ feed: inout RequestFeed, _ rows: [RequestRow], hold: Bool) -> Bool {
        feed.receive(rows, hold: hold)
    }

    @Test func newRowsReplaceTheListWhileNobodyReads() {
        let all = Self.rows
        var feed = RequestFeed(rows: Array(all.dropFirst(2)))
        #expect(receive(&feed, all, hold: false))
        #expect(feed.rows == all)
        #expect(feed.newCount == 0)
    }

    @Test func newRowsWaitWhileSomeoneReads() {
        let all = Self.rows
        let shown = Array(all.dropFirst(2))
        var feed = RequestFeed(rows: shown)
        #expect(receive(&feed, all, hold: true))
        #expect(feed.rows == shown)
        #expect(feed.newCount == 2)
        // The same fetch again changes nothing.
        #expect(!receive(&feed, all, hold: true))
        feed.showIncoming()
        #expect(feed.rows == all)
        #expect(feed.newCount == 0)
    }

    /// The engine dropped its oldest record: the held list has no new row to offer.
    @Test func onlyRowsNewerThanTheShownOnesCountAsNew() {
        let all = Self.rows
        var feed = RequestFeed(rows: all)
        #expect(receive(&feed, Array(all.dropLast()), hold: true))
        #expect(feed.newCount == 0)
        #expect(feed.rows == all)
    }

    @Test func anUnchangedFetchLeavesTheFeedAlone() {
        var feed = RequestFeed(rows: Self.rows)
        #expect(!receive(&feed, Self.rows, hold: false))
        #expect(!receive(&feed, Self.rows, hold: true))
    }

    @Test func anEmptyListHoldsNothingBack() {
        var feed = RequestFeed()
        #expect(receive(&feed, Self.rows, hold: true))
        #expect(feed.rows == Self.rows)
    }

    // MARK: A rule from a request

    @Test func aRequestNoRuleTookOffersItsHost() throws {
        let rows = Self.rows
        #expect(rows.first { $0.id == 4 }?.newRulePattern == "shop.acme.test")
        #expect(rows.first { $0.id == 6 }?.newRulePattern == "app.example.com")
        for id in [1, 2, 3, 5] { #expect(rows.first { $0.id == id }?.newRulePattern == nil, "\(id)") }
        let ported = try #require(RequestLog.rows(Self.records([(1, "http://acme.test:8080/a/b", nil, 404, 3, "noMatch")]), rules: [],
                                                  timeZone: TimeZone(identifier: "UTC")!).first)
        #expect(ported.newRulePattern == "acme.test:8080")
    }

    /// What the log hands the add form passes the form's own check as it is.
    @Test func theOfferedPatternIsOneTheFormAccepts() throws {
        let offered = Self.rows.compactMap(\.newRulePattern) + ["acme.test:8080"]
        for pattern in offered {
            var form = RuleForm()
            form.pattern = pattern
            form.target = "3000"
            guard case .success(let rule) = RuleFormCheck.check(form, id: "n", source: .app, others: []) else {
                Issue.record("the form refused \(pattern)")
                continue
            }
            #expect(rule.match == .pattern(pattern, stripPath: false))
        }
    }
}

/// A clock the test moves by hand; a sleep ends when it ticks or is cancelled.
@MainActor
final class HandClock {
    private var waiting: [Int: CheckedContinuation<Void, Error>] = [:]
    private var nextID = 0
    private(set) var sleeps = 0

    var sleeping: Int { waiting.count }

    func sleep(_ duration: Duration) async throws {
        sleeps += 1
        let id = nextID
        nextID += 1
        try await withTaskCancellationHandler(operation: { @MainActor in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) } else { self.waiting[id] = continuation }
            }
        }, onCancel: {
            Task { @MainActor in self.cancel(id) }
        })
    }

    private func cancel(_ id: Int) {
        waiting.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    func tick() {
        let all = waiting
        waiting = [:]
        for continuation in all.values { continuation.resume() }
    }
}

@MainActor
final class Showing {
    var on = true
}

/// The engine's log as the follower reads it: counts the reads.
@MainActor
final class FakeLogSource {
    var records: JSONValue = .array([])
    private(set) var reads = 0

    func fetch() async -> JSONValue? {
        reads += 1
        return records
    }
}

@MainActor
@Suite struct RequestLogFollowerTests {
    /// Lets the follower's task run until `done` holds.
    func settle(_ done: () -> Bool) async {
        for _ in 0..<1000 where !done() { await Task.yield() }
    }

    func start(_ follower: RequestLogFollower, _ source: FakeLogSource, showing: @escaping @MainActor () -> Bool,
               delivered: @escaping @MainActor (JSONValue) -> Void = { _ in }) -> Task<Void, Never> {
        Task { @MainActor in await follower.follow(showing: showing, fetch: source.fetch, deliver: delivered) }
    }

    @Test func fetchesOncePerTickWhileTheScreenShows() async {
        let clock = HandClock(), source = FakeLogSource()
        let follower = RequestLogFollower(sleep: clock.sleep)
        let screen = Showing()
        let run = start(follower, source, showing: { screen.on })
        await settle { clock.sleeping == 1 }
        #expect(source.reads == 1)
        clock.tick()
        await settle { source.reads == 2 && clock.sleeping == 1 }
        #expect(source.reads == 2)

        screen.on = false
        clock.tick()
        await run.value
        #expect(source.reads == 2)
        #expect(clock.sleeping == 0)
        #expect(!follower.isFollowing)
    }

    /// The panel closed: no fetch after it, even with time passing.
    @Test func stopEndsItMidSleep() async {
        let clock = HandClock(), source = FakeLogSource()
        let follower = RequestLogFollower(sleep: clock.sleep)
        let run = start(follower, source, showing: { true })
        await settle { clock.sleeping == 1 }
        follower.stop()
        await run.value
        clock.tick()
        for _ in 0..<50 { await Task.yield() }
        #expect(source.reads == 1)
        #expect(clock.sleeping == 0)
    }

    /// The screen went away: SwiftUI cancels the task that runs `follow`.
    @Test func cancellingTheCallerEndsIt() async {
        let clock = HandClock(), source = FakeLogSource()
        let follower = RequestLogFollower(sleep: clock.sleep)
        let run = start(follower, source, showing: { true })
        await settle { clock.sleeping == 1 }
        run.cancel()
        await run.value
        clock.tick()
        for _ in 0..<50 { await Task.yield() }
        #expect(source.reads == 1)
        #expect(!follower.isFollowing)
    }

    @Test func nothingIsFetchedWhenTheScreenIsNotShowing() async {
        let clock = HandClock(), source = FakeLogSource()
        let follower = RequestLogFollower(sleep: clock.sleep)
        await follower.follow(showing: { false }, fetch: source.fetch, deliver: { _ in })
        #expect(source.reads == 0)
        #expect(clock.sleeps == 0)
    }

    @Test func anUnchangedLogIsNotDeliveredAgain() async {
        let clock = HandClock(), source = FakeLogSource()
        let follower = RequestLogFollower(sleep: clock.sleep)
        var delivered: [JSONValue] = []
        let run = start(follower, source, showing: { true }) { delivered.append($0) }
        await settle { clock.sleeping == 1 }
        clock.tick()
        await settle { source.reads == 2 && clock.sleeping == 1 }
        #expect(delivered.count == 1)

        source.records = .array([.object(["sequence": .int(1)])])
        clock.tick()
        await settle { source.reads == 3 && clock.sleeping == 1 }
        #expect(delivered == [.array([]), .array([.object(["sequence": .int(1)])])])
        follower.stop()
        await run.value
    }
}
