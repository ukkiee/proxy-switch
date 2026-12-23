import AppKit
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
    /// The group's rules on, every other rule as it is, in one save.
    func turnGroupOn(_ name: String)
    func turnGroupOff(_ name: String)
    func moveRule(_ id: String, toPosition position: Int)
    func saveForm()
    /// Reads the listening ports once for the add form; the answer lands in `portChips`.
    func suggestPorts()
    func deleteRule(_ id: String)
    /// Fetches the request log once (the refresh while paused); the rows
    /// land through `PanelStore.receiveLogRows`.
    func refreshLog()
    /// Keeps the request log fresh while its screen shows; returns when it
    /// stops showing, the panel closes, or the calling task is cancelled.
    func followLog() async
    /// Empties the engine's request log.
    func clearLog()
    func setLaunchAtLogin(_ on: Bool)
    func setShowRuleCount(_ on: Bool)
    func setLanguage(_ choice: LanguageChoice)
    func chooseImportFile()
    func confirmImport()
    func export(omitHeaderValues: Bool)
    func removeCertificate()
    /// A new CA in place of one that still works, in the onboarding window,
    /// which stays open through the password prompts.
    func renewCertificate()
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
    /// The notice's release page in the default browser.
    func openReleasePage()
    /// Downloads, checks and installs the noticed version, then relaunches;
    /// asks first while routing or the phone connection is on.
    func installUpdate()
    func cancelUpdate()
    /// The noticed version is not told again; a later one still is.
    func skipNewVersion()
    /// One release check now, past the daily wait; the answer lands in
    /// `PanelStore.updateCheckShown`.
    func checkForUpdateNow()
}

