import Foundation

/// How long a timer runs before routing turns itself off: whole minutes
/// within `AutoOffLength.range`. A value out of range cannot be made.
public struct AutoOffLength: Hashable, Sendable {
    /// 1 minute to 24 hours, the one range `pxs on --for`, the socket and the app accept.
    public static let range = 1...(24 * 60)

    public let minutes: Int

    public init?(minutes: Int) {
        guard Self.range.contains(minutes) else { return nil }
        self.minutes = minutes
    }

    public var duration: Duration { .seconds(minutes * 60) }

    /// The written form `AutoOffSetting(parsing:)` reads back: "2h", "30m", "1h30m".
    public var text: String { Self.text(minutes: minutes) }

    /// Any count of minutes in the written form, also outside the range
    /// (a remaining time). Zero is "0m".
    public static func text(minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        switch (hours, rest) {
        case (0, _): return "\(rest)m"
        case (_, 0): return "\(hours)h"
        default: return "\(hours)h\(rest)m"
        }
    }
}

/// What turning on does about the auto-off timer.
public enum AutoOffSetting: Hashable, Sendable {
    case never
    case after(AutoOffLength)

    /// What the app offers, "never" first.
    public static let choices: [AutoOffSetting] = [.never] + [30, 60, 120, 240, 480].compactMap { AutoOffLength(minutes: $0).map(Self.after) }

    /// What a written length must look like, for usage errors.
    public static let grammar = "none, or a length from \(AutoOffLength.text(minutes: AutoOffLength.range.lowerBound)) to "
        + "\(AutoOffLength.text(minutes: AutoOffLength.range.upperBound)) written like 30m, 2h or 1h30m"

    /// `none`, or hours then minutes, each digits followed by `h` or `m`,
    /// lowercase, nothing else: "2h", "90m", "1h30m". nil for anything else,
    /// a total outside `AutoOffLength.range` included.
    public init?(parsing text: String) {
        if text == "none" {
            self = .never
            return
        }
        var hours: Int?
        var minutes: Int?
        var digits = ""
        for character in text {
            if ("0"..."9").contains(character) {
                digits.append(character)
                continue
            }
            guard !digits.isEmpty, let value = Int(digits) else { return nil }
            switch character {
            case "h" where hours == nil && minutes == nil: hours = value
            case "m" where minutes == nil: minutes = value
            default: return nil
            }
            digits = ""
        }
        guard digits.isEmpty, hours != nil || minutes != nil else { return nil }
        let (fromHours, overflowed) = (hours ?? 0).multipliedReportingOverflow(by: 60)
        let (total, overflowedAgain) = fromHours.addingReportingOverflow(minutes ?? 0)
        guard !overflowed, !overflowedAgain, let length = AutoOffLength(minutes: total) else { return nil }
        self = .after(length)
    }

    /// The written form: "none" or the length's.
    public var text: String {
        switch self {
        case .never: "none"
        case .after(let length): length.text
        }
    }
}

/// The timer of the current on period, as the status reports it.
public struct AutoOffStatus: Sendable {
    public let length: AutoOffLength
    /// On the Controller's clock (`ControlClock.now()`).
    public let deadline: Duration
    /// What was left when the status was made; never below zero.
    public let remaining: Duration

    public init(length: AutoOffLength, deadline: Duration, remaining: Duration) {
        self.length = length
        self.deadline = deadline
        self.remaining = remaining
    }

    /// Whole seconds left, rounded up, so a timer still running never reads 0.
    public var remainingSeconds: Int {
        let (seconds, attoseconds) = remaining.components
        return Int(seconds) + (attoseconds > 0 ? 1 : 0)
    }
}

/// Two statuses of the same timer are equal whenever they were made:
/// otherwise every status read would count as a change worth publishing.
extension AutoOffStatus: Equatable {
    public static func == (lhs: AutoOffStatus, rhs: AutoOffStatus) -> Bool {
        lhs.length == rhs.length && lhs.deadline == rhs.deadline
    }
}
