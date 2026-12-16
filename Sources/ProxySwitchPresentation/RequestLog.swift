import Foundation
import ProxySwitchApplication

/// One line of the request log screen.
public struct RequestRow: Identifiable, Equatable, Sendable {
    public let id: Int
    public let time: String
    public let method: String
    public let url: String
    public let rule: String
    public let target: String
    /// The status code, or that it failed.
    public let outcome: String
    /// Why it failed, in words (`Copy.logFailure`); nil when it did not.
    public let reason: String?
    public let failed: Bool
    public let duration: String
}

public enum RequestLog {
    /// `RequestRecord.Kind.forced` as the engine writes it; a test holds the two together.
    public static let forcedKind = "forced"

    /// The engine's records (oldest first), newest first for the screen.
    /// A record missing its url is left out rather than shown half empty.
    public static func rows(_ records: JSONValue, timeZone: TimeZone) -> [RequestRow] {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = timeZone
        clock.dateFormat = "HH:mm:ss"
        let list = records.array ?? []
        var rows: [RequestRow] = []
        for (index, record) in list.enumerated() {
            // The engine's own answers are the reach check's probes, not the person's requests.
            guard let url = record["url"]?.string, record["kind"]?.string != "engine" else { continue }
            let stamp = record["time"]?.string
            let date = stamp.flatMap { parser.date(from: $0) ?? plain.date(from: $0) }
            let rule = record["rule"]?["name"]?.string ?? record["rule"]?["id"]?.string ?? Copy.logNoRule
            let status = record["status"]?.int
            let failure = record["failure"]?.string
            let outcome: String
            if failure != nil { outcome = Copy.logFailed } else if let status { outcome = String(status) } else { outcome = "-" }
            let failed = failure != nil || (status ?? 0) >= 500
            rows.append(RequestRow(id: index, time: date.map { clock.string(from: $0) } ?? "-", method: record["method"]?.string ?? "",
                                   url: url, rule: rule,
                                   target: record["kind"]?.string == forcedKind ? Copy.logForcedTarget : record["target"]?.string ?? "-", outcome: outcome,
                                   reason: failure.map(Copy.logFailure), failed: failed,
                                   duration: record["durationMilliseconds"]?.int.map(Copy.logDuration) ?? "-"))
        }
        return rows.reversed()
    }
}