/// The settings line's release check, as pressed.
public enum UpdateCheckShown: Equatable, Sendable {
    case idle
    case checking
    case answered(UpdateCheckAnswer)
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
    /// The settings file's pick, as the Controller last reported it.
    public var language: LanguageChoice = .system
    public var languageFailure: String?
    public var cliFolder: String?
    /// Set while an install or uninstall runs; its buttons wait.
    public var cliWork: CLIWork?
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
    public var situation: AppSituation {
        didSet {
            // The shown answer follows the rules it was worked out from.
            if let tested = addressTested, situation.status.rules != oldValue.status.rules
                || situation.status.projectRules != oldValue.status.projectRules {
                addressTestShown = AddressTestShown.run(tested.text, method: tested.method, graphQL: tested.graphQL, status: situation.status)
            }
        }
    }
    public var navigation = PanelNavigation()
    /// The address test's field and method, as typed; worked out only by `runAddressTest()`.
    public var addressTestText = ""
    public var addressTestMethod: RuleMethod = .GET
    /// The GraphQL name field, there only while the answer hangs on one (`AddressTestLines.asksGraphQLName`).
    public var addressTestGraphQL = ""
    /// The last answer, and the address, method and name it was for.
    public private(set) var addressTestShown: AddressTestShown?
    private var addressTested: (text: String, method: RuleMethod, graphQL: String)?
    public var reachAnswers: [String: Bool] = [:]
    /// The last read of the requests per rule; nil while routing is not on.
    public var ruleHits: RuleHitsSeen?
    public var form = RuleForm() {
        didSet { formChanged(from: oldValue) }
    }
    /// Listening ports offered under the add form's target field.
    public var portChips: [PortChip] = []
    public var formErrors = FormErrors()
    /// How many saves were refused. The form scrolls to its first error at
    /// each, so the same error said again is shown again.
    public private(set) var refusedSaves = 0
    /// The body area that has the keys. It says so itself, and only it can
    /// take that back: one taken down late says goodbye after the next has the keys.
    private var bodyWithKeys: ObjectIdentifier?
    /// A body area has the keys: Return types a line break there, so the
    /// save button does not take it.
    public var editingBody: Bool { bodyWithKeys != nil }
    /// The window the panel's fields are in (`FieldWindow`), nil without one.
    @ObservationIgnored weak var fieldWindow: NSWindow?
    /// The Controller's refusal the form on screen is back for.
    public var formRefusal: FormRefusal?
    /// Its words, said under the form.
    public var formFailure: String? { formRefusal?.words }
    /// The rule as saved elsewhere that the person was told of (`Controller.replace`).
    /// Outlives the refusal that told it: a later one, for another reason,
    /// does not take the answer back.
    @ObservationIgnored private var toldRule: Rule?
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
    public var settings = SettingsState() {
        didSet { if settings.language != oldValue.language { rewordFormErrors() } }
    }
    public var importPreview: ImportPreview?
    /// Goes up with each preview opened: an import can end after its preview
    /// was left and another opened, which it must not close (`importEnded`).
    public private(set) var importNumber = 0
    public var importFailure: String?
    public var logFeed = RequestFeed() {
        didSet {
            if let open = logExpanded, !logFeed.rows.contains(where: { $0.id == open }) { logExpanded = nil }
        }
    }
    public var logRows: [RequestRow] { logFeed.rows }
    public var logQuery = RequestQuery()
    /// The log row opened in place to show its details.
    public var logExpanded: RequestRow.ID?
    /// Stops the log screen's fetching; only the refresh button fetches then.
    public var logPaused = false
    /// The log list is scrolled away from its top, as the screen reports it.
    public var logScrolledDown = false
    /// The log was just cleared from this screen; until a request arrives.
    public var logCleared = false
    public var logFailure: String?
    public var confirmingExport = false
    public var confirmingCertificateRemoval = false
    public var confirmingCertificateRenewal = false
    /// A release newer than this app, not skipped, while checking is on.
    public var newVersion: LatestRelease?
    /// This app's version; nil when the bundle has none (a bare `swift build`),
    /// and then there is nothing to check against.
    public var appVersion: ReleaseVersion?
    public var updateCheckShown = UpdateCheckShown.idle
    /// The install's step while one runs; the notice takes no presses then.
    public var updateStage: UpdateStage?
    public var confirmingUpdate = false
    /// Why the last install did not happen, until the release page is opened.
    public var updateProblem: UpdateProblem?
    /// Installing relaunches the app, which ends routing and the phone connection.
    public var updateNeedsConfirm: Bool { header.isOn || situation.status.phone != nil }
    /// The settings version line carries the install controls: after its
    /// check found the release, and while an install runs, waits for its
    /// confirmation or has failed, which opening settings again does not clear.
    /// A launch's `notInstalled` came unasked, like an unasked notice, so it
    /// stays on the main screen.
    public var settingsShowsUpdate: Bool {
        // `stopped` is an install that ran and failed. Settings opened again
        // mid-install has no answer to lean on, so without this the line would
        // vanish with the progress and leave no reason or Download behind.
        if case .stopped = updateProblem { return true }
        guard newVersion != nil else { return false }
        if updateStage != nil || confirmingUpdate { return true }
        if case .answered(.newer) = updateCheckShown { return true }
        return false
    }
    public let surface: PanelSurface
    public weak var actions: (any PanelActions)?

    public init(situation: AppSituation, surface: PanelSurface = .glass) {
        self.situation = situation
        self.surface = surface
    }

    /// Pure and quick, so it runs on Return or the button rather than on every key.
    public func runAddressTest() {
        let text = addressTestText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else {
            addressTested = nil
            addressTestShown = nil
            return
        }
        addressTested = (text, addressTestMethod, addressTestGraphQL)
        addressTestShown = AddressTestShown.run(text, method: addressTestMethod, graphQL: addressTestGraphQL, status: situation.status)
    }

    public var header: HeaderModel { HeaderModel(situation) }
    public var rows: [RuleRow] {
        RuleRows.rows(situation.status.rules, saving: savingRule, removing: removingRule, answers: reachAnswers,
                      hits: situation.status.power == .on ? ruleHits : nil)
    }
    public var groupItems: [GroupMenuItem] { GroupMenu.items(situation.status.rules) }

