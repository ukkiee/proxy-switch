import Foundation
import ProxySwitchApplication
import ProxySwitchCore

/// The looks of the menu-bar icon.
public enum IconState: String, CaseIterable, Sendable {
    case off, turningOn, on, turningOff, problem
}

public enum IconTint: Equatable, Sendable {
    /// The menu bar's own colour (a template image).
    case menuBar
    /// The app icon's colour, fixed: the system accent can be graphite, which
    /// would not tell on from off.
    case brand
    case orange
}

/// Off and turning on are the outline; on and a problem are the filled mark,
/// told apart by colour.
public struct IconLook: Equatable, Sendable {
    /// An SF Symbol name.
    public let symbol: String
    public let tint: IconTint
    public let dimmed: Bool
    /// Pulses while it lasts; still with Reduce Motion.
    public let animates: Bool
}

public enum IconLooks {
    /// The one table of symbols. There is no drawn icon yet.
    public static func look(_ state: IconState) -> IconLook {
        switch state {
        case .off: IconLook(symbol: "arrow.triangle.turn.up.right.circle", tint: .menuBar, dimmed: true, animates: false)
        case .turningOn: IconLook(symbol: "arrow.triangle.turn.up.right.circle", tint: .menuBar, dimmed: false, animates: true)
        case .on: IconLook(symbol: "arrow.triangle.turn.up.right.circle.fill", tint: .brand, dimmed: false, animates: false)
        case .turningOff: IconLook(symbol: "arrow.triangle.turn.up.right.circle", tint: .menuBar, dimmed: false, animates: true)
        case .problem: IconLook(symbol: "arrow.triangle.turn.up.right.circle.fill", tint: .orange, dimmed: false, animates: false)
        }
    }

    public static func accessibilityLabel(_ state: IconState, updateAvailable: Bool) -> String {
        updateAvailable ? Copy.iconLabel(state) + ", " + Copy.iconLabelUpdate : Copy.iconLabel(state)
    }

    /// What the menu bar and the panel header show for `state`.
    /// `pendingPower`: what the person just set the switch to, nil once the
    /// Controller has answered. The icon moves the moment the switch does;
    /// the Controller has no turning-off state, and its turning on comes only
    /// with its answer. A problem stays in view through either.
    public static func shown(_ state: IconState, pendingPower: Bool?) -> IconState {
        switch (pendingPower, state) {
        case (true?, .off): .turningOn
        case (false?, .on), (false?, .turningOn): .turningOff
        default: state
        }
    }
}

/// What the app knows at one moment: the Controller's status and the
/// certificate as last read (nil before the first read).
public struct AppSituation: Equatable, Sendable {
    public var status: ControllerStatus
    public var certificate: CertificateStatus?
    /// Enabled local targets that did not answer the last check (`LocalTargetWatch`).
    public var localServersDown: [String]

    public init(status: ControllerStatus, certificate: CertificateStatus?, localServersDown: [String] = []) {
        self.status = status
        self.certificate = certificate
        self.localServersDown = localServersDown
    }

    /// The CA files are there but the keychain no longer trusts them. A Mac
    /// that never finished onboarding has no CA files, so this stays false.
    public var trustLost: Bool {
        guard case .incomplete(let gaps)? = certificate else { return false }
        let filesThere = !gaps.contains(.caKeyMissing) && !gaps.contains(.caCertificateMissing)
        return filesThere && (gaps.contains(.sslTrustMissing) || gaps.contains(.certificateNotInKeychain))
    }

    /// The CA is past its date: browsers refuse every site it signs for.
    public var caExpired: Bool {
        guard case .incomplete(let gaps)? = certificate else { return false }
        return gaps.contains(.caExpired) && !gaps.contains(.caCertificateMissing)
    }

    /// Whole days left on a CA that still works, inside the notice period.
    /// Not a problem: the icon and turning on ignore it.
    public var certificateExpiringDays: Int? {
        guard case .expiringSoon(let days)? = certificate else { return nil }
        return days
    }

    /// What is wrong with the certificate, worded, when something is.
    public var certificateProblem: Copy.ProblemText? {
        if trustLost { return Copy.trustLost }
        if caExpired { return Copy.caExpired }
        return nil
    }

    /// While on, the rules the confirmed engine runs, none while no engine
    /// runs (nothing routed); otherwise the enabled ones.
    public var activeRuleCount: Int {
        if status.power == .on { return status.engine?.ruleIDs.count ?? 0 }
        return status.rules.filter(\.enabled).count + (status.projectRules?.rules.filter(\.enabled).count ?? 0)
    }

    public var iconState: IconState {
        switch status.power {
        case .problem: return .problem
        case .turningOn: return certificateProblem != nil || !localServersDown.isEmpty ? .problem : .turningOn
        case .on: return certificateProblem != nil || !localServersDown.isEmpty ? .problem : .on
        case .off: return certificateProblem != nil ? .problem : .off
        }
    }

    /// The number beside the icon, when the person asked for it.
    public func menuBarTitle(showRuleCount: Bool) -> String? {
        showRuleCount ? String(activeRuleCount) : nil
    }
}

public struct HeaderModel: Equatable, Sendable {
    public let isOn: Bool
    /// Off while turning on: the Controller answers one call at a time.
    public let switchEnabled: Bool
    /// What is wrong and what to do, under the title; nil when nothing is.
    /// On, off and turning on are told by the switch and the icon alone.
    public let problem: Copy.ProblemText?
    public let configIssue: String?
    /// Project rules from `pxs on --config`, in force until off. Read-only here.
    public let projectLine: String?
    /// The phone connection while it is on, or why it closed on its own.
    public let phoneLine: String?
    /// The CA's coming end, worded; the panel offers making a new one beside it.
    public let certificateExpiryLine: String?

    public init(_ situation: AppSituation) {
        let status = situation.status
        isOn = status.power == .on || status.power == .turningOn
        switchEnabled = status.power != .turningOn
        configIssue = status.configIssue.map { Copy.configIssue($0) }
        projectLine = status.projectRules.map { Copy.projectRules(count: $0.rules.count, path: $0.path) }
        phoneLine = status.phone.map { Copy.phoneOnLine(devices: $0.devices.count) } ?? status.phoneEnded.map(Copy.phoneEnded)
        certificateExpiryLine = situation.certificateExpiringDays.map(Copy.certificateExpiring)
        switch status.power {
        case .problem:
            problem = status.problem.map(Copy.problem)
        // A rule change restarts routing through turning on; a problem that
        // is still there stays in view through it.
        case .turningOn, .on:
            problem = situation.certificateProblem
                ?? (situation.localServersDown.isEmpty ? nil : Copy.localServerDown(situation.localServersDown))
        case .off:
            problem = situation.certificateProblem
        }
    }
}
