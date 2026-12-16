import Foundation
import ProxySwitchCore

/// The auto-off timer on the wall clock, for the panel's lines.
public enum AutoOffClock {
    /// Whole minutes until `endsAt`, rounded up and at least 1, so the line
    /// never says 0 while routing is still on.
    public static func minutesLeft(until endsAt: Date, now: Date) -> Int {
        max(1, Int((endsAt.timeIntervalSince(now) / 60).rounded(.up)))
    }

    /// Hours and minutes in the app's language, its usual 12- or 24-hour form.
    public static func time(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: Language.current.text("ko_KR", "en_US"))
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        return formatter.string(from: date)
    }
}
