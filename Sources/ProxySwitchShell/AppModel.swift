import AppKit
import ProxySwitchControl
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
    private let http = URLSessionHTTPClient()
    let store: PanelStore
    private var statusItem: StatusItemController?
    private var panel: PanelController?
    private var onboarding: OnboardingController?
    private var removingCertificate = false
    /// The file being previewed and the rules revision the preview was made from.
    private var pendingImport: (data: Data, revision: Int)?
    private var probing: Task<Void, Never>?
    private var localWatch = LocalTargetWatch()
    /// Clears a stale "local server down" after the panel closed.
    private var staleLocalCheck: Task<Void, Never>?
    private var certificateTimer: Timer?
    private var wakeObserver: NSObjectProtocol?

    private static let showRuleCountKey = "showRuleCount"
    static let onboardingFinishedKey = "onboardingFinished"
    /// How often the keychain is read again, to notice trust going away.
    private static let certificateInterval: TimeInterval = 60

    init(controller: Controller, server: ControlSocketServer, assembly: AppAssembly) {
        self.controller = controller
        self.server = server
        environment = assembly.environment
        defaults = assembly.defaults
        let files = LocalFileSystem()
        inspector = CertificateInspector(fileSystem: files, trust: assembly.trustReader, paths: assembly.paths)
        certificateSetup = CertificateSetup(paths: assembly.paths, pxs: assembly.pxs, commands: assembly.commands, fileSystem: files,
                                            trust: assembly.trustStore, inspector: inspector)
        installer = CLIInstaller(home: NSHomeDirectory(), path: assembly.pathVariable, target: assembly.pxs, bundleBin: assembly.bundleBin,
                                 files: assembly.links)
        store = PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: []), certificate: nil))
        store.actions = self
        store.settings.showRuleCount = defaults.bool(forKey: Self.showRuleCountKey)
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

        Task {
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
        let current = AppSituation(status: status, certificate: certificate, localServersDown: localWatch.down(at: Date()))
        for alert in AlertPicker.alerts(from: previous, to: current, removingCertificate: removingCertificate) {
            notifier.post(alert)
        }
        store.situation = current
        render()
    }

    private func refreshCertificate() {
        store.settings.certificateRemovable = certificateSetup.somethingToRemove()
        apply(status: store.situation.status, certificate: inspector.status())
    }

    private func render() {
        statusItem?.render(state: store.situation.iconState, title: store.situation.menuBarTitle(showRuleCount: store.settings.showRuleCount))
    }

    // MARK: Panel

    private func panelOpened() {
        staleLocalCheck?.cancel()
        refreshCertificate()
        refreshSettings()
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
        probing?.cancel()
        probing = nil
        localWatch.panelClosed(at: Date())
        staleLocalCheck?.cancel()
        staleLocalCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(LocalTargetWatch.staleAfter))
            guard !Task.isCancelled, let self else { return }
            self.apply(status: self.store.situation.status, certificate: self.store.situation.certificate)
        }
        store.reachAnswers = [:]
        store.actionFailure = nil
        store.navigation.reset()
        store.confirmingExport = false
        store.confirmingCertificateRemoval = false
    }

    private func probeTargets() async {
        let targets = TargetProbe.targets(store.situation.status.rules.filter(\.enabled))
        let client = http
        let answers = await withTaskGroup(of: (String, Bool).self) { group in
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
        guard !Task.isCancelled else { return }
        store.reachAnswers = answers
        localWatch.record(answers: answers, rules: store.situation.status.rules)
        apply(status: store.situation.status, certificate: store.situation.certificate)
    }

    private func refreshSettings() {
        store.settings.launchAtLogin = loginItem.isOn
        store.settings.launchNeedsApproval = loginItem.needsApproval
        store.settings.cliFolder = installer.installedFolder()
    }

    private func quickMenu() -> NSMenu {
        let menu = NSMenu()
        let on = store.situation.status.power == .on || store.situation.status.power == .turningOn
        menu.addItem(ClosureMenuItem(title: on ? Copy.turnOff : Copy.turnOn) { [weak self] in self?.setPower(!on) })
        menu.addItem(ClosureMenuItem(title: Copy.settings + "…") { [weak self] in
            guard let self, let button = self.statusItem?.button else { return }
            self.panel?.open(from: button, screen: .settings)
        })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: Copy.quit) { NSApp.terminate(nil) })
        return menu
    }

    // MARK: PanelActions

    func setPower(_ on: Bool) {
        store.actionFailure = nil
        store.busy = true
        Task {
            if on {
                if case .failure(let error) = await controller.turnOn() { store.actionFailure = Copy.failure(error.kind) }
            } else {
                _ = await controller.turnOff()
            }
            store.busy = false
        }
    }

    func setRuleEnabled(_ id: String, _ enabled: Bool) {
        store.actionFailure = nil
        Task {
            if case .failure(let error) = await controller.setEnabled(id, enabled) { store.actionFailure = Copy.failure(error.kind) }
        }
    }

    func moveRule(_ id: String, toPosition position: Int) {
        Task {
            if case .failure(let error) = await controller.move(id, to: position) { store.actionFailure = Copy.failure(error.kind) }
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
            if errors.of(.headers).isEmpty == false || errors.of(.regexHosts).isEmpty == false || errors.of(.stripPrefix).isEmpty == false {
                store.form.showsAdvanced = true
            }
        case .success(let rule):
            store.formErrors = FormErrors()
            store.formFailure = nil
            store.busy = true
            Task {
                let result = if let editing { await controller.replace(id: editing.id, with: rule) } else { await controller.add(rule) }
                store.busy = false
                switch result {
                case .success: store.back()
                case .failure(let error): store.formFailure = Copy.failure(error.kind)
                }
            }
        }
    }

    func deleteRule(_ id: String) {
        Task {
            switch await controller.unmap(id) {
            case .success: store.back()
            case .failure(let error): store.formFailure = Copy.failure(error.kind)
            }
        }
    }

    func refreshLog() {
        Task {
            switch await controller.recentRequests() {
            case .success(let records): store.logRows = RequestLog.rows(records, timeZone: .current)
            case .failure: store.logRows = []
            }
        }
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
                    store.importFailure = Copy.failure(error.kind)
                case .failure(let failure):
                    pendingImport = nil
                    store.importFailure = failure.message
                }
            case .failure(let error):
                store.importFailure = Copy.failure(error.kind)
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
                store.settings.certificateMessage = Copy.failure(error.kind)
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

    private func showOnboarding(at step: OnboardingStep) {
        if onboarding == nil {
            onboarding = OnboardingController(setup: certificateSetup, controller: controller, installer: installer, notifier: notifier, defaults: defaults,
                                              certificateChanged: { [weak self] in self?.refreshCertificate() },
                                              copy: { [weak self] text in self?.copy(text) })
        }
        onboarding?.show(at: step, certificateReady: inspector.status() == .ready)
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
