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
    private let replacingCertificate: (Bool) -> Void
    private let copyText: (String) -> Void
    private let defaults: UserDefaults
    private let store = OnboardingStore(step: .intro)
    private var window: NSWindow?
    private var purpose = OnboardingPurpose.setup
    /// How the last certificate attempt ended; nil before one ran.
    private var lastOutcome: CertificateSetupOutcome?

    /// `replacingCertificate` is told when a renewal starts and ends, so the
    /// old certificate's trust going away is not reported as lost.
    init(setup: CertificateSetup, controller: Controller, installer: CLIInstaller, notifier: Notifier, defaults: UserDefaults, certificateChanged: @escaping () -> Void,
         replacingCertificate: @escaping (Bool) -> Void, copy: @escaping (String) -> Void) {
        self.defaults = defaults
        self.setup = setup
        self.controller = controller
        self.installer = installer
        self.notifier = notifier
        self.certificateChanged = certificateChanged
        self.replacingCertificate = replacingCertificate
        copyText = copy
        super.init()
        store.actions = self
    }

    func show(at step: OnboardingStep, certificateReady: Bool, purpose: OnboardingPurpose = .setup) {
        store.step = step
        if store.certificate != .working {
            store.certificate = certificateReady && purpose == .setup ? .done : .idle
            if self.purpose != purpose { lastOutcome = nil }
            self.purpose = purpose
        }
        let window = self.window ?? makeWindow()
        languageChanged()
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
        return window
    }

    /// Words are read from Copy, which SwiftUI does not observe: the title
    /// and the view are made again in the language now in force.
    func languageChanged() {
        guard let window else { return }
        window.title = purpose == .renewal ? Copy.renewTitle : Copy.onboardingWindowTitle
        window.contentView = NSHostingView(rootView: OnboardingView(store: store, purpose: purpose).tint(BrandColor.color))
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
            if let next = OnboardingPlan.afterCertificate(purpose) {
                store.step = next
            } else {
                window?.close()
            }
        case .cli:
            finish()
        }
    }

    func makeCertificate() {
        change(OnboardingPlan.certificateWork(purpose, after: lastOutcome))
    }

    /// A new CA in place of one still in date. Call after `show` with the
    /// renewal purpose.
    func renewCertificate() {
        change(.renew)
    }

    private func change(_ work: CertificateWork) {
        guard store.certificate != .working else { return }
        store.certificate = .working
        NSApp.activate()
        let purpose = purpose
        if work == .renew { replacingCertificate(true) }
        Task {
            defer { if work == .renew { replacingCertificate(false) } }
            // Routing goes off first and stays off, so no engine runs on a CA
            // that is being replaced.
            if case .failure(let error) = await controller.beginCertificateChange() {
                lastOutcome = nil
                store.certificate = .failed(Copy.failure(error))
                return
            }
            let outcome = switch work {
            case .make: await setup.run()
            case .renew: await setup.renew()
            }
            await controller.endCertificateChange()
            lastOutcome = outcome
            certificateChanged()
            store.certificate = outcome == .ready ? .done : .failed(outcome.message(for: purpose) ?? "")
        }
    }

    func installCLI() {
        guard store.cli != .working else { return }
        store.cli = .working
        let prompt = Copy.cliInstallPasswordPrompt
        Task {
            let result = await installer.install(passwordPrompt: prompt)
            if let line = result.shellLine {
                store.cli = .noFolder(line)
            } else if result.password == .canceled {
                store.cli = .canceled
            } else if let message = CLIMessages.describe(result) {
                store.cli = .partial(message)
            } else {
                store.cli = .installed(result.folder ?? "")
            }
        }
    }

    func skipCLI() {
        guard store.cli != .working else { return }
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