    public func chooseGroup(_ item: GroupMenuItem) {
        switch item.choice {
        case .on: actions?.turnGroupOn(item.group.name)
        case .off: actions?.turnGroupOff(item.group.name)
        }
    }

    /// The groups the saved rules are in, in the list's order: the choices of
    /// the form's group menu.
    public var savedGroups: [String] { RuleGroups.groups(situation.status.rules).map(\.name) }

    /// The form's group menu; an empty name is no group. The field gives the
    /// keys up first: one that holds them goes on showing its own text, with
    /// what an input method was still composing.
    public func chooseFormGroup(_ name: String) {
        leaveFields()
        form.group = name
    }

    public var editingRule: Rule? {
        guard let id = editingID else { return nil }
        return situation.status.rules.first { $0.id == id }
    }

    /// The id the edit screen was opened on, whether or not the list still
    /// has that rule: a save from it is an edit of that rule, never a new one.
    public var editingID: String? {
        guard case .edit(let id)? = navigation.formScreen else { return nil }
        return id
    }

    /// The form checked against the list as the panel has it, and the save
    /// it asks the Controller for. `newID` is called only for an add.
    public func checkForm(newID: () -> String) -> Result<FormSave, FormErrors> {
        finishComposing()
        let id = editingID
        let (source, others, project) = judgedWith
        let form = judged(form)
        return RuleFormCheck.check(form, id: id ?? newID(), source: source, others: others, project: project).map { rule in
            var rule = rule
            // Listed while it is saved, with the switch it will be saved with (`judged`).
            if let now = editingRule { rule.enabled = now.enabled }
            return if let id { .replace(id: id, rule, opened: form.base, told: toldRule) } else { .add(rule, duplicate: form.duplicating != nil) }
        }
    }

    /// The form with what it has no field for as the list has it now: judged
    /// with the switch it was opened with, it could be refused for a clash
    /// there no longer is. Judged over the change elsewhere the person was told
    /// of too, as the next save is (`RuleForm.known`).
    private func listed(_ form: RuleForm) -> RuleForm {
        guard let now = editingRule else { return form }
        var form = form
        (form.name, form.enabled, form.known) = (now.name, now.enabled, toldRule ?? form.base)
        return form
    }

    /// The form as a save judges it. Off until the person was told, when only
    /// the list has it on: what let it be turned on elsewhere, a value an
    /// export left out, may be just what this form does not have yet. What is
    /// already said is judged again as `listed`: that adds nothing new, and a
    /// clash with another group's rule is there only while the rule is on.
    private func judged(_ form: RuleForm) -> RuleForm {
        var judged = listed(form)
        judged.known = nil
        if !form.enabled, toldRule == nil { judged.enabled = false }
        return judged
    }

    /// The errors shown, in the language there is now. A form can lie under
    /// the settings screen while that changes.
    private func rewordFormErrors() {
        guard !formErrors.isEmpty else { return }
        let (source, others, project) = judgedWith
        func found(_ form: RuleForm) -> FormErrors {
            guard case .failure(let errors) = RuleFormCheck.check(form, id: judgedID, source: source, others: others, project: project) else { return FormErrors() }
            return errors
        }
        var now = found(judged(form))
        let clash = found(listed(form))
        (now.messages[.match], now.matchClash) = (clash.messages[.match], clash.matchClash)
        guard !now.isEmpty else { return }
        now.messages = now.messages.filter { !formErrors.of($0.key).isEmpty }
        if now.of(.match).isEmpty { now.matchClash = nil }
        formErrors = now
    }

    /// Any change of the form, whichever screen made it. Errors a refused
    /// save showed are judged again against the list as saved.
    private func formChanged(from old: RuleForm) {
        // The field is still on screen here: SwiftUI takes it down after this.
        if form.hidesFields(shownFor: old) { finishComposing() }
        judgeRefusal()
        guard !formErrors.isEmpty else { return }
        let (source, others, project) = judgedWith
        let errors = RuleFormCheck.edited(formErrors, from: old, to: listed(form), id: judgedID, source: source, others: others, project: project)
        if errors != formErrors { formErrors = errors }
    }

