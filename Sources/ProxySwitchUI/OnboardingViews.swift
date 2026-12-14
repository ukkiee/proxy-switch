import SwiftUI
import ProxySwitchControl
import ProxySwitchPresentation

/// The onboarding window: a window of its own, since the keychain's password
/// prompt would close a panel.
public struct OnboardingView: View {
    @Bindable var store: OnboardingStore

    public static let size = CGSize(width: 520, height: 440)

    public init(store: OnboardingStore) {
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepDots(current: store.step)
                .padding(.bottom, 20)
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
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Color.accentColor)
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
                .foregroundStyle(Color.accentColor)
            Text(Copy.certificateTitle)
                .font(.title2.weight(.semibold))
            Text(Copy.certificateBody)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Label(Copy.certificateRisk, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            switch store.certificate {
            case .idle:
                EmptyView()
            case .working:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(Copy.certificateWorking).foregroundStyle(.secondary)
                }
            case .failed(let message):
                Label(message, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            case .done:
                Label(Copy.certificateDone, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        }
    }

    private var cli: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "terminal")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text(Copy.cliTitle)
                .font(.title2.weight(.semibold))
            Text(Copy.cliBody)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            switch store.cli {
            case .idle:
                EmptyView()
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
                    .keyboardShortcut(.defaultAction)
            case .certificate:
                switch store.certificate {
                case .idle:
                    Button(Copy.certificateButton) { store.actions?.makeCertificate() }
                        .keyboardShortcut(.defaultAction)
                case .working:
                    Button(Copy.certificateButton) {}
                        .disabled(true)
                case .failed:
                    Button(Copy.retry) { store.actions?.makeCertificate() }
                        .keyboardShortcut(.defaultAction)
                case .done:
                    Button(Copy.next) { store.actions?.next() }
                        .keyboardShortcut(.defaultAction)
                }
            case .cli:
                if store.cli == .idle {
                    Button(Copy.skip) { store.actions?.skipCLI() }
                    Button(Copy.cliInstall) { store.actions?.installCLI() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(Copy.finish) { store.actions?.finish() }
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
                    .fill(step.rawValue <= current.rawValue ? Color.accentColor : Color.primary.opacity(0.15))
                    .frame(width: step == current ? 22 : 8, height: 8)
            }
        }
    }
}
