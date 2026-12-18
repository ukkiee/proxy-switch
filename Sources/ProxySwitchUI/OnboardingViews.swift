import SwiftUI
import ProxySwitchApplication
import ProxySwitchPresentation

/// The onboarding window: a window of its own, since the keychain's password
/// prompt would close a panel.
public struct OnboardingView: View {
    @Bindable var store: OnboardingStore
    let purpose: OnboardingPurpose

    public static let size = CGSize(width: 520, height: 440)
    /// One height for every step's icon, so the title below does not move between steps.
    private static let iconHeight: CGFloat = 46

    public init(store: OnboardingStore, purpose: OnboardingPurpose = .setup) {
        self.store = store
        self.purpose = purpose
    }

    private var renewing: Bool { purpose == .renewal }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // A renewal is one step, so there is no progress to show.
            if !renewing {
                StepDots(current: store.step)
                    .padding(.bottom, 20)
            }
            Group {
                switch store.step {
                case .intro: intro
                case .certificate: certificate
                case .cli: cli
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            buttons
        }
        .padding(28)
        .frame(width: Self.size.width, height: Self.size.height)
        .buttonStyle(PanelButtonStyle())
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "arrow.triangle.turn.up.right.circle.fill")
                .font(.system(size: 40))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, BrandColor.color)
                .frame(height: Self.iconHeight)
                .accessibilityHidden(true)
            Text(Copy.introTitle)
                .font(.title2.weight(.semibold))
            Text(Copy.introBody)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Copy.introPoints, id: \.self) { point in
                    Label(point, systemImage: "checkmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                }
            }
            .padding(.top, 4)
        }
    }

    private var certificate: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "checkmark.seal")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(BrandColor.color)
                .frame(height: Self.iconHeight)
                .accessibilityHidden(true)
            Text(renewing ? Copy.renewTitle : Copy.certificateTitle)
                .font(.title2.weight(.semibold))
            Text(renewing ? Copy.renewBody : Copy.certificateBody)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(Copy.certificateRisk)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            switch store.certificate {
            case .idle:
                EmptyView()
            case .working:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(renewing ? Copy.renewWorking : Copy.certificateWorking).foregroundStyle(.secondary)
                }
            case .failed(let message):
                Label(message, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            case .done:
                Label(renewing ? Copy.renewDone : Copy.certificateDone, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                if renewing {
                    Text(Copy.renewDoneNote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var cli: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "terminal")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(BrandColor.color)
                .frame(height: Self.iconHeight)
                .accessibilityHidden(true)
            Text(Copy.cliTitle)
                .font(.title2.weight(.semibold))
            Text(Copy.cliBody)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 5) {
                Text(Copy.cliExampleNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(Copy.cliExample)
                    .font(.system(.callout, design: .monospaced))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            switch store.cli {
            case .idle:
                EmptyView()
            case .working:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(Copy.cliInstalling)
                        .foregroundStyle(.secondary)
                }
            case .canceled:
                Label(Copy.cliInstallCanceled, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            case .installed(let folder):
                Label(Copy.cliInstalled(folder), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .partial(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            case .noFolder(let line):
                Text(Copy.cliNoFolder)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                ShellLineView(line: line) { store.actions?.copy(line) }
            }
            Text(Copy.notificationsNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack {
            Spacer()
            switch store.step {
            case .intro:
                Button(Copy.next) { store.actions?.next() }
                    .buttonStyle(PanelButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
            case .certificate:
                switch store.certificate {
                case .idle:
                    Button(renewing ? Copy.certificateRenew : Copy.certificateButton) { store.actions?.makeCertificate() }
                        .buttonStyle(PanelButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                case .working:
                    Button(renewing ? Copy.certificateRenew : Copy.certificateButton) {}
                        .disabled(true)
                case .failed:
                    Button(Copy.retry) { store.actions?.makeCertificate() }
                        .buttonStyle(PanelButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                case .done:
                    Button(OnboardingPlan.afterCertificate(purpose) == nil ? Copy.finish : Copy.next) { store.actions?.next() }
                        .buttonStyle(PanelButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                }
            case .cli:
                switch store.cli {
                case .idle, .working, .canceled:
                    let working = store.cli == .working
                    Button(Copy.skip) { store.actions?.skipCLI() }
                        .disabled(working)
                    Button(store.cli == .canceled ? Copy.retry : Copy.cliInstall) { store.actions?.installCLI() }
                        .buttonStyle(PanelButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                        .disabled(working)
                case .installed, .partial, .noFolder:
                    Button(Copy.finish) { store.actions?.finish() }
                        .buttonStyle(PanelButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .controlSize(.large)
    }
}

struct StepDots: View {
    let current: OnboardingStep

    var body: some View {
        HStack(spacing: 6) {
            ForEach(OnboardingStep.allCases, id: \.self) { step in
                Capsule()
                    .fill(step.rawValue <= current.rawValue ? BrandColor.color : Color.primary.opacity(0.15))
                    .frame(width: step == current ? 22 : 8, height: 8)
            }
        }
    }
}
