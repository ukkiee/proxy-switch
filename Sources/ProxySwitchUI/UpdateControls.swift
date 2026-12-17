import ProxySwitchApplication
import ProxySwitchPresentation

/// The new-version line's next step while nothing runs or waits for its
/// confirmation: install the release, or open its page when it has no
/// installer or the last install failed.
public enum UpdateOffer: Equatable, Sendable {
    case install(ReleaseVersion)
    case download

    public var title: String {
        switch self {
        case .install(let version): Copy.updateTo(version.description)
        case .download: Copy.newVersionDownload
        }
    }
}

/// The settings version line's one button.
public struct SettingsVersionButton: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case check
        case install
        case download
    }

    public let action: Action
    public let title: String
    public let enabled: Bool

    public init(action: Action, title: String, enabled: Bool) {
        self.action = action
        self.title = title
        self.enabled = enabled
    }
}

/// What the settings version line shows under itself. None of these carries
/// a button of its own except the confirmation's Cancel and Update: the line's
/// one button is `SettingsVersionButton`.
public enum SettingsVersionNote: Equatable, Sendable {
    case text(String)
    /// An install's running step.
    case progress(String)
    /// Why the last install did not happen.
    case problem(String)
    /// `PanelStore.updateNeedsConfirm`'s question, the main screen's box.
    case confirm
}

extension PanelStore {
    /// The menu-bar icon's update badge: exactly while the main screen shows
    /// its new-version line, so a skipped version has neither and an install
    /// keeps both until the relaunched app is that version.
    public var showsUpdateBadge: Bool { newVersion != nil }

    /// Nil while an install runs or waits for its confirmation, and without a release.
    public var updateOffer: UpdateOffer? {
        guard let release = newVersion, updateStage == nil, !confirmingUpdate else { return nil }
        return release.package != nil && updateProblem == nil ? .install(release.version) : .download
    }

    /// The main screen's new-version line in words: the running step, or the
    /// news. Nil when the install button names the version itself.
    public var updateNoticeText: String? {
        guard let release = newVersion else { return nil }
        let version = release.version.description
        if let stage = updateStage { return Copy.updateStage(stage, version: version) }
        if case .install? = updateOffer { return nil }
        return Copy.newVersion(version)
    }

    public var settingsVersionButton: SettingsVersionButton {
        if settingsShowsUpdate {
            if let offer = updateOffer {
                return SettingsVersionButton(action: offer == .download ? .download : .install, title: offer.title, enabled: true)
            }
            // Running or confirming: the install it is about stays in place, not pressable.
            if let release = newVersion, updateProblem == nil {
                return SettingsVersionButton(action: .install, title: Copy.updateTo(release.version.description), enabled: false)
            }
            // A stopped install with no release left to offer still has its page.
            return SettingsVersionButton(action: .download, title: Copy.newVersionDownload, enabled: true)
        }
        return SettingsVersionButton(action: .check, title: Copy.checkForUpdates, enabled: updateCheckShown != .checking)
    }

    public var settingsVersionNote: SettingsVersionNote? {
        if settingsShowsUpdate {
            if let stage = updateStage, let release = newVersion {
                return .progress(Copy.updateStage(stage, version: release.version.description))
            }
            if confirmingUpdate { return .confirm }
            if let problem = updateProblem { return .problem(Copy.updateProblem(problem)) }
            switch updateOffer {
            case .install?: return .text(Copy.updateAvailable)
            // Download does not name the version, so the news keeps it.
            case .download?: return newVersion.map { .text(Copy.newVersion($0.version.description)) }
            case nil: return nil
            }
        }
        switch updateCheckShown {
        case .idle: return nil
        case .checking: return .text(Copy.updateChecking)
        case .answered(.newer(let newer)): return .text(Copy.newVersion(newer.description))
        case .answered(.upToDate): return .text(Copy.updateUpToDate)
        case .answered(.notChecked): return .text(Copy.updateNotChecked)
        }
    }
}
