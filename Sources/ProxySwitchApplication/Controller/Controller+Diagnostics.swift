import Foundation
import ProxySwitchCore

extension Controller {
    /// The engine's recent requests, oldest first; empty while it is not running.
    /// Like `status()`, does not wait for a change in progress once started.
    public func recentRequests() async -> Result<JSONValue, ControlError> {
        guard started else { return await serial { await requestsNow() } }
        return await requestsNow()
    }

    private func requestsNow() async -> Result<JSONValue, ControlError> {
        do {
            guard let run = running, let url = URL(string: run.ready.requestsURL) else { return .success(.array([])) }
            switch await env.http.send(HTTPRequest(url: url, route: .direct, timeout: .seconds(3))) {
            case .success(let reply) where reply.status == 200:
                guard let body = try? JSONDecoder().decode(JSONValue.self, from: reply.body), let requests = body["requests"] else {
                    return .failure(ControlError(.engineFailed, "the engine's request log did not read"))
                }
                return .success(requests)
            case .success(let reply):
                return .failure(ControlError(.engineFailed, "the engine answered HTTP \(reply.status) for its request log"))
            case .failure(let failure):
                return .failure(ControlError(.engineFailed, "the engine's request log could not be fetched", detail: .string(failure.detail)))
            }
        }
    }

    /// Empties the engine's request log. Nothing to clear while it is not
    /// running: the log lives in the engine and goes with it.
    public func clearRecentRequests() async -> Result<Void, ControlError> {
        guard started else { return await serial { await clearRequestsNow() } }
        return await clearRequestsNow()
    }

    private func clearRequestsNow() async -> Result<Void, ControlError> {
        guard let run = running, let url = URL(string: run.ready.requestsURL) else { return .success(()) }
        switch await env.http.send(HTTPRequest(method: "DELETE", url: url, route: .direct, timeout: .seconds(3))) {
        case .success(let reply) where reply.status == 200:
            return .success(())
        case .success(let reply):
            return .failure(ControlError(.engineFailed, "the engine answered HTTP \(reply.status) to clearing its request log"))
        case .failure(let failure):
            return .failure(ControlError(.engineFailed, "the engine's request log could not be cleared", detail: .string(failure.detail)))
        }
    }

    /// Requests per rule over this on period, for every rule there is now.
    /// `.off` while routing is off or has a problem: nothing is counted then.
    /// Like `status()`, does not wait for a change in progress once started.
    public func ruleHits() async -> Result<RuleHitsReading, ControlError> {
        guard started else { return await serial { await ruleHitsNow() } }
        return await ruleHitsNow()
    }

    private func ruleHitsNow() async -> Result<RuleHitsReading, ControlError> {
        guard power == .on || power == .turningOn else { return .success(.off) }
        var hits = ruleHitsCarried
        if let run = running {
            switch await fetchRuleHits(run) {
            case .success(let counted): hits = RuleHits.merge(hits, counted)
            case .failure(let error): return .failure(error)
            }
        }
        // A rule deleted while this read was out has no count to show.
        let ids = Set((config.rules + (project?.rules ?? [])).map(\.id))
        return .success(.counting(hits.filter { ids.contains($0.key) }))
    }

    /// Before an engine of this on period stops: its counts carry over to
    /// the next one. A count that cannot be read is lost, not guessed.
    func ruleHitsCapture(_ run: EngineRun, keeping ids: Set<String>) async {
        guard case .success(let counted) = await fetchRuleHits(run) else { return }
        ruleHitsCarried = RuleHits.merge(ruleHitsCarried, counted).filter { ids.contains($0.key) }
    }

    private func fetchRuleHits(_ run: EngineRun) async -> Result<[String: RuleHit], ControlError> {
        guard let url = URL(string: run.ready.ruleHitsURL) else {
            return .failure(ControlError(.engineFailed, "the engine's rule hits URL is not a URL"))
        }
        switch await env.http.send(HTTPRequest(url: url, route: .direct, timeout: .seconds(3))) {
        case .success(let reply) where reply.status == 200:
            guard let hits = RuleHits.decode(reply.body) else { return .failure(ControlError(.engineFailed, "the engine's rule hits did not read")) }
            return .success(hits)
        case .success(let reply):
            return .failure(ControlError(.engineFailed, "the engine answered HTTP \(reply.status) for its rule hits"))
        case .failure(let failure):
            return .failure(ControlError(.engineFailed, "the engine's rule hits could not be fetched", detail: .string(failure.detail)))
        }
    }

    /// Certificates, the settings file, and whether each rule's target answers.
    public func doctor() async -> JSONValue {
        await serial {
            var report: [String: JSONValue] = [:]
            switch certificates.status() {
            case .ready: report["certificates"] = .object(["ready": .bool(true), "expiringSoon": .bool(false)])
            case .expiringSoon(let days):
                report["certificates"] = .object(["ready": .bool(true), "expiringSoon": .bool(true), "daysLeft": .int(days)])
            case .incomplete(let gaps): report["certificates"] = .object(["ready": .bool(false), "gaps": .array(gaps.map { .string($0.rawValue) })])
            case .unreadable(let reason): report["certificates"] = .object(["ready": .bool(false), "error": .string(reason)])
            }
            report["settings"] = configIssue.map { JSONValue(encoding: $0) } ?? .object(["ok": .bool(true)])
            report["power"] = .string(power.rawValue)
            var targets: [JSONValue] = []
            for rule in config.rules + (project?.rules ?? []) where rule.enabled {
                let address: String
                switch rule.target {
                case .local(let port): address = "http://localhost:\(port)/"
                case .remote(let origin): address = origin
                case .passthrough: continue
                }
                guard let url = URL(string: address) else { continue }
                var entry: [String: JSONValue] = ["rule": .string(rule.name ?? rule.id), "target": .string(address)]
                switch await env.http.send(HTTPRequest(url: url, route: .direct, timeout: .seconds(2))) {
                case .success(let reply): entry["answers"] = .bool(true); entry["status"] = .int(reply.status)
                case .failure(let failure): entry["answers"] = .bool(false); entry["error"] = .string(failure.detail)
                }
                targets.append(.object(entry))
            }
            report["targets"] = .array(targets)
            return .object(report)
        }
    }
}