    /// What the form is checked with, at a save and between saves alike: the
    /// saved rule's source and the lists around it as the panel has them.
    private var judgedWith: (source: RuleSource, others: [Rule], project: [Rule]) {
        let id = editingID
        return (editingRule?.source ?? (id == nil ? nil : form.base?.source) ?? .app,
                situation.status.rules.filter { $0.id != id }, situation.status.projectRules?.rules ?? [])
    }

    /// The id the form is judged under between saves: the edited rule's, or a
    /// placeholder, since a new rule gets its id at the save.
    private var judgedID: String { editingID ?? "form" }

    /// Times the methods menu asked for the GraphQL names' field; each puts the keys in it.
    public private(set) var graphQLFieldAsks = 0

    /// The methods menu's "GraphQL 이름…".
    public func askForGraphQLNames() {
        form.showsGraphQL = true
        graphQLFieldAsks += 1
    }

    /// The form changed: the Controller's refusal for a clash stays while the
    /// same clash does, takes the words of the clash there is now when that is
    /// another, and goes when none is left. Judged at any change: the rule a save
    /// compares is made of more than the match's own fields, the target too.
    private func judgeRefusal() {
        guard let refusal = formRefusal, let shown = refusal.error.matchClash else { return }
        let (source, others, _) = judgedWith
        switch (shown, RuleFormCheck.matchClash(listed(form), id: judgedID, source: source, others: others)) {
        case (_, nil):
            formRefusal = nil
        case (_, let now?):
            // Of the same kind too: the words are those of the rule in the way.
            if now == shown { break }
            formRefusal = FormRefusal(save: refusal.save, error: ControlError(refusal.error.kind, refusal.error.message, matchClash: now))
        }
    }

    public func openAdd(pattern: String = "") {
        openAdd(RuleForm(), pattern: pattern)
    }

    /// The add screen for a rule that changes requests and responses: the
    /// real server chosen and the editor under the target.
    public func openAddRewrite() {
        openAdd(RuleForm.rewriting(), pattern: "")
    }

    private func openAdd(_ start: RuleForm, pattern: String) {
        leaveFields()
        clearFormMessages()
        graphQLFieldAsks = 0
        form = start
        form.pattern = pattern
        portChips = []
        navigation.push(.add)
        actions?.suggestPorts()
    }

    public func openEdit(_ id: String) {
        guard let rule = situation.status.rules.first(where: { $0.id == id }) else { return }
        leaveFields()
        clearFormMessages()
        graphQLFieldAsks = 0
        form = RuleForm(rule: rule)
        portChips = []
        navigation.push(.edit(ruleID: id))
    }

    /// The add screen, filled with every setting of the rule being edited as
    /// saved, in the edit screen's place: cancelling goes back to where the
    /// edit screen was opened from, and nothing is made until it is saved.
    public func openDuplicate() {
        guard let rule = editingRule else { return }
        leaveFields()
        clearFormMessages()
        form = RuleForm(duplicating: rule)
        portChips = []
        navigation.replaceTop(with: .add)
    }

    public func openSettings() {
        // What an earlier visit's action said is no longer news.
        settings.certificateMessage = nil
        settings.exportMessage = nil
        settings.cliMessage = nil
        if case .answered = updateCheckShown { updateCheckShown = .idle }
        navigation.push(.settings)
    }

    /// Settings with the renewal's confirmation open, from the main screen's expiry notice.
    public func openCertificateRenewal() {
        openSettings()
        confirmingCertificateRemoval = false
        confirmingCertificateRenewal = true
    }

