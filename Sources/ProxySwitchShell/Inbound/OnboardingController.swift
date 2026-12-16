import AppKit
import ProxySwitchApplication
import ProxySwitchPresentation
import ProxySwitchUI
import SwiftUI

/// The onboarding window and its steps. The certificate step does not move
/// on until the state read back is ready.
@MainActor
final class OnboardingController: NSObject, OnboardingActions, NSWindowDelegate {
    private let setup: CertificateSetup
    private let controller: Controller
    private let installer: CLIInstaller
    private let notifier: Notifier
    private let certificateChanged: () -> Void
    private let copyText: (String) -> Void
    private let defaults: UserDefaults
    private let store = OnboardingStore(step: .intro)
    private var window: NSWindow?

    init(setup: CertificateSetup, controller: Controller, installer: CLIInstaller, notifier: Notifier, defaults: UserDefaults, certificateChanged: @escaping () -> Void,
         copy: @escaping (String) -> Void) {
        self.defaults = defaults
        self.setup = setup
        self.controller = controller
        self.installer = installer
        self.notifier = notifier
        self.certificateChanged = certificateChanged
        copyText = copy
        super.init()
        store.actions = self
    }

    func show(at step: OnboardingStep, certificateReady: Bool) {
        store.step = step
        if store.certificate != .working { store.certificate = certificateReady ? .done : .idle }
        let window = self.window ?? makeWindow()
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    var isVisible: Bool { window?.isVisible ?? false }

    /// Brings the open window forward without moving it to another step.
    func bringForward() {
        guard let window else { return }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: OnboardingView.size), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
        languageChanged()
        return window
    }

    /// Words are read from Copy, which SwiftUI does not observe: the title
    /// and the view are made again in the language now in force.
    func languageChanged() {
        guard let window else { return }
        window.title = Copy.onboardingWindowTitle
        window.contentView = NSHostingView(rootView: OnboardingView(store: store).tint(BrandColor.color))
    }

    func next() {
        switch store.step {
        case .intro:
            store.step = .certificate
        case .certificate:
            // Read again: the certificate may have been removed from Settings
            // since this step said done.
            guard OnboardingPlan.canLeaveCertificate(setup.currentStatus()) else {
                store.certificate = .idle
                return
            }
            store.step = .cli
        case .cli:
            finish()
        }
    }

    func makeCertificate() {
        change { await $0.run() }
    }

    /// A new CA in place of one still in date; `finished` runs once it is
    /// over, however it ended.
    func renewCertificate(finished: @escaping () -> Void) {
        change(finished: finished) { await $0.renew() }
    }

    private func change(finished: @escaping () -> Void = {}, _ work: @escaping (CertificateSetup) async -> CertificateSetupOutcome) {
        guard store.certificate != .working else { return finished() }
        store.certificate = .working
        NSApp.activate()
        Task {
            defer { finished() }
            // Routing goes off first and stays off, so no engine runs on a CA
            // that is being replaced.
            if case .failure(let error) = await controller.beginCertificateChange() {
                store.certificate = .failed(Copy.failure(error))
                return
            }
            let outcome = await work(setup)
            await controller.endCertificateChange()
            certificateChanged()
            store.certificate = outcome == .ready ? .done : .failed(outcome.message ?? "")
        }
    }

    func installCLI() {
        let result = installer.install()
        if let line = result.shellLine {
            store.cli = .noFolder(line)
        } else if let message = CLIMessages.describe(result) {
            store.cli = .partial(message)
        } else {
            store.cli = .installed(result.folder ?? "")
        }
    }

    func skipCLI() {
        finish()
    }

    func finish() {
        guard OnboardingPlan.canLeaveCertificate(setup.currentStatus()) else {
            store.step = .certificate
            store.certificate = .idle
            return
        }
        defaults.set(true, forKey: AppModel.onboardingFinishedKey)
        notifier.requestPermission()
        window?.close()
    }

    func copy(_ text: String) {
        copyText(text)
    }
}
