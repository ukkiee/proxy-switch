import Foundation
import ProxySwitchControl
import ProxySwitchCore

/// The four looks of the menu-bar icon.
public enum IconState: String, CaseIterable, Sendable {
    case off, turningOn, on, problem
}

public enum IconTint: Equatable, Sendable {
    /// The menu bar's own colour (a template image).
    case menuBar
    case accent
    case orange
}

/// Shape and colour change together, so the state reads without colour too.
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
        case .on: IconLook(symbol: "arrow.triangle.turn.up.right.circle.fill", tint: .accent, dimmed: false, animates: false)
        case .problem: IconLook(symbol: "exclamationmark.triangle.fill", tint: .orange, dimmed: false, animates: false)
        }
    }

    public static func accessibilityLabel(_ state: IconState) -> String {
        switch state {
        case .off: "Proxy Switch, 꺼짐"
        case .turningOn: "Proxy Switch, 켜는 중"
        case .on: "Proxy Switch, 켜짐"
        case .problem: "Proxy Switch, 문제 있음"
        }
    }
}

/// What the app knows at one moment: the Controller's status and the
/// certificate as last read (nil before the first read).
public struct AppSituation: Equatable, Sendable {
    public var status: ControllerStatus
    public var certificate: CertificateStatus?
    /// Enabled local targets that did not answer the panel's last check, while
    /// that answer is fresh (`LocalTargetWatch`).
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

    /// What is wrong with the certificate, worded, when something is.
    public var certificateProblem: Copy.ProblemText? {
        if trustLost { return Copy.trustLost }
        if caExpired { return Copy.caExpired }
        return nil
    }

    /// While on, the rules the confirmed engine runs; otherwise the enabled ones.
    public var activeRuleCount: Int {
        if status.power == .on, let engine = status.engine { return engine.ruleIDs.count }
        return status.rules.filter(\.enabled).count + (status.projectRules?.rules.filter(\.enabled).count ?? 0)
    }

    public var iconState: IconState {
        switch status.power {
        case .problem: return .problem
        case .turningOn: return .turningOn
        case .on: return certificateProblem != nil || !localServersDown.isEmpty ? .problem : .on
        case .off: return certificateProblem != nil ? .problem : .off
        }
    }

    /// The number beside the icon, when the person asked for it.
    public func menuBarTitle(showRuleCount: Bool) -> String? {
        showRuleCount ? String(activeRuleCount) : nil
    }
}

/// The line under the panel's title.
public enum StatusLine: Equatable, Sendable {
    case plain(String)
    case problem(Copy.ProblemText)
}

public struct HeaderModel: Equatable, Sendable {
    public let isOn: Bool
    /// Off while turning on: the Controller answers one call at a time.
    public let switchEnabled: Bool
    public let line: StatusLine
    public let configIssue: String?
    /// Project rules from `pxs on --config`, in force until off. Read-only here.
    public let projectLine: String?

    public init(_ situation: AppSituation) {
        let status = situation.status
        isOn = status.power == .on || status.power == .turningOn
        switchEnabled = status.power != .turningOn
        configIssue = status.configIssue.map { Copy.configIssue($0) }
        projectLine = status.projectRules.map { Copy.projectRules(count: $0.rules.count, path: $0.path) }
        switch status.power {
        case .problem:
            line = status.problem.map { .problem(Copy.problem($0)) } ?? .plain(Copy.statusOff)
        case .turningOn:
            line = .plain(Copy.statusTurningOn)
        case .on:
            if let trouble = situation.certificateProblem {
                line = .problem(trouble)
            } else if !situation.localServersDown.isEmpty {
                line = .problem(Copy.localServerDown(situation.localServersDown))
            } else {
                line = .plain(Copy.statusOn(activeRules: situation.activeRuleCount))
            }
        case .off:
            if let trouble = situation.certificateProblem {
                line = .problem(trouble)
            } else {
                line = .plain(situation.activeRuleCount == 0 && !status.rules.isEmpty ? Copy.statusOffNoRules : Copy.statusOff)
            }
        }
    }
}