    /// To `screen` from outside the panel, the status item's menu for one
    /// (`PanelNavigation.jump`). The screen it covers keeps what its field was composing.
    public func jump(to screen: PanelScreen) {
        leaveFields()
        navigation.jump(to: screen)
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

    /// The screen fetches while it shows (`PanelActions.followLog`), so
    /// opening it asks for nothing.
    public func openLog() {
        logQuery = RequestQuery()
        logExpanded = nil
        logPaused = false
        logScrolledDown = false
        logCleared = false
        logFailure = nil
        navigation.push(.log)
    }

    /// The rows as the query shows them.
    public var shownLogRows: [RequestRow] { logQuery.rows(logFeed.rows) }

    /// New rows wait while the person reads: a row open, the list scrolled
    /// down, or the slowest order, where a new row would land mid-list.
    public var logHolds: Bool { logExpanded != nil || logScrolledDown || logQuery.order == .slowest }

    /// A fetch's rows. Leaves the store untouched when nothing changed.
    public func receiveLogRows(_ rows: [RequestRow]) {
        var feed = logFeed
        guard feed.receive(rows, hold: logHolds) else { return }
        logFeed = feed
        if !feed.rows.isEmpty || feed.incoming?.isEmpty == false { logCleared = false }
    }

    public func showNewLogRows() {
        logFeed.showIncoming()
    }

    public func filterLog(byRuleOf row: RequestRow) {
        guard let id = row.ruleID else { return }
        logQuery.rule = RequestRuleFilter(id: id, title: Copy.logRule(row.rule))
    }

    /// The rule in the panel's own list; a project rule or a deleted one is not.
    public func logRuleEditable(_ row: RequestRow) -> Bool {
        guard let id = row.ruleID else { return false }
        return situation.status.rules.contains { $0.id == id }
    }

    public func logRuleIsProject(_ row: RequestRow) -> Bool {
        guard let id = row.ruleID else { return false }
        return situation.status.projectRules?.rules.contains { $0.id == id } ?? false
    }

    /// The add form with the request's host in the pattern, and its GraphQL
    /// name when it has one; saving or
    /// cancelling comes back to the log.
    public func addRule(from row: RequestRow) {
        guard let pattern = row.newRulePattern else { return }
        var form = RuleForm()
        form.graphQLNames = row.graphQL ?? ""
        form.showsGraphQL = row.graphQL != nil
        openAdd(form, pattern: pattern)
    }

    public func back() {
        leaveFields()
        confirmingExport = false
        confirmingCertificateRemoval = false
        confirmingCertificateRenewal = false
        navigation.pop()
        settleShownEditor()
    }

    /// The form or its editor's screen is on top again: rows or text by the
    /// fields there are now (`RuleForm.settleBodyEditor`). The enlarged body
    /// is text either way and may have the keys.
    private func settleShownEditor() {
        switch navigation.screen {
        case .add, .edit, .rewrites: form.settleBodyEditor()
        case .main, .bodyEditor, .settings, .importPreview, .log, .phone: break
        }
    }

    /// What importing the chosen file would do, for the person to confirm.
    public func openImportPreview(_ preview: ImportPreview) {
        importNumber += 1
        importPreview = preview
        navigation.push(.importPreview)
    }

    /// The import confirmed on preview `number` is saved. Its screen goes, and
    /// only that: it may have been left while the save ran.
    public func importEnded(_ number: Int) {
        guard number == importNumber else { return }
        importPreview = nil
        if navigation.screen == .importPreview { back() }
    }

    /// The editor on its own screen, over the add or edit screen.
    public func openRewrites() {
        leaveFields()
        form.settleBodyEditor()
        navigation.push(.rewrites)
    }

    /// The shown tab's body as tall as the panel, over the screen the editor is on.
    public func openBodyEditor() {
        leaveFields()
        navigation.push(.bodyEditor)
    }

    /// The body's format menu; nil is automatic. It writes the header rows,
    /// one of which may be composing a value.
    public func chooseBodyFormat(_ format: BodyFormat?, _ side: MessageSide) {
        finishComposing()
        form.chooseBodyFormat(format, side)
    }

    /// The server's answer or one set here. The status field goes with the
    /// former, and may be composing.
    public func setAnswersDirectly(_ direct: Bool) {
        finishComposing()
        form.answersDirectly = direct
    }

    /// Keep the body or replace it (`RuleForm.setReplacesBody`).
    public func setReplacesBody(_ replaces: Bool, _ side: MessageSide) {
        finishComposing()
        form.setReplacesBody(replaces, side)
    }

    /// The panel closed (`PanelNavigation.panelClosed`). A form that stays
    /// keeps what its field was still composing.
    public func panelClosed() {
        finishComposing()
        navigation.panelClosed()
        settleShownEditor()
    }

    /// A syllable an input method has not finished is on screen but not yet
    /// in the form: SwiftUI's fields report it only when they lose the keys.
    /// It is taken as typed, before the form is read or its field goes away.
    private func finishComposing() {
        (fieldWindow?.firstResponder as? NSTextView)?.finishComposing()
    }

    /// The screen's fields are about to go: what was being composed is kept
    /// and no field has the keys. A leaving screen stays in the window while
    /// it fades, and would go on taking what is typed.
    private func leaveFields() {
        finishComposing()
        if fieldWindow?.firstResponder is NSTextView { fieldWindow?.makeFirstResponder(nil) }
        bodyWithKeys = nil
    }

    /// The body area `area` got or lost the keys, or is gone.
    func bodyArea(_ area: ObjectIdentifier, hasKeys: Bool) {
        if hasKeys {
            if bodyWithKeys != area { bodyWithKeys = area }
        } else if bodyWithKeys == area {
            bodyWithKeys = nil
        }
    }

    /// A new row at the end of the section; its id. One unnamed row at a
    /// time: asking again gives the empty one back.
    @discardableResult
    public func addRewriteRow(_ section: RewriteSection, _ side: MessageSide) -> UUID {
        if let unnamed = rows(section, side).first(where: { $0.trimmedName.isEmpty }) { return unnamed.id }
        let row = RewriteRow()
        updateRows(section, side) { $0.append(row) }
        return row.id
    }

    public func removeRewriteRow(_ id: UUID, _ section: RewriteSection, _ side: MessageSide) {
        updateRows(section, side) { $0.removeAll { $0.id == id } }
    }

    private func rows(_ section: RewriteSection, _ side: MessageSide) -> [RewriteRow] {
        let message = form.rewrite(side)
        return section == .cookies ? message.cookies : message.headers
    }

    private func updateRows(_ section: RewriteSection, _ side: MessageSide, _ change: (inout [RewriteRow]) -> Void) {
        switch (section, side) {
        case (.cookies, .request): change(&form.request.cookies)
        case (.cookies, .response): change(&form.response.cookies)
        case (_, .request): change(&form.request.headers)
        case (_, .response): change(&form.response.headers)
        }
    }

    /// Errors a save found, shown where they are: the form's own fields stay
    /// in view; an error only in the editor opens the tab that holds it, and
    /// the editor's screen when it has one.
    public func showFormErrors(_ errors: FormErrors) {
        let side = MessageSide.allCases.first(where: errors.any(on:))
        if let side { form.rewriteTab = side }
        // The group's field is under Advanced.
        if !errors.of(.group).isEmpty { form.showsAdvanced = true }
        formErrors = errors
        // The clash there is now is said under the pattern.
        if !errors.of(.match).isEmpty, formRefusal?.error.matchClash != nil { formRefusal = nil }
        refusedSaves += 1
        if side != nil, form.rewriteLayout == .separate, !errors.onForm, navigation.screen != .rewrites { openRewrites() }
    }

    /// The form as a save took it off the screen, held until the Controller's
    /// answer so a refusal can put it back.
    public struct HandedForm {
        let form: RuleForm
        let screen: PanelScreen
        /// The screen the save went back to: the main one or the log.
        let below: PanelScreen
    }

    /// Leaves the form for the screen under it while the Controller saves.
    public func handOverForm() -> HandedForm {
        let (form, screen) = (form, navigation.screen)
        back()
        return HandedForm(form: form, screen: screen, below: navigation.screen)
    }

    /// A refused form that could not come back, for the main screen's notice:
    /// it stays until it is opened again or dismissed, through the panel
    /// closing and other forms. Only the latest is held, and only in memory.
    public struct KeptForm {
        let form: RuleForm
        let screen: PanelScreen
        let refusal: FormRefusal
        /// Why it was not saved, a sentence of its own. Worded as it is shown:
        /// the language can change while the form is held.
        public var reason: String { refusal.words }

        public var notice: String { Copy.keptForm(pattern: form.pattern, reason: reason) }
    }
    public private(set) var keptForm: KeptForm?

    /// The kept form back on its screen with the reason under it. Never over
    /// another form: the notice stays while one is open.
    public func reopenKeptForm() {
        guard let kept = keptForm, navigation.formScreen == nil else { return }
        keptForm = nil
        leaveFields()
        clearFormMessages()
        form = kept.form
        form.settleBodyEditor()
        portChips = []
        navigation.push(kept.screen)
        show(kept.refusal)
        if kept.screen == .add { actions?.suggestPorts() }
    }

    public func dismissKeptForm() { keptForm = nil }

    /// The Controller refused the save `handed` was given over for: the form
    /// comes back as it was left with the reason under it, where
    /// `PanelNavigation.reopen` lets it; otherwise the main screen says why
    /// and offers it back (`keptForm`).
    public func saveRefused(_ save: FormSave, _ error: ControlError, handed: HandedForm) {
        var next = navigation
        guard next.reopen(handed.screen, leftFor: handed.below) else {
            keptForm = KeptForm(form: handed.form, screen: handed.screen, refusal: FormRefusal(save: save, error: error))
            return
        }
        // A form opened and left meanwhile may have left its own errors behind.
        clearFormMessages()
        form = handed.form
        form.settleBodyEditor()
        navigation = next
        show(FormRefusal(save: save, error: error))
    }

    /// The Controller refused a save the form's own check passed; said under the form.
    public func show(_ refusal: FormRefusal) {
        formRefusal = refusal
        toldRule = refusal.told
        refusedSaves += 1
    }

    /// For the empty state's example line.
    public func openAddWithExample() {
        openAdd(pattern: Copy.emptyExamplePattern)
        form.target = Copy.emptyExampleTarget
    }

    private func clearFormMessages() {
        formErrors = FormErrors()
        formRefusal = nil
        toldRule = nil
    }
}

/// A save the Controller refused, and why. Kept as they are rather than as
/// words, which are made in the language there is when they are shown.
public struct FormRefusal: Sendable {
    let save: FormSave
    let error: ControlError

