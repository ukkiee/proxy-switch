import Foundation
import Observation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation

/// What the panel's buttons ask the app to do. The app implements it; the
/// render tool leaves it out, so nothing runs while pictures are drawn.
@MainActor
public protocol PanelActions: AnyObject {
    func setPower(_ on: Bool)
    func setRuleEnabled(_ id: String, _ enabled: Bool)
    /// The group's rules on and every other group's off, in one save.
    func useGroup(_ name: String)
    func turnGroupOff(_ name: String)
    func moveRule(_ id: String, toPosition position: Int)
    func saveForm()
    /// Reads the listening ports once for the add form; the answer lands in `portChips`.
    func suggestPorts()
    func deleteRule(_ id: String)
    func refreshLog()
    func setLaunchAtLogin(_ on: Bool)
    func setShowRuleCount(_ on: Bool)
    func setAutoOff(_ setting: AutoOffSetting)
    func setLanguage(_ choice: LanguageChoice)
    func chooseImportFile()
    func confirmImport()
    func export(omitHeaderValues: Bool)
    func removeCertificate()
    func openOnboarding()
    func installCLI()
    func uninstallCLI()
    func copy(_ text: String)
    func quit()
    func setPhone(_ on: Bool)
    /// A new one-time code for the QR code; the earlier one stops working.
    func newPhonePairing()
    func disconnectPhone(_ device: String)
    /// Reads which devices paired since; asked while the phone screen shows.
    func refreshPhone()
}

public enum PanelSurface: Sendable {
    /// The real panel.
    case glass
    /// For offscreen pictures, where a glass effect draws nothing.
    case standIn
}

public struct SettingsState: Equatable, Sendable {
    public var launchAtLogin = false
    public var launchNeedsApproval = false
    public var showRuleCount = false
    public var autoOff: AutoOffSetting = .never
    /// The settings file's pick, as the Controller last reported it.
    public var language: LanguageChoice = .system
    public var languageFailure: String?
    public var cliFolder: String?
    public var cliMessage: String?
    public var cliShellLine: String?
    public var exportMessage: String?
    public var certificateMessage: String?
    /// A CA file is left, so removal still has something to do, also when
    /// the certificate is not ready.
    public var certificateRemovable = false

    public init() {}
}

/// Everything the panel draws, in one observable place.
@MainActor
@Observable
public final class PanelStore {
    public var situation: AppSituation
    public var navigation = PanelNavigation()
    public var reachAnswers: [String: Bool] = [:]
    public var form = RuleForm()
    /// Listening ports offered under the add form's target field.
    public var portChips: [PortChip] = []
    public var formErrors = FormErrors()
    public var formFailure: String?
    public var actionFailure: String?
    /// What a switch was just set to, shown until the Controller's answer is
    /// in: a switch that waits for it looks stuck.
    public var pendingPower: Bool?
    public var pendingEnabled: [String: Bool] = [:]
    /// A rule the form just handed over, listed while the Controller saves it.
    public var savingRule: Rule?
    /// A rule being deleted, left out of the list ahead of the Controller's answer.
    public var removingRule: String?
    public var busy = false
    public var settings = SettingsState()
    public var importPreview: ImportPreview?
    public var importFailure: String?
    public var logRows: [RequestRow] = [] {
        // Row ids are places in the engine's log, which a refresh can shift.
        didSet { if logRows != oldValue { logExpanded = nil } }
    }
    public var logFilter: RequestFilter = .all
    /// The log row opened in place to show its details.
    public var logExpanded: RequestRow.ID?
    public var confirmingExport = false
    public var confirmingCertificateRemoval = false
    /// When the running auto-off timer ends, on the wall clock.
    public var autoOffEndsAt: Date?
    /// When the timer turned routing off, until the panel has shown it and
    /// closed, or routing turns on again.
    public var autoOffEndedAt: Date?
    public let surface: PanelSurface
    public weak var actions: (any PanelActions)?

    public init(situation: AppSituation, surface: PanelSurface = .glass) {
        self.situation = situation
        self.surface = surface
    }

    public var header: HeaderModel { HeaderModel(situation) }
    public var rows: [RuleRow] { RuleRows.rows(situation.status.rules, saving: savingRule, removing: removingRule, answers: reachAnswers) }
    public var groupItems: [GroupMenuItem] { GroupMenu.items(situation.status.rules) }

    public func chooseGroup(_ item: GroupMenuItem) {
        switch item.choice {
        case .use: actions?.useGroup(item.group.name)
        case .off: actions?.turnGroupOff(item.group.name)
        }
    }

    public var editingRule: Rule? {
        guard case .edit(let id) = navigation.screen else { return nil }
        return situation.status.rules.first { $0.id == id }
    }

    public func openAdd() {
        form = RuleForm()
        clearFormMessages()
        portChips = []
        navigation.push(.add)
        actions?.suggestPorts()
    }

    public func openEdit(_ id: String) {
        guard let rule = situation.status.rules.first(where: { $0.id == id }) else { return }
        form = RuleForm(rule: rule)
        clearFormMessages()
        portChips = []
        navigation.push(.edit(ruleID: id))
    }

    public func openSettings() {
        // What an earlier visit's action said is no longer news.
        settings.certificateMessage = nil
        settings.exportMessage = nil
        settings.cliMessage = nil
        navigation.push(.settings)
    }

    /// A failed phone action, shown on the phone screen.
    public var phoneFailure: String?
    public var pendingPhone: Bool?

    public func openPhone() {
        phoneFailure = nil
        navigation.push(.phone)
        actions?.refreshPhone()
        if situation.status.phone?.state == .open, situation.status.phone?.pairURL == nil { actions?.newPhonePairing() }
    }

    public func openLog() {
        logFilter = .all
        logExpanded = nil
        navigation.push(.log)
        actions?.refreshLog()
    }

    public func back() {
        confirmingExport = false
        confirmingCertificateRemoval = false
        navigation.pop()
    }

    /// The new row's id.
    @discardableResult
    public func addHeaderRow() -> UUID {
        let row = HeaderField()
        form.headers.append(row)
        return row.id
    }

    public func removeHeaderRow(_ id: UUID) {
        form.headers.removeAll { $0.id == id }
    }

    /// For the empty state's example line.
    public func openAddWithExample() {
        form = RuleForm()
        form.pattern = Copy.emptyExamplePattern
        form.target = Copy.emptyExampleTarget
        clearFormMessages()
        portChips = []
        navigation.push(.add)
        actions?.suggestPorts()
    }

    private func clearFormMessages() {
        formErrors = FormErrors()
        formFailure = nil
    }
}

public enum OnboardingCertificatePhase: Equatable, Sendable {
    case idle
    case working
    case failed(String)
    case done
}

public enum OnboardingCLIPhase: Equatable, Sendable {
    case idle
    case installed(String)
    /// Some names were left alone or failed; the words say which.
    case partial(String)
    case noFolder(String)
}

@MainActor
public protocol OnboardingActions: AnyObject {
    func next()
    func makeCertificate()
    func installCLI()
    func skipCLI()
    func finish()
    func copy(_ text: String)
}

@MainActor
@Observable
public final class OnboardingStore {
    public var step: OnboardingStep
    public var certificate: OnboardingCertificatePhase
    public var cli: OnboardingCLIPhase = .idle
    public weak var actions: (any OnboardingActions)?

    public init(step: OnboardingStep, certificate: OnboardingCertificatePhase = .idle) {
        self.step = step
        self.certificate = certificate
    }
}
