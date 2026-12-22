import Foundation
import ProxySwitchCore

extension Controller {
    // MARK: Language

    /// Saved in the settings file, which the engine's rules file copies: a
    /// running engine reloads and draws its pages in it from then on.
    public func setLanguage(_ choice: LanguageChoice) async -> Result<Void, ControlError> {
        await change {
            guard choice != config.language else { return .success(()) }
            var fresh = config
            fresh.language = choice
            return await commit(fresh, save: true)
        }
    }

    // MARK: The settings file changed on disk

    func settingsFileChanged() async {
        await serial {
            guard !stopping else { return }
            switch settings.load() {
            case .loaded(let fresh):
                settingsFileSeen = true
                saveBlocked = false
                configIssue = nil
                guard !fresh.isIdentical(to: config) else { return }
                if let project, case .failure(let error) = check(ProjectRules.effective(fresh, project)) {
                    configIssue = ConfigIssue(kind: .rejectedEdit, detail: error.message)
                    return
                }
                _ = await commit(fresh, save: false)
            case .missing:
                guard settingsFileSeen else { return }
                configIssue = ConfigIssue(kind: .fileMissing, detail: env.paths.settings)
            case .unreadable(let failure):
                configIssue = ConfigIssue(kind: .rejectedEdit, detail: "\(failure)")
            case .invalid(let error):
                configIssue = ConfigIssue(kind: .rejectedEdit, detail: "\(error)", read: .invalid(error))
            }
        }
    }
}
