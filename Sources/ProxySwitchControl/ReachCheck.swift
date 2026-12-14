import Foundation
import ProxySwitchCore

/// Every timing of the reach check, in one place.
public enum ReachCheckTiming {
    public static let retryInterval = Duration.milliseconds(250)
    /// The whole check, from the first request.
    public static let deadline = Duration.seconds(8)
    /// One request. Shorter than the deadline so a hanging attempt is retried.
    public static let requestTimeout = Duration.seconds(2)
}

public enum ReachFailure: Error, Equatable, Sendable {
    /// No request came back from this engine before the deadline.
    case timedOut(attempts: Int, lastFailure: String)
    /// The engine ended while the check ran.
    case engineEnded
    case nothingToCheck
}

/// Asks, through the system proxy settings, for the engine's identity path on
/// a rule host. Plain http, so certificate trust plays no part: the answer
/// proves the PAC file was taken up and the engine is in the path.
public struct ReachCheck: Sendable {
    let http: any HTTPClient
    let clock: any ControlClock
    let randomLabel: @Sendable () -> String

    public init(http: any HTTPClient, clock: any ControlClock, randomLabel: @escaping @Sendable () -> String = { ReachCheck.defaultLabel() }) {
        self.http = http
        self.clock = clock
        self.randomLabel = randomLabel
    }

    public static func defaultLabel() -> String {
        "pxs-check-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12)
    }

    /// A name the pattern covers: the host itself, or a made-up label under a wildcard's base.
    public func host(for pattern: HostPattern) -> String {
        pattern.isWildcard ? randomLabel() + "." + pattern.base : pattern.base
    }

    public func run(hosts: [HostPattern], ready: EngineReady, engine: any RunningProcess) async -> Result<URL, ReachFailure> {
        guard let pattern = hosts.first else { return .failure(.nothingToCheck) }
        var parts = URLComponents()
        parts.scheme = "http"
        parts.host = host(for: pattern)
        parts.percentEncodedPath = ready.verifyPath
        guard let url = parts.url else { return .failure(.nothingToCheck) }

        let start = clock.now()
        var attempts = 0
        var last = "no attempt"
        while true {
            if engine.hasEnded { return .failure(.engineEnded) }
            attempts += 1
            switch await http.send(HTTPRequest(url: url, route: .systemProxy, timeout: ReachCheckTiming.requestTimeout)) {
            case .success(let reply):
                if reply.status == 200, let body = try? JSONDecoder().decode(Identity.self, from: reply.body), body.engineID == ready.engineID {
                    return .success(url)
                }
                last = "HTTP \(reply.status) without this engine's identity"
            case .failure(let failure):
                last = failure.detail
            }
            if engine.hasEnded { return .failure(.engineEnded) }
            if clock.now() - start + ReachCheckTiming.retryInterval > ReachCheckTiming.deadline {
                return .failure(.timedOut(attempts: attempts, lastFailure: last))
            }
            do { try await clock.sleep(for: ReachCheckTiming.retryInterval) } catch {
                return .failure(.timedOut(attempts: attempts, lastFailure: "cancelled"))
            }
        }
    }

    private struct Identity: Decodable {
        let engineID: String
    }
}
