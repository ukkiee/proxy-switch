import SwiftUI
import ProxySwitchControl
import ProxySwitchCore
import ProxySwitchPresentation

/// The panel's measures.
public enum PanelLook {
    public static let width: CGFloat = 380
    public static let padding: CGFloat = 16
    public static let cornerRadius: CGFloat = 20
    public static let openDuration: TimeInterval = 0.2
    public static let closeDuration: TimeInterval = 0.15
    public static let screenDuration: TimeInterval = 0.25
    /// How far the panel drops while it fades in.
    public static let openDrop: CGFloat = 8
    public static let ruleRowHeight: CGFloat = 46
    /// The rule list scrolls past this; about seven rows.
    public static let ruleListMaxHeight: CGFloat = 330
    public static let logMaxHeight: CGFloat = 420
}

/// The panel's frame: the shown screen on one surface. A deeper screen
/// slides in from the right and going back slides it out to the right.
public struct PanelRootView: View {
    @Bindable var store: PanelStore
    let reduceMotion: Bool
    let onHeight: (CGFloat) -> Void

    public init(store: PanelStore, reduceMotion: Bool = false, onHeight: @escaping (CGFloat) -> Void = { _ in }) {
        self.store = store
        self.reduceMotion = reduceMotion
        self.onHeight = onHeight
    }

    public var body: some View {
        ZStack(alignment: .top) {
            screen
                .id(store.navigation.screen)
                .transition(transition)
        }
        .frame(width: PanelLook.width, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(RoundedRectangle(cornerRadius: PanelLook.cornerRadius, style: .continuous))
        .modifier(PanelSurfaceModifier(surface: store.surface))
        .animation(.easeInOut(duration: PanelLook.screenDuration), value: store.navigation.screen)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: onHeight)
    }

    @ViewBuilder private var screen: some View {
        switch store.navigation.screen {
        case .main: MainScreen(store: store)
        case .add, .edit: RuleFormScreen(store: store)
        case .settings: SettingsScreen(store: store)
        case .importPreview: ImportPreviewScreen(store: store)
        case .log: LogScreen(store: store)
        }
    }

    private var transition: AnyTransition {
        if reduceMotion { return .opacity }
        let forward = store.navigation.isForward
        return .asymmetric(insertion: .move(edge: forward ? .trailing : .leading), removal: .move(edge: forward ? .leading : .trailing))
    }
}

public struct PanelSurfaceModifier: ViewModifier {
    let surface: PanelSurface
    @Environment(\.colorScheme) private var scheme

    public init(surface: PanelSurface) {
        self.surface = surface
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PanelLook.cornerRadius, style: .continuous)
        switch surface {
        case .glass:
            content.glassEffect(.regular, in: .rect(cornerRadius: PanelLook.cornerRadius))
        case .standIn:
            content
                .background(scheme == .dark ? Color(white: 0.12).opacity(0.92) : Color(white: 0.97).opacity(0.92), in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        }
    }
}

// MARK: Main screen

