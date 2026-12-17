import AppKit
import ProxySwitchAdapters
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import UniformTypeIdentifiers

/// Connects the Controller to the menu-bar item, the panel and the
/// onboarding window. It draws nothing itself.
@MainActor
final class AppModel: PanelActions {
    private let controller: Controller
    private let server: ControlSocketServer
    private let environment: ControllerEnvironment
    private let defaults: UserDefaults
    private let inspector: CertificateInspector
    private let certificateSetup: CertificateSetup
    private let installer: CLIInstaller
    private let notifier = Notifier()
    private let loginItem = LoginItem()
    private let http: any HTTPClient
    private let listeningPorts: any ListeningPorts
    let store: PanelStore
    private var statusItem: StatusItemController?
    private var panel: PanelController?
    private var onboarding: OnboardingController?
    private var removingCertificate = false
    /// The file being previewed and the rules revision the preview was made from.
    private var pendingImport: (data: Data, revision: Int)?
    private var probing: Task<Void, Never>?
    private var localWatch = LocalTargetWatch()
    private var certificateTimer: Timer?
    private let logFollower = RequestLogFollower()
    private var wakeObserver: NSObjectProtocol?
    /// The Controller-clock deadline `store.autoOffEndsAt` was worked out from.
    private var autoOffDeadline: Duration?
    /// Nil when the app has no version to compare (a bare `swift build`): nothing is sent then.
    private let updateCheck: UpdateCheckFlight?
    private let appVersion: ReleaseVersion?
    private let updateRecord: UpdateCheckDefaults
    /// Nil without a version to compare, as `updateCheck`.
    private let updatePreparer: SelfUpdatePreparer?
    private let updateInstall: UpdateInstallDefaults
    private var installing: Task<Void, Never>?

    private static let showRuleCountKey = "showRuleCount"
    /// Minutes, absent for never.
    private static let autoOffMinutesKey = "autoOffMinutes"
    static let onboardingFinishedKey = "onboardingFinished"
    /// How often the keychain is read again, to notice trust going away.
    private static let certificateInterval: TimeInterval = 60