    public init(save: FormSave, error: ControlError) {
        self.save = save
        self.error = error
    }

    public var words: String { save.failure(error) }

    /// The rule saved elsewhere told of by now: by this refusal, or by the one
    /// this save was the answer to.
    var told: Rule? {
        if let stale = error.staleEdit { return stale.now }
        guard case .replace(_, _, _, let told) = save else { return nil }
        return told
    }
}

/// What saving the form asks of the Controller, by the screen it was on.
public enum FormSave: Equatable, Sendable {
    /// The add screen. `duplicate`: a copy of another rule, held to the
    /// match judgment at the save (`Controller.add`).
    case add(Rule, duplicate: Bool)
    /// The edit screen of rule `id`. `opened`: the rule as the screen read
    /// it. `told`: the rule as saved since that it goes over knowingly
    /// (`Controller.replace`).
    case replace(id: String, Rule, opened: Rule?, told: Rule? = nil)

    /// The words under the form for the Controller's refusal of this save.
    public func failure(_ error: ControlError) -> String {
        if case .replace = self, error.kind == .notFound { return Copy.editedRuleGone }
        return Copy.failure(error)
    }
}

public enum OnboardingCertificatePhase: Equatable, Sendable {
    case idle
    case working
    case failed(String)
    case done
}

/// What the settings' pxs line is doing, for its progress words.
public enum CLIWork: Equatable, Sendable {
    case installing
    case uninstalling
}

public enum OnboardingCLIPhase: Equatable, Sendable {
    case idle
    /// Running, through a password prompt when one is needed.
    case working
    /// The password prompt was closed: nothing was installed.
    case canceled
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