struct MainScreen: View {
    @Bindable var store: PanelStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HeaderView(store: store)
            if let issue = store.header.configIssue {
                Label(issue, systemImage: "doc.badge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let project = store.header.projectLine {
                Label(project, systemImage: "folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let failure = store.actionFailure {
                Label(failure, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider().opacity(0.6)
            if store.rows.isEmpty {
                EmptyRulesView(store: store)
            } else {
                RuleListView(store: store)
            }
            Divider().opacity(0.6)
            HStack(spacing: 8) {
                // The empty state has its own add button.
                if !store.rows.isEmpty {
                    Button {
                        store.openAdd()
                    } label: {
                        Label(Copy.addRule, systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                }
                Spacer()
                IconButton(symbol: "clock.arrow.circlepath", help: Copy.recentRequests) { store.openLog() }
                IconButton(symbol: "gearshape", help: Copy.settings) { store.openSettings() }
            }
            .font(.callout)
        }
        .padding(PanelLook.padding)
    }
}

struct HeaderView: View {
    @Bindable var store: PanelStore

    var body: some View {
        let header = store.header
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: IconLooks.look(store.situation.iconState).symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(iconColor)
                    .symbolEffect(.pulse, isActive: store.situation.iconState == .turningOn)
                    .frame(width: 24)
                Text(Copy.appName)
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Toggle("", isOn: Binding(get: { header.isOn }, set: { store.actions?.setPower($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .accessibilityLabel(Text(Copy.powerSwitchLabel))
                    .disabled(!header.switchEnabled || store.busy)
            }
            switch header.line {
            case .plain(let text):
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .problem(let problem):
                ProblemBox(problem: problem, showsCertificateButton: store.situation.trustLost) { store.actions?.openOnboarding() }
            }
        }
    }

    private var iconColor: Color {
        switch IconLooks.look(store.situation.iconState).tint {
        case .menuBar: .secondary
        case .accent: .accentColor
        case .orange: .orange
        }
    }
}

struct ProblemBox: View {
    let problem: Copy.ProblemText
    let showsCertificateButton: Bool
    let fixCertificate: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(problem.cause)
                    .font(.callout.weight(.semibold))
                Text(problem.action)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if showsCertificateButton {
                    Button(Copy.certificateSetUp, action: fixCertificate)
                        .controlSize(.small)
                        .padding(.top, 4)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct EmptyRulesView: View {
    @Bindable var store: PanelStore

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(.secondary)
            Text(Copy.emptyTitle)
                .font(.headline)
            Text(Copy.emptyBody)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                store.openAddWithExample()
            } label: {
                HStack(spacing: 6) {
                    Text(Copy.emptyExamplePattern)
                    Image(systemName: "arrow.right")
                        .foregroundStyle(.secondary)
                    Text(Copy.emptyExampleTarget)
                        .foregroundStyle(Color.accentColor)
                }
                .font(.system(.callout, design: .monospaced))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            Button(Copy.addRule) { store.openAdd() }
                .buttonStyle(.borderedProminent)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

struct RuleListView: View {
    @Bindable var store: PanelStore

    var body: some View {
        let rows = store.rows
        List {
            ForEach(rows) { row in
                RuleRowView(row: row, store: store)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            .onMove { offsets, destination in
                guard let from = offsets.first else { return }
                // onMove's destination counts the row's old place; positions count from 1.
                let position = destination > from ? destination : destination + 1
                store.actions?.moveRule(rows[from].id, toPosition: position)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, PanelLook.ruleRowHeight)
        .frame(height: min(CGFloat(rows.count) * PanelLook.ruleRowHeight, PanelLook.ruleListMaxHeight))
        .scrollDisabled(CGFloat(rows.count) * PanelLook.ruleRowHeight <= PanelLook.ruleListMaxHeight)
    }
}

struct RuleRowView: View {
    let row: RuleRow
    @Bindable var store: PanelStore

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { row.enabled }, set: { store.actions?.setRuleEnabled(row.id, $0) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .accessibilityLabel(Text(Copy.ruleSwitchLabel(row.pattern)))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.pattern)
                        .font(.system(size: 13, weight: .medium, design: row.isRegex ? .monospaced : .default))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if row.isCLI {
                        Text(Copy.cliBadge)
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.1), in: Capsule())
                            .help(Copy.cliBadgeHelp)
                    }
                }
                HStack(spacing: 4) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 9))
                    Text(row.target)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
            .opacity(row.enabled ? 1 : 0.55)
            Spacer(minLength: 4)
            ReachDotView(dot: row.reach)
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .help(Copy.dragToReorder)
        }
        .frame(height: PanelLook.ruleRowHeight)
        .contentShape(Rectangle())
        .onTapGesture { store.openEdit(row.id) }
    }
}

struct ReachDotView: View {
    let dot: ReachDot

    var body: some View {
        switch dot {
        case .none:
            Color.clear.frame(width: 7, height: 7)
        case .unknown:
            Circle().strokeBorder(Color.secondary, lineWidth: 1).frame(width: 7, height: 7).help(Copy.reachUnknown)
        case .up:
            Circle().fill(Color.green).frame(width: 7, height: 7).help(Copy.reachUp)
        case .down:
            Circle().fill(Color.red).frame(width: 7, height: 7).help(Copy.reachDown)
        }
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .frame(width: 26, height: 22)
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The top of every screen but the main one.
struct SubscreenHeader<Trailing: View>: View {
    let title: String
    let back: () -> Void
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 6) {
            Button(action: back) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Copy.back)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
            Spacer()
            trailing
        }
    }
}

extension SubscreenHeader where Trailing == EmptyView {
    init(title: String, back: @escaping () -> Void) {
        self.init(title: title, back: back) { EmptyView() }
    }
}