    init(controller: Controller, server: ControlSocketServer, assembly: AppAssembly) {
        self.controller = controller
        self.server = server
        environment = assembly.environment
        defaults = assembly.defaults
        http = assembly.environment.http
        listeningPorts = assembly.listeningPorts
        let files = assembly.environment.fileSystem
        inspector = CertificateInspector(fileSystem: files, trust: assembly.trustReader, paths: assembly.paths)
        certificateSetup = CertificateSetup(paths: assembly.paths, pxs: assembly.pxs, commands: assembly.commands, fileSystem: files,
                                            trust: assembly.trustStore, inspector: inspector)
        installer = CLIInstaller(home: NSHomeDirectory(), path: assembly.pathVariable, target: assembly.pxs, bundleBin: assembly.bundleBin,
                                 files: assembly.links)
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(ReleaseVersion.init(bundleVersion:))
        appVersion = version
        let record = UpdateCheckDefaults(defaults: assembly.defaults)
        updateRecord = record
        updateCheck = version.map { UpdateCheckFlight(checker: UpdateChecker(feed: assembly.releaseFeed, current: $0), record: record) }
        updatePreparer = version.map {
            SelfUpdatePreparer(downloader: assembly.updateDownloader, files: assembly.updateFiles, commands: assembly.commands, current: $0)
        }
        updateInstall = UpdateInstallDefaults(defaults: assembly.defaults)
        store = PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: []), certificate: nil))
        store.actions = self
        store.appVersion = version
        updateCheck?.finished = { [weak self] answer in self?.updateCheckFinished(answer) }
        store.settings.showRuleCount = defaults.bool(forKey: Self.showRuleCountKey)
        // Only the app writes it; a value it would not write reads as never.
        store.settings.autoOff = (defaults.object(forKey: Self.autoOffMinutesKey) as? Int).flatMap(AutoOffLength.init(minutes:)).map(AutoOffSetting.after) ?? .never
        showNewVersion()
        if case .notInstalled(let pending) = UpdateAftermath.after(pending: updateInstall.load(), current: version) {
            store.updateProblem = .notInstalled(pending)
        }
        updateInstall.save(nil)
    }

    func openPanel() {
        guard let button = statusItem?.button else { return }
        panel?.open(from: button)
    }

    var panelWindow: NSWindow? { panel?.window }

    func start(background: Bool) {
        let item = StatusItemController()
        item.onLeftClick = { [weak self] button in self?.panel?.toggle(from: button) }
        item.menu = { [weak self] in self?.quickMenu() ?? NSMenu() }
        statusItem = item
        let panel = PanelController(store: store)
        panel.onOpen = { [weak self] in self?.panelOpened() }
        panel.onClose = { [weak self] in self?.panelClosed() }
        panel.itemWindow = { [weak item] in item?.window }
        self.panel = panel
        render()

        let autoOff = store.settings.autoOff
        Task {
            // Before start(), so a `pxs on` waiting for the start finds it.
            await controller.setAutoOffDefault(autoOff)
            _ = await controller.start()
            refreshCertificate()
            for await status in await controller.updates() {
                apply(status: status, certificate: store.situation.certificate)
            }
        }
        refreshCertificate()
        certificateTimer = Timer.scheduledTimer(withTimeInterval: Self.certificateInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshCertificate() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.didWake() }
        }
        checkForNewVersion()
        if !background {
            let finished = defaults.bool(forKey: Self.onboardingFinishedKey)
            if let step = OnboardingPlan.firstStep(certificate: inspector.status(), finishedBefore: finished) {
                showOnboarding(at: step)
            }
        }
    }

    /// The app opened again while it runs.
    func reopen() {
        let finished = defaults.bool(forKey: Self.onboardingFinishedKey)
        switch OnboardingPlan.reopen(onboardingVisible: onboarding?.isVisible ?? false, certificate: inspector.status(), finishedBefore: finished) {
        case .raiseOnboarding: onboarding?.bringForward()
        case .showOnboarding(let step): showOnboarding(at: step)
        case .openPanel: openPanel()
        }
    }

    /// Everything on the main actor that must stop before quitting; the
    /// caller then runs `Controller.shutdown()` and only after it stops the
    /// socket, which releases the owner lock.
    func stopForQuit() -> (Controller, ControlSocketServer) {
        probing?.cancel()
        updateCheck?.cancel()
        installing?.cancel()
        certificateTimer?.invalidate()
        return (controller, server)
    }

    private func didWake() {
        refreshCertificate()
        Task { _ = await controller.recheck() }
    }

    // MARK: State

    private func apply(status: ControllerStatus, certificate: CertificateStatus?) {
        let previous = store.situation
        // A switch just flipped counts at once, ahead of the Controller's answer.
        let rules = status.rules.map { rule in
            var rule = rule
            if let enabled = store.pendingEnabled[rule.id] { rule.enabled = enabled }
            return rule
        }
        let current = AppSituation(status: status, certificate: certificate, localServersDown: localWatch.down(rules: rules))
        // Counts end with the on period; a later one must not show them.
        if status.power != .on { store.ruleHits = nil }
        noteAutoOff(status, previous: previous.status)
        followLanguage(status.language)
        for alert in AlertPicker.alerts(from: previous, to: current, removingCertificate: removingCertificate) {
            notifier.post(alert)
        }
        store.situation = current
        render()
    }

    /// The timer on the wall clock. Statuses arrive as they are made, so the
    /// time left in one, added to now, is the deadline; it is worked out once per timer.
    private func noteAutoOff(_ status: ControllerStatus, previous: ControllerStatus) {
        if let timer = status.autoOff {
            if timer.deadline != autoOffDeadline {
                autoOffDeadline = timer.deadline
                store.autoOffEndsAt = Date().addingTimeInterval(Double(timer.remainingSeconds))
            }
        } else {
            autoOffDeadline = nil
            store.autoOffEndsAt = nil
        }
        if !status.turnedOffByTimer {
            store.autoOffEndedAt = nil
        } else if !previous.turnedOffByTimer {
            store.autoOffEndedAt = Date()
        }
    }

    /// Before anything is worded for this status: its notifications included.
    private func followLanguage(_ choice: LanguageChoice) {
        guard choice != store.settings.language else { return }
        Language.follow(choice)
        store.settings.language = choice
        onboarding?.languageChanged()
    }

    private func refreshCertificate() {
        store.settings.certificateRemovable = certificateSetup.somethingToRemove()
        apply(status: store.situation.status, certificate: inspector.status())
    }

    private func render() {
        statusItem?.render(state: IconLooks.shown(store.situation.iconState, pendingPower: store.pendingPower), title: store.situation.menuBarTitle(showRuleCount: store.settings.showRuleCount))
    }

    // MARK: Panel

    private func panelOpened() {
        refreshCertificate()
        refreshSettings()
        checkForNewVersion()
        // A form left open from last time: a server may have started since.
        if store.navigation.screen == .add { suggestPorts() }
        probing?.cancel()
        probing = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.probeTargets()
                try? await Task.sleep(for: TargetProbe.interval)
            }
        }
    }

    private func panelClosed() {
        logFollower.stop()
        probing?.cancel()
        // The icon follows a server that was down until it answers; with none down this ends at its first turn.
        probing = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: TargetProbe.interval)
                guard !Task.isCancelled, let self, await self.probeDownLocals() else { return }
            }
        }
        store.reachAnswers = [:]
        store.actionFailure = nil
        // Shown while the panel was open: told once.
        store.autoOffEndedAt = nil
        store.navigation.panelClosed()
        store.confirmingExport = false
        store.confirmingCertificateRemoval = false
    }

    /// Runs when the panel opens and then on the probe's own turns; the rule
    /// counts ride along, so they add no timer of their own.
    private func probeTargets() async {
        async let hits = controller.ruleHits()
        let answers = await answers(of: TargetProbe.targets(store.situation.status.rules.filter(\.enabled)))
        let reading = await hits
        guard !Task.isCancelled else { return }
        store.reachAnswers = answers
        switch reading {
        case .success(.counting(let counted)): store.ruleHits = RuleHitsSeen(hits: counted, readAt: Date())
        // A count that did not read is not shown as "no requests yet".
        case .success(.off), .failure: store.ruleHits = nil
        }
        localWatch.record(answers: answers)
        apply(status: store.situation.status, certificate: store.situation.certificate)
    }

    /// Checks the local servers last found down. False once none is down.
    private func probeDownLocals() async -> Bool {
        let keys = localWatch.downKeys(rules: store.situation.status.rules)
        guard !keys.isEmpty else { return false }
        let answers = await answers(of: keys)
        guard !Task.isCancelled else { return false }
        localWatch.update(answers: answers)
        apply(status: store.situation.status, certificate: store.situation.certificate)
        return !localWatch.downKeys(rules: store.situation.status.rules).isEmpty
    }

    /// `targets` and the result are keyed by `TargetProbe.key`.
    private func answers(of targets: [String]) async -> [String: Bool] {
        let client = http
        return await withTaskGroup(of: (String, Bool).self) { group in
            for target in targets {
                guard let url = URL(string: target) else { continue }
                group.addTask {
                    let reply = await client.send(HTTPRequest(url: url, route: .direct, timeout: TargetProbe.timeout))
                    return (target, TargetProbe.answered(reply))
                }
            }
            var found: [String: Bool] = [:]
            for await (target, answered) in group { found[target] = answered }
            return found
        }
    }

    private func refreshSettings() {
        store.settings.launchAtLogin = loginItem.isOn
        store.settings.launchNeedsApproval = loginItem.needsApproval
        store.settings.cliFolder = installer.installedFolder()
    }

    private func quickMenu() -> NSMenu {
        let menu = NSMenu()
        // The same version the settings line is shown for.
        for item in QuickMenu.items(power: store.situation.status.power, canCheckForUpdates: store.appVersion != nil) {
            switch item {
            case .power(let turnOn):
                menu.addItem(ClosureMenuItem(title: turnOn ? Copy.turnOn : Copy.turnOff) { [weak self] in self?.setPower(turnOn) })
            case .autoOff:
                let autoOff = NSMenuItem(title: Copy.autoOff, action: nil, keyEquivalent: "")
                let choices = NSMenu()
                for choice in AutoOffSetting.choices {
                    let item = ClosureMenuItem(title: Copy.autoOffChoice(choice)) { [weak self] in self?.setAutoOff(choice) }
                    item.state = choice == store.settings.autoOff ? .on : .off
                    choices.addItem(item)
                }
                autoOff.submenu = choices
                menu.addItem(autoOff)
            case .settings:
                menu.addItem(ClosureMenuItem(title: Copy.settings) { [weak self] in self?.openSettingsFromMenu() })
            case .checkForUpdates:
                menu.addItem(ClosureMenuItem(title: Copy.checkForUpdates) { [weak self] in
                    guard let self, self.openSettingsFromMenu() else { return }
                    // After the opening: its scheduled check, when due, is already
                    // in flight and this press takes its answer (UpdateCheckFlight).
                    self.checkForUpdateNow()
                })
            case .separator:
                menu.addItem(.separator())
            case .quit:
                menu.addItem(ClosureMenuItem(title: Copy.quit) { NSApp.terminate(nil) })
            }
        }
        return menu
    }

    /// False when there is no menu-bar button to open the panel from.
    @discardableResult
    private func openSettingsFromMenu() -> Bool {
        guard let button = statusItem?.button else { return false }
        panel?.open(from: button, screen: .settings)
        return true
    }

    // MARK: PanelActions

    /// An action's failure text changes only when its answer is in: clearing
    /// it at the start would make the line blink out and back on a repeat.
    func setPower(_ on: Bool) {
        store.busy = true
        store.pendingPower = on
        render()
        Task {
            var failure: ControlError?
            if on {
                if case .failure(let error) = await controller.turnOn() { failure = error }
            } else {
                _ = await controller.turnOff()
            }
            // The onboarding window is the way out, so it opens instead of a line of text.
            if failure?.kind == .onboardingIncomplete {
                store.actionFailure = nil
                openOnboarding()
            } else {
                store.actionFailure = failure.map { Copy.failure($0) }
            }
            await showAnswer()
            store.pendingPower = nil
            store.busy = false
        }
    }

    /// The Controller's status now, in the store before a pending switch
    /// value is dropped, so the switch does not flick back in between.
    private func showAnswer() async {
        apply(status: await controller.status(), certificate: store.situation.certificate)
    }

    func setRuleEnabled(_ id: String, _ enabled: Bool) {
        store.pendingEnabled[id] = enabled
        apply(status: store.situation.status, certificate: store.situation.certificate)
        Task {
            if case .failure(let error) = await controller.setEnabled(id, enabled) {
                store.actionFailure = Copy.failure(error)
            } else {
                store.actionFailure = nil
            }
            await showAnswer()
            // A later press on the same switch has its own answer coming.
            if store.pendingEnabled[id] == enabled {
                store.pendingEnabled[id] = nil
                apply(status: store.situation.status, certificate: store.situation.certificate)
            }
        }
    }

    func useGroup(_ name: String) {
        switchGroup { await $0.useGroup(name) }
    }

    func turnGroupOff(_ name: String) {
        switchGroup { await $0.groupOff(name) }
    }

    private func switchGroup(_ run: @escaping @Sendable (Controller) async -> Result<RuleGroups.Group, ControlError>) {
        let controller = controller
        Task {
            if case .failure(let error) = await run(controller) {
                store.actionFailure = Copy.groupFailure(error)
            } else {
                store.actionFailure = nil
            }
            await showAnswer()
        }
    }

    func moveRule(_ id: String, toPosition position: Int) {
        Task {
            if case .failure(let error) = await controller.move(id, to: position) { store.actionFailure = Copy.failure(error) }
        }
    }

    /// Off the main actor: a Mac with many processes takes a few milliseconds.
    func suggestPorts() {
        let reader = listeningPorts
        Task {
            let scan = await Task.detached { reader.scan() }.value
            // Gone from the add form meanwhile: the chips would show on the next one.
            guard store.navigation.screen == .add else { return }
            store.portChips = PortChips.chips(scan, status: store.situation.status)
        }
    }

    func saveForm() {
        let editing = store.editingRule
        let rules = store.situation.status.rules
        let others = rules.filter { $0.id != editing?.id }
        let id = editing?.id ?? environment.newID()
        switch RuleFormCheck.check(store.form, id: id, source: editing?.source ?? .app, others: others) {
        case .failure(let errors):
            store.formErrors = errors
            if !errors.of(.headers).isEmpty {
                store.form.showsAdvanced = true
            }
        case .success(let rule):
            store.formErrors = FormErrors()
            store.formFailure = nil
            // The form's own check passed, so the list shows the rule at
            // once and the Controller's save (it restarts routing) runs behind it.
            let form = store.form
            let screen = store.navigation.screen
            store.savingRule = rule
            store.back()
            let below = store.navigation.screen
            Task {
                let result = if let editing { await controller.replace(id: editing.id, with: rule) } else { await controller.add(rule) }
                await showAnswer()
                store.savingRule = nil
                guard case .failure(let error) = result else {
                    store.actionFailure = nil
                    return
                }
                // Back to the form as it was left, unless the user has moved on
                // from the screen the form returned to (the main one or the log).
                if store.navigation.screen == below {
                    store.form = form
                    store.navigation.push(screen)
                    store.formFailure = Copy.failure(error)
                } else {
                    store.actionFailure = Copy.failure(error)
                }
            }
        }
    }

    func deleteRule(_ id: String) {
        store.removingRule = id
        store.back()
        Task {
            let result = await controller.unmap(id)
            await showAnswer()
            if store.removingRule == id { store.removingRule = nil }
            if case .failure(let error) = result {
                store.actionFailure = Copy.failure(error)
            } else {
                store.actionFailure = nil
            }
        }
    }

    func refreshLog() {
        Task {
            switch await controller.recentRequests() {
            case .success(let records): receiveLog(records)
            case .failure: store.receiveLogRows([])
            }
        }
    }

    func followLog() async {
        let controller = controller
        await logFollower.follow(
            showing: { [weak self] in
                guard let self else { return false }
                return self.panel?.isOpen == true && self.store.navigation.screen == .log && !self.store.logPaused
            },
            fetch: {
                if case .success(let records) = await controller.recentRequests() { return records }
                return nil
            },
            deliver: { [weak self] records in self?.receiveLog(records) })
    }

    private func receiveLog(_ records: JSONValue) {
        let status = store.situation.status
        store.receiveLogRows(RequestLog.rows(records, rules: status.rules + (status.projectRules?.rules ?? []), timeZone: .current))
    }

    func clearLog() {
        Task {
            switch await controller.clearRecentRequests() {
            case .success:
                store.logFeed = RequestFeed()
                store.logCleared = true
                store.logFailure = nil
            case .failure(let error):
                store.logFailure = Copy.failure(error)
            }
        }
    }

    func setPhone(_ on: Bool) {
        store.pendingPhone = on
        Task {
            if on {
                switch await controller.phoneOn(port: nil) {
                case .success: store.phoneFailure = nil
                case .failure(let error): store.phoneFailure = Copy.failure(error.kind)
                }
            } else {
                _ = await controller.phoneOff()
                store.phoneFailure = nil
            }
            await showAnswer()
            store.pendingPhone = nil
            if on, store.situation.status.phone?.state == .open { newPhonePairing() }
        }
    }

    func newPhonePairing() {
        Task {
            // notFound: the connection closed meanwhile, which the screen already shows.
            if case .failure(let error) = await controller.phonePairing(), error.kind != .notFound { store.phoneFailure = Copy.failure(error.kind) }
            await showAnswer()
        }
    }

    func disconnectPhone(_ device: String) {
        Task {
            if case .failure(let error) = await controller.phoneDisconnect(device) { store.phoneFailure = Copy.failure(error.kind) }
            await showAnswer()
        }
    }

    func refreshPhone() {
        Task {
            await controller.refreshPhone()
            await showAnswer()
        }
    }

    // MARK: New version

    /// Sends the check when the record says it is due; called only at start
    /// and when the panel opens.
    private func checkForNewVersion() {
        updateCheck?.check(.scheduled)
    }

    func checkForUpdateNow() {
        guard let updateCheck else { return }
        store.updateCheckShown = .checking
        updateCheck.check(.asked)
    }

    private func updateCheckFinished(_ answer: UpdateCheckAnswer?) {
        if let answer { store.updateCheckShown = .answered(answer) }
        showNewVersion()
    }

    private func showNewVersion() {
        store.newVersion = appVersion.flatMap { updateRecord.load().notice(current: $0) }
        if store.newVersion == nil { store.confirmingUpdate = false }
    }

    func openReleasePage() {
        store.updateProblem = nil
        NSWorkspace.shared.open(store.newVersion?.page ?? ReleaseSource.releasesPage)
    }

    func installUpdate() {
        guard installing == nil, let preparer = updatePreparer, let release = store.newVersion, let package = release.package else { return }
        if store.updateNeedsConfirm, !store.confirmingUpdate {
            store.confirmingUpdate = true
            return
        }
        store.confirmingUpdate = false
        store.updateProblem = nil
        store.updateStage = .downloading
        // Read now, not at launch: the bundle may have been moved since.
        let bundlePath = Bundle.main.bundlePath
        installing = Task { [weak self] in
            let result = await preparer.prepare(version: release.version, package: package, bundlePath: bundlePath) { [weak self] stage in
                await self?.showUpdateStage(stage)
            }
            guard let self else { return }
            switch result {
            case .failure(let failure):
                self.stopInstall(.stopped(failure))
            case .success(let prepared):
                // Quitting meanwhile cancelled this: the app ends without the swap.
                if Task.isCancelled {
                    preparer.files.remove(prepared.stage)
                    return
                }
                self.relaunch(into: prepared, files: preparer.files)
            }
        }
    }

    func cancelUpdate() {
        store.confirmingUpdate = false
    }

    private func showUpdateStage(_ stage: UpdateStage) {
        store.updateStage = stage
    }

    private func stopInstall(_ problem: UpdateProblem) {
        installing = nil
        store.updateStage = nil
        store.updateProblem = problem
    }

    /// The waiter starts before the normal quit and swaps the bundles only
    /// once this process has ended, so quitting puts the system settings back first.
    private func relaunch(into prepared: PreparedUpdate, files: any UpdateFiles) {
        store.updateStage = .restarting
        updateInstall.save(prepared.version)
        do {
            _ = try DetachedLauncher.launch(UpdateSwap.shell, UpdateSwap.arguments(prepared, waitingFor: getpid()))
        } catch {
            updateInstall.save(nil)
            files.remove(prepared.stage)
            stopInstall(.stopped(.waiter(error.reason)))
            return
        }
        NSApp.terminate(nil)
    }

    func skipNewVersion() {
        guard let release = store.newVersion else { return }
        var record = updateRecord.load()
        record.skipped = release.version
        updateRecord.save(record)
        showNewVersion()
    }

    func setLaunchAtLogin(_ on: Bool) {
        loginItem.set(on)
        refreshSettings()
    }

    func setShowRuleCount(_ on: Bool) {
        defaults.set(on, forKey: Self.showRuleCountKey)
        store.settings.showRuleCount = on
        render()
    }

    /// Kept for the next start too. While on, the running timer is replaced from now.
    func setAutoOff(_ setting: AutoOffSetting) {
        switch setting {
        case .never: defaults.removeObject(forKey: Self.autoOffMinutesKey)
        case .after(let length): defaults.set(length.minutes, forKey: Self.autoOffMinutesKey)
        }
        store.settings.autoOff = setting
        Task { await controller.setAutoOffDefault(setting) }
    }

    func setLanguage(_ choice: LanguageChoice) {
        Task {
            if case .failure(let error) = await controller.setLanguage(choice) {
                store.settings.languageFailure = Copy.failure(error)
            } else {
                store.settings.languageFailure = nil
            }
            await showAnswer()
        }
    }

    func chooseImportFile() {
        store.importFailure = nil
        let open = NSOpenPanel()
        open.allowedContentTypes = [.json]
        open.allowsMultipleSelection = false
        open.level = .popUpMenu + 1
        panel?.holdOpen(true)
        NSApp.activate()
        let answer = open.runModal()
        panel?.holdOpen(false)
        guard answer == .OK, let url = open.url else { return }
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            store.importFailure = Copy.importUnreadable(error.localizedDescription)
            return
        }
        let status = store.situation.status
        switch ImportPreview.make(data: data, current: status.rules) {
        case .success(let preview):
            pendingImport = (data, status.revision)
            store.importPreview = preview
            store.navigation.push(.importPreview)
        case .failure(let failure):
            store.importFailure = failure.message
        }
    }

    func confirmImport() {
        guard let pending = pendingImport else { return }
        store.busy = true
        Task {
            let result = await controller.importRules(pending.data, replace: false, apply: true, previewedAt: pending.revision)
            store.busy = false
            switch result {
            case .success:
                pendingImport = nil
                store.importPreview = nil
                store.back()
            case .failure(let error) where error.kind == .changedSincePreview:
                // The preview is made again from the rules as they are now.
                let now = await controller.status()
                switch ImportPreview.make(data: pending.data, current: now.rules) {
                case .success(let preview):
                    pendingImport = (pending.data, now.revision)
                    store.importPreview = preview
                    store.importFailure = Copy.failure(error)
                case .failure(let failure):
                    pendingImport = nil
                    store.importFailure = failure.message
                }
            case .failure(let error):
                store.importFailure = Copy.failure(error)
            }
        }
    }

    func export(omitHeaderValues: Bool) {
        Task {
            let (data, carries) = await controller.exportRules(omitHeaderValues: omitHeaderValues)
            // The warning follows what is about to be written, not the list
            // the button was drawn from: the rules can change in between.
            if ExportDecision.decide(carriesHeaderValues: carries, omitted: omitHeaderValues, warned: store.confirmingExport) == .warnFirst {
                store.confirmingExport = true
                return
            }
            let save = NSSavePanel()
            save.allowedContentTypes = [.json]
            save.nameFieldStringValue = "proxy-switch-rules.json"
            save.level = .popUpMenu + 1
            panel?.holdOpen(true)
            NSApp.activate()
            let answer = save.runModal()
            panel?.holdOpen(false)
            store.confirmingExport = false
            guard answer == .OK, let url = save.url else { return }
            do {
                try data.write(to: url, options: .atomic)
                store.settings.exportMessage = Copy.exportDone
            } catch {
                store.settings.exportMessage = error.localizedDescription
            }
        }
    }

    func removeCertificate() {
        removingCertificate = true
        store.confirmingCertificateRemoval = false
        Task {
            if case .failure(let error) = await controller.beginCertificateChange() {
                removingCertificate = false
                store.settings.certificateMessage = Copy.failure(error)
                return
            }
            let outcome = await certificateSetup.remove()
            await controller.endCertificateChange()
            refreshCertificate()
            removingCertificate = false
            switch outcome {
            case .removed: store.settings.certificateMessage = Copy.certificateRemoved
            case .incomplete(let reason): store.settings.certificateMessage = Copy.certificateRemoveFailed(reason)
            }
        }
    }

    func renewCertificate() {
        store.confirmingCertificateRenewal = false
        panel?.close()
        showOnboarding(at: .certificate, purpose: .renewal)
        onboarding?.renewCertificate()
    }

    func openOnboarding() {
        panel?.close()
        let finished = defaults.bool(forKey: Self.onboardingFinishedKey)
        showOnboarding(at: OnboardingPlan.firstStep(certificate: inspector.status(), finishedBefore: finished) ?? .certificate)
    }

    func installCLI() {
        let result = installer.install()
        store.settings.cliShellLine = result.shellLine
        store.settings.cliMessage = CLIMessages.describe(result)
        refreshSettings()
    }

    func uninstallCLI() {
        _ = installer.uninstall()
        store.settings.cliMessage = nil
        store.settings.cliShellLine = nil
        refreshSettings()
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func quit() {
        NSApp.terminate(nil)
    }

    // MARK: Onboarding

    private func showOnboarding(at step: OnboardingStep, purpose: OnboardingPurpose = .setup) {
        if onboarding == nil {
            onboarding = OnboardingController(setup: certificateSetup, controller: controller, installer: installer, notifier: notifier, defaults: defaults,
                                              certificateChanged: { [weak self] in self?.refreshCertificate() },
                                              // The old CA's trust goes before the new one's arrives: no news.
                                              replacingCertificate: { [weak self] on in self?.removingCertificate = on },
                                              copy: { [weak self] text in self?.copy(text) })
        }
        onboarding?.show(at: step, certificateReady: inspector.status().isUsable, purpose: purpose)
    }
}

enum CLIMessages {
    static func describe(_ result: CLIInstallResult) -> String? {
        if result.shellLine != nil { return Copy.cliNoFolder }
        var lines = result.taken.map(Copy.cliNameTaken)
        lines += result.failures
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// An NSMenuItem that runs a closure.
@MainActor
final class ClosureMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(title: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not from a nib") }

    @objc private func fire() {
        run()
    }
}
