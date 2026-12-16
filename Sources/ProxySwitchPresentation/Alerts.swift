import Foundation
import ProxySwitchApplication

/// The only three things the app posts a notification for.
public enum AppAlert: Equatable, Sendable {
    /// `remaining`: services the restore could not put back.
    case engineExited(remaining: [String])
    /// `services` were put back; `remaining` could not be.
    case leftoverRestored(services: [String], remaining: [String])
    case trustLost

    public var title: String {
        switch self {
        case .engineExited: Copy.alertEngineExitedTitle
        case .leftoverRestored(_, let remaining): remaining.isEmpty ? Copy.alertLeftoverTitle : Copy.alertLeftoverIncompleteTitle
        case .trustLost: Copy.alertTrustLostTitle
        }
    }

    public var body: String {
        switch self {
        case .engineExited(let remaining): remaining.isEmpty ? Copy.alertEngineExitedBody : Copy.alertEngineExitedIncompleteBody(remaining)
        case .leftoverRestored(let services, let remaining):
            remaining.isEmpty ? Copy.alertLeftoverBody(services) : Copy.alertLeftoverIncompleteBody(restored: services, remaining: remaining)
        case .trustLost: Copy.alertTrustLostBody
        }
    }
}

public enum AlertPicker {
    /// What changed from `previous` to `current` that is worth a notification.
    /// `removingCertificate`: the person asked to remove or replace it, so
    /// its trust going away is no news. Trust already gone at launch (no previous
    /// reading), or never there (onboarding not finished), is shown by the
    /// icon and the onboarding window, not posted.
    public static func alerts(from previous: AppSituation?, to current: AppSituation, removingCertificate: Bool) -> [AppAlert] {
        var alerts: [AppAlert] = []
        if isEngineExit(current), !(previous.map(isEngineExit) ?? false) {
            alerts.append(.engineExited(remaining: current.status.problem?.restore?.remaining ?? []))
        }
        let before = previous?.status.notices.filter { $0.kind == .leftoverRestored }.count ?? 0
        let leftovers = current.status.notices.filter { $0.kind == .leftoverRestored }
        for notice in leftovers.dropFirst(before) {
            alerts.append(.leftoverRestored(services: notice.services, remaining: notice.remaining))
        }
        if current.trustLost, !removingCertificate, previous?.certificate?.isUsable == true {
            alerts.append(.trustLost)
        }
        return alerts
    }

    private static func isEngineExit(_ situation: AppSituation) -> Bool {
        situation.status.power == .problem && situation.status.problem?.kind == .engineExited
    }
}
