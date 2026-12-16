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
