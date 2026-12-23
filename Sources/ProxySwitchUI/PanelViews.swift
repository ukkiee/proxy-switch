import AppKit
import SwiftUI
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation

/// The panel's measures.
public enum PanelLook {
    public static let width: CGFloat = 420
    /// The tallest the surface grows; a screen whose content is taller
    /// scrolls in its middle. The rule form with every advanced field open
    /// fits under it (render-states checks). Below a short menu bar's screen
    /// the cap is the room there is (`PanelController`).
    public static let maxHeight: CGFloat = 720
    /// Above the header and, with the engine's pages, the pages' own measure.
    public static let padding = CGFloat(SurfaceLook.padding)
    /// Left and right of every part of a screen.
    public static let horizontalPadding: CGFloat = 20
    public static let cornerRadius = CGFloat(SurfaceLook.cornerRadius)
    public static let innerCornerRadius = CGFloat(SurfaceLook.innerCornerRadius)
    public static let openDuration: TimeInterval = 0.2
    public static let closeDuration: TimeInterval = 0.15
    public static let screenDuration: TimeInterval = 0.25
    /// A screen change and the surface's height change run on this one
    /// animation, so content and surface move together.
    public static var screenAnimation: Animation { .easeInOut(duration: screenDuration) }
    /// The leaving screen fades out within this, so its frozen layout is
    /// gone before the surface has moved far from it.
    public static let screenFadeOut: TimeInterval = 0.1
    /// How far a screen drifts sideways as it fades in.
    public static let screenShift: CGFloat = 12
    /// How far the panel drops while it fades in.
    public static let openDrop: CGFloat = 8
    public static let ruleRowHeight: CGFloat = 46
    /// The rule list shows this many rows and scrolls past them.
    public static let ruleListMaxRows = 7
    /// Notices above the rule list scroll past this, so the list keeps room.
    public static let noticesMaxHeight: CGFloat = 150
    /// The row's whole group label, past which the name is cut, so the pattern
    /// keeps its room.
    public static let groupBadgeMaxWidth: CGFloat = 110
    /// The bottom bar's group menu, its summary cut past this.
    public static let groupMenuMaxWidth: CGFloat = 150
    /// The leading column of the main screen: each notice line's icon is
    /// centred in it, as is each rule's drag handle, so every notice and
    /// rule text starts one gap after it, whichever icon sits there.
    static let iconColumnWidth: CGFloat = 18
    static let iconColumnGap: CGFloat = 8
    /// How far the problem box's icon sits in from the box's edge. Its column
    /// is narrower by as much, so the cause starts with the texts below.
    static let problemBoxInset: CGFloat = 6
}

/// The panel's surface: the shown screen on glass, as tall as the screen's
/// content up to `PanelLook.maxHeight` or the height it is offered, its top
/// edge fixed.
///
/// When the content's height changes (another screen, a notice, the
/// advanced fields), the surface eases to the new height on
/// `PanelLook.screenAnimation`. The screen inside is laid out at the
/// surface's height on every frame of that (`SurfaceLayout`), so the
/// header stays put, the bottom bar rides the surface's lower edge and the
/// middle takes what is between. A new screen fades in over the same
/// animation with a small drift; the old one fades out quickly, since
/// SwiftUI keeps a leaving view at its last layout.
private struct ShownScreenIdentity: Hashable {
    let screen: PanelScreen
    let language: LanguageChoice
}

public struct PanelRootView: View {
    @Bindable var store: PanelStore
    let reduceMotion: Bool
    let animatesHeight: @MainActor () -> Bool
    let onSurfaceHeight: @MainActor (CGFloat) -> Void
    @State private var surfaceHeight: CGFloat?
    @State private var overflows = false

    /// `animatesHeight`: false while the panel is not settled on screen
    /// (hidden or opening), when the surface takes a new height at once.
    /// `onSurfaceHeight`: the height the surface is heading to.
    public init(store: PanelStore, reduceMotion: Bool = false, animatesHeight: @escaping @MainActor () -> Bool = { true },
                onSurfaceHeight: @escaping @MainActor (CGFloat) -> Void = { _ in }) {
        self.store = store
        self.reduceMotion = reduceMotion
        self.animatesHeight = animatesHeight
        self.onSurfaceHeight = onSurfaceHeight
    }

    public var body: some View {
        SurfaceLayout(height: surfaceHeight, shown: store.navigation.screen) {
            screen
                .layoutValue(key: ShownScreenKey.self, value: store.navigation.screen)
                // A new language rebuilds the screen: its words are read from
                // Copy, which SwiftUI does not observe.
                .id(ShownScreenIdentity(screen: store.navigation.screen, language: store.settings.language))
                .transition(transition)
                .environment(\.screenOverflows, overflows)
            // The layout sizes this to the height the shown screen wants,
            // and gives it a width only when that is more than the surface
            // may have; reading it here is how both reach the root.
            Color.clear
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .onGeometryChange(for: CGSize.self, of: { $0.size }, action: fitChanged)
                .layoutValue(key: SurfaceProbeKey.self, value: true)
        }
        .background(FieldWindow(store: store))
        .clipShape(RoundedRectangle(cornerRadius: PanelLook.cornerRadius, style: .continuous))
        .modifier(PanelSurfaceModifier(surface: store.surface))
        .animation(PanelLook.screenAnimation, value: store.navigation.screen)
    }

    private func fitChanged(_ probe: CGSize) {
        let fit = probe.height
        guard fit > 0 else { return }
        overflows = probe.width > 0
        if surfaceHeight == nil || reduceMotion || !animatesHeight() {
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { surfaceHeight = fit }
        } else {
            withAnimation(PanelLook.screenAnimation) { surfaceHeight = fit }
        }
        onSurfaceHeight(fit)
    }

    @ViewBuilder private var screen: some View {
        switch store.navigation.screen {
        case .main: MainScreen(store: store)
        case .add, .edit: RuleFormScreen(store: store)
        case .rewrites: RewriteScreen(store: store)
        case .bodyEditor: BodyScreen(store: store)
        case .settings: SettingsScreen(store: store)
        case .importPreview: ImportPreviewScreen(store: store)
        case .log: LogScreen(store: store)
        case .phone: PhoneScreen(store: store)
        }
    }

    private var transition: AnyTransition {
        if reduceMotion { return .opacity }
        let shift = store.navigation.isForward ? PanelLook.screenShift : -PanelLook.screenShift
        return .asymmetric(insertion: .offset(x: shift).combined(with: .opacity),
                           removal: AnyTransition.opacity.animation(.easeOut(duration: PanelLook.screenFadeOut)))
    }
}

extension EnvironmentValues {
    /// Whether the shown screen's content is taller than the surface may grow.
    @Entry var screenOverflows = false
}

private struct ShownScreenKey: LayoutValueKey {
    static let defaultValue: PanelScreen? = nil
}

private struct SurfaceProbeKey: LayoutValueKey {
    static let defaultValue = false
}

/// Lays the screens out at the surface's height and is that tall itself.
/// `height` is animatable, so while it eases SwiftUI runs this layout on
/// every frame and the screen's bottom bar follows the edge. Until the root
/// has a height, the shown screen's fit is used.
///
/// The fit is the shown screen's height with no height proposed (its
/// content's height, scroll views included), capped at
/// `PanelLook.maxHeight` and the height offered. The probe is placed at
/// that height for the root to read.
struct SurfaceLayout: Layout {
    var height: CGFloat?
    var shown: PanelScreen

    var animatableData: CGFloat {
        get { height ?? 0 }
        set { height = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let limit = Self.limit(proposal)
        return CGSize(width: PanelLook.width, height: min(height ?? fit(subviews, limit: limit), limit))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let limit = Self.limit(proposal)
        let wanted = wanted(subviews)
        for subview in subviews {
            let probe = ProposedViewSize(width: wanted > limit ? Self.overflowMark : 0, height: min(wanted, limit))
            let size = subview[SurfaceProbeKey.self] ? probe : ProposedViewSize(bounds.size)
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: size)
        }
    }

    private static func limit(_ proposal: ProposedViewSize) -> CGFloat {
        min(PanelLook.maxHeight, proposal.height ?? .infinity)
    }

    /// The probe's width when the shown screen wants more than the limit.
    private static let overflowMark: CGFloat = 1

    private func fit(_ subviews: Subviews, limit: CGFloat) -> CGFloat {
        min(wanted(subviews), limit)
    }

    /// The shown screen's height with no height proposed.
    private func wanted(_ subviews: Subviews) -> CGFloat {
        let screens = subviews.filter { !$0[SurfaceProbeKey.self] }
        guard let screen = screens.first(where: { $0[ShownScreenKey.self] == shown }) ?? screens.first else { return 0 }
        return screen.sizeThatFits(ProposedViewSize(width: PanelLook.width, height: nil)).height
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
                .background(scheme == .dark ? Color(white: SurfaceLook.surfaceWhiteDark).opacity(0.92) : Color(white: SurfaceLook.surfaceWhiteLight).opacity(0.92), in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        }
    }
}

/// One screen on the surface. Asked for its own height it is as tall as its
/// parts; given a height, the top stays at the top, the bottom sits on the
/// lower edge and the middle takes the rest, scrolling inside when
/// `scrolls` and its content is taller. Content cut off above or below
/// fades out at that edge.
struct ScreenFrame<Top: View, Middle: View, Bottom: View>: View {
    var scrolls = true
    @Environment(\.screenOverflows) private var overflows
    @ViewBuilder var top: Top
    @ViewBuilder var middle: Middle
    @ViewBuilder var bottom: Bottom

    var body: some View {
        VStack(spacing: 0) {
            top
                .padding(.horizontal, PanelLook.horizontalPadding)
                .padding(.top, PanelLook.padding)
                .padding(.bottom, 10)
            Group {
                if scrolls {
                    ScrollView {
                        middle
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, PanelLook.horizontalPadding)
                            .padding(.bottom, 12)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    // While the surface eases to a taller fit the content is
                    // briefly taller than it; that is not a reason to scroll.
                    .scrollDisabled(!overflows)
                    .panelScroll(overflows: overflows)
                } else {
                    middle
                        .padding(.horizontal, PanelLook.horizontalPadding)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if Bottom.self != EmptyView.self {
                Divider().opacity(0.6)
                bottom
                    .padding(.horizontal, PanelLook.horizontalPadding)
                    .padding(.vertical, 7)
            }
        }
        .buttonStyle(PanelButtonStyle())
    }
}

/// Every scrolling area of the panel: the scroller shows only where it floats
/// over the content, and content cut off above or below fades at that edge. A
/// legacy scroller takes its width from the content, so what is in the area
/// would narrow and rewrap the moment it overflows.
private struct PanelScroll: ViewModifier {
    let overflows: Bool
    @State private var edges = ScrollEdges()
    @State private var scrollerStyle = NSScroller.preferredScrollerStyle

    func body(content: Content) -> some View {
        content
            .scrollIndicators(overflows && scrollerStyle == .overlay ? .automatic : .never)
            .onScrollGeometryChange(for: ScrollEdges.self, of: ScrollEdges.init) { _, now in edges = now }
            .mask {
                EdgeFade(top: overflows && edges.scrolledDown, bottom: overflows && !edges.atBottom)
                    .animation(.easeOut(duration: 0.15), value: edges)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
                scrollerStyle = NSScroller.preferredScrollerStyle
            }
    }
}

private extension View {
    func panelScroll(overflows: Bool) -> some View { modifier(PanelScroll(overflows: overflows)) }
}

/// Where a panel's scrolling area is. The defaults are the unscrolled
/// start, which is where a screen opens before any scroll is reported.
private struct ScrollEdges: Equatable {
    var scrolledDown = false
    var atBottom = false
    /// The content is taller than the area.
    var overflows = false

    init() {}

    init(_ geometry: ScrollGeometry) {
        scrolledDown = geometry.visibleRect.minY > 1
        atBottom = geometry.visibleRect.maxY >= geometry.contentSize.height - 1
        overflows = geometry.contentSize.height > geometry.containerSize.height + 1
    }
}

/// A mask that is opaque except for a fade at each edge asked for.
private struct EdgeFade: View {
    let top: Bool
    let bottom: Bool

    private static let depth: CGFloat = 28

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: top ? Self.depth : 0)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: bottom ? Self.depth : 0)
        }
    }
}

extension ScreenFrame where Bottom == EmptyView {
    init(scrolls: Bool = true, @ViewBuilder top: () -> Top, @ViewBuilder middle: () -> Middle) {
        self.init(scrolls: scrolls, top: top, middle: middle) { EmptyView() }
    }
}

// MARK: Main screen

struct MainScreen: View {
    @Bindable var store: PanelStore

    var body: some View {
        ScreenFrame(scrolls: false) {
            HeaderView(store: store)
        } middle: {
            VStack(alignment: .leading, spacing: 10) {
                NoticesView(store: store)
                if store.rows.isEmpty {
                    EmptyRulesView(store: store)
                } else {
                    RuleListView(store: store)
                }
            }
        } bottom: {
            HStack(spacing: 8) {
                // The empty state has its own add button.
                if !store.rows.isEmpty {
                    AddRuleMenu(store: store, prominent: false)
                }
                Spacer()
                // Only once a rule is in a group.
                if !store.groupItems.isEmpty {
                    GroupMenuButton(store: store)
                }
                IconButton(symbol: "clock.arrow.circlepath", help: Copy.recentRequests) { store.openLog() }
                IconButton(symbol: "gearshape", help: Copy.settings) { store.openSettings() }
                IconButton(symbol: "power", help: Copy.quitApp) { store.actions?.quit() }
            }
            .font(.callout)
            .frame(height: 22)
        }
    }
}

/// The problem, the settings file's trouble, project rules, the phone
/// connection, the certificate's coming end, a failed action and a newer release, above the rules. Scrolls past
/// `PanelLook.noticesMaxHeight`.
struct NoticesView: View {
    @Bindable var store: PanelStore
    @State private var overflows = false

    var body: some View {
        let header = store.header
        if header.problem != nil || header.configIssue != nil || header.projectLine != nil || header.phoneLine != nil || store.actionFailure != nil
            || store.keptForm != nil
            || header.certificateExpiryLine != nil || store.newVersion != nil
            || store.updateProblem != nil {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let problem = header.problem {
                        ProblemBox(problem: problem, showsCertificateButton: store.situation.trustLost) { store.actions?.openOnboarding() }
                    }
                    if let issue = header.configIssue {
                        Label(issue, systemImage: "doc.badge.exclamationmark")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let project = header.projectLine {
                        Label(project, systemImage: "folder")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let phone = header.phoneLine {
                        Label(phone, systemImage: store.situation.status.phone == nil ? "iphone.slash" : "iphone.radiowaves.left.and.right")
                            .font(.caption)
                            .foregroundStyle(store.situation.status.phone == nil ? Color.orange : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let expiry = header.certificateExpiryLine {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Label(expiry, systemImage: "calendar.badge.clock")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Button(Copy.certificateRenew) { store.openCertificateRenewal() }
                                .font(.caption)
                                .controlSize(.small)
                        }
                    }
                    if let failure = store.actionFailure {
                        Label(failure, systemImage: "exclamationmark.circle")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let kept = store.keptForm { KeptFormNotice(store: store, kept: kept) }
                    // Last: news about the app itself waits behind anything about routing.
                    UpdateNoticeLines(store: store)
                }
                .labelStyle(NoticeLabelStyle())
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Bool.self, of: { ScrollEdges($0).overflows }) { _, now in overflows = now }
            .panelScroll(overflows: overflows)
            .frame(maxHeight: PanelLook.noticesMaxHeight)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A form whose save was refused while another screen was open, offered back.
struct KeptFormNotice: View {
    let store: PanelStore
    let kept: PanelStore.KeptForm

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(kept.notice, systemImage: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(Copy.keptFormReopen) { store.reopenKeptForm() }
                .font(.caption)
                .controlSize(.small)
                .fixedSize()
            Button { store.dismissKeptForm() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
            }
            .buttonStyle(HoverButtonStyle(inset: 4))
            .help(Copy.keptFormDismissHelp)
            .accessibilityLabel(Copy.keptFormDismiss)
            .accessibilityHint(Copy.keptFormDismissHelp)
        }
    }
}

/// The main screen's new-version line, its confirmation and a failed
/// install's line. Its words and buttons come from the store
/// (`updateNoticeText`, `updateOffer`) as the settings version line's do,
/// and both draw `UpdateConfirmBox`, so an install from either asks, shows
/// its progress and fails the same way.
struct UpdateNoticeLines: View {
    @Bindable var store: PanelStore

    var body: some View {
        if store.newVersion != nil {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let text = store.updateNoticeText {
                    Label(text, systemImage: "arrow.down.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                // One set of buttons at a time: the confirmation brings its own,
                // and a running install takes none.
                if store.updateStage != nil {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityHidden(true)
                } else if let offer = store.updateOffer {
                    Button(Copy.newVersionSkip) { store.actions?.skipNewVersion() }
                        .font(.caption)
                        .controlSize(.small)
                    Button(offer.title) { store.take(offer) }
                        .font(.caption)
                        .controlSize(.small)
                }
            }
            if store.confirmingUpdate {
                UpdateConfirmBox(store: store)
            }
        }
        if let problem = store.updateProblem {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(Copy.updateProblem(problem), systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                // With a notice showing, its own Download button is the way on.
                if store.newVersion == nil {
                    Button(Copy.newVersionDownload) { store.actions?.openReleasePage() }
                        .font(.caption)
                        .controlSize(.small)
                }
            }
        }
    }
}

/// The question an install asks first while routing or the phone connection
/// is on (`PanelStore.updateNeedsConfirm`), the same on both screens.
struct UpdateConfirmBox: View {
    @Bindable var store: PanelStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Copy.updateConfirm(proxyOn: store.header.isOn, phoneOn: store.situation.status.phone != nil))
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(Copy.cancel) { store.actions?.cancelUpdate() }
                Button(Copy.updateInstall) { store.actions?.installUpdate() }
                    .buttonStyle(PanelButtonStyle(prominent: true))
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

extension PanelStore {
    func take(_ offer: UpdateOffer) {
        switch offer {
        case .install: actions?.installUpdate()
        case .download: actions?.openReleasePage()
        }
    }
}

/// A notice line's icon centred in the main screen's icon column, so the
/// texts of lines with icons of different widths start at the same x.
struct NoticeLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: PanelLook.iconColumnGap) {
            configuration.icon
                .imageScale(.medium)
                .frame(width: PanelLook.iconColumnWidth)
                .accessibilityHidden(true)
            configuration.title
        }
        .accessibilityElement(children: .combine)
    }
}

struct HeaderView: View {
    @Bindable var store: PanelStore

    var body: some View {
        let header = store.header
        let icon = iconState
        let look = IconLooks.look(icon)
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: look.symbol)
                .font(.system(size: 18, weight: .semibold))
                // The filled mark's arrow is white on its colour, as in the menu bar.
                .symbolRenderingMode(.palette)
                .foregroundStyle(look.tint == .menuBar ? iconColor(look) : .white, iconColor(look))
                .symbolEffect(.pulse, isActive: look.animates)
                .frame(width: 24)
                .accessibilityLabel(Text(IconLooks.accessibilityLabel(icon, updateAvailable: false)))
            Text(Copy.appName)
                .font(.system(size: 15, weight: .semibold))
            Spacer()
            Toggle("", isOn: Binding(get: { store.pendingPower ?? header.isOn }, set: { store.actions?.setPower($0) }))
                .toggleStyle(.switch)
                .tint(BrandColor.color)
                .labelsHidden()
                .accessibilityLabel(Text(Copy.powerSwitchLabel))
                // Not `disabled`: that dims the switch each time a rule change restarts routing.
                .allowsHitTesting(header.switchEnabled && !store.busy)
        }
        .frame(height: 28)
    }

    /// The same state the menu-bar icon shows.
    private var iconState: IconState {
        IconLooks.shown(store.situation.iconState, pendingPower: store.pendingPower)
    }

    private func iconColor(_ look: IconLook) -> Color {
        switch look.tint {
        case .menuBar: .secondary
        case .brand: BrandColor.color
        case .orange: .orange
        }
    }
}

struct ProblemBox: View {
    let problem: Copy.ProblemText
    let showsCertificateButton: Bool
    let fixCertificate: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: PanelLook.iconColumnGap) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .imageScale(.medium)
                .foregroundStyle(.orange)
                .frame(width: PanelLook.iconColumnWidth - PanelLook.problemBoxInset)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(problem.cause)
                    .font(.caption.weight(.semibold))
                if let action = problem.action {
                    Text(action)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if showsCertificateButton {
                    Button(Copy.certificateSetUp, action: fixCertificate)
                        .controlSize(.small)
                        .padding(.top, 4)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.leading, PanelLook.problemBoxInset)
        .padding(.trailing, 10)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: PanelLook.innerCornerRadius, style: .continuous))
    }
}

struct EmptyRulesView: View {
    @Bindable var store: PanelStore

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(Copy.emptyTitle)
                .font(.headline)
            Button {
                store.openAddWithExample()
            } label: {
                HStack(spacing: 6) {
                    Text(Copy.emptyExamplePattern)
                    Image(systemName: "arrow.right")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(Copy.emptyExampleTarget)
                        .foregroundStyle(BrandColor.color)
                }
                .font(.system(.callout, design: .monospaced))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: PanelLook.innerCornerRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            AddRuleMenu(store: store, prominent: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 12)
        .padding(.bottom, 20)
    }
}

struct RuleListView: View {
    @Bindable var store: PanelStore
    @State private var drag: RuleDrag?
    /// The order a finished drag asked for, shown until the rules come back in it.
    @State private var pendingOrder: [String]?
    @State private var hoveredRow: String?

    private static let space = "rules"
    private static let rowInset: CGFloat = 8

    var body: some View {
        let rows = ordered(store.rows)
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    RuleRowView(row: row, store: store, handle: handle(row, at: index, of: rows.count))
                        .padding(.horizontal, Self.rowInset)
                        .background(Color.primary.opacity(drag?.id == row.id ? 0.08 : drag == nil && hoveredRow == row.id ? 0.05 : 0),
                                    in: RoundedRectangle(cornerRadius: PanelLook.innerCornerRadius, style: .continuous))
                        .onHover { inside in
                            if inside { hoveredRow = row.id } else if hoveredRow == row.id { hoveredRow = nil }
                        }
                        .offset(y: drag?.offset(of: index, rowHeight: PanelLook.ruleRowHeight, rows: rows.count) ?? 0)
                        .zIndex(drag?.id == row.id ? 1 : 0)
                        .animation(drag?.id == row.id ? nil : .easeOut(duration: 0.15), value: drag)
                }
            }
            .coordinateSpace(.named(Self.space))
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDisabled(rows.count <= PanelLook.ruleListMaxRows || drag != nil)
        .panelScroll(overflows: rows.count > PanelLook.ruleListMaxRows)
        .frame(maxWidth: .infinity, maxHeight: shownHeight(rows.count))
        // The dragged row's highlight reaches past the rows' own edges.
        .padding(.horizontal, -Self.rowInset)
        .onChange(of: store.rows.map(\.id)) { pendingOrder = nil }
    }

    private func ordered(_ rows: [RuleRow]) -> [RuleRow] {
        guard let pendingOrder, Set(pendingOrder) == Set(rows.map(\.id)) else { return rows }
        return pendingOrder.compactMap { id in rows.first { $0.id == id } }
    }

    private func handle(_ row: RuleRow, at index: Int, of count: Int) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 11))
            .foregroundStyle(.tertiary)
            .frame(width: PanelLook.iconColumnWidth, height: PanelLook.ruleRowHeight)
            .contentShape(Rectangle())
            .help(Copy.dragToReorder)
            .pointerStyle(drag?.id == row.id ? .grabActive : .grabIdle)
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
                    .onChanged { value in
                        if drag == nil { drag = RuleDrag(id: row.id, start: index) }
                        drag?.travel = value.translation.height
                    }
                    .onEnded { _ in
                        guard let ended = drag else { return }
                        let target = ended.target(rowHeight: PanelLook.ruleRowHeight, rows: count)
                        if target != ended.start {
                            var ids = ordered(store.rows).map(\.id)
                            ids.move(fromOffsets: IndexSet(integer: ended.start), toOffset: target > ended.start ? target + 1 : target)
                            pendingOrder = ids
                            store.actions?.moveRule(ended.id, toPosition: target + 1)
                        }
                        drag = nil
                    }
            )
            .accessibilityLabel(Copy.dragToReorder)
            .accessibilityAction(named: Copy.moveUp) {
                if index > 0 { store.actions?.moveRule(row.id, toPosition: index) }
            }
            .accessibilityAction(named: Copy.moveDown) {
                if index < count - 1 { store.actions?.moveRule(row.id, toPosition: index + 2) }
            }
    }
}

private func shownHeight(_ rows: Int) -> CGFloat {
    CGFloat(min(rows, PanelLook.ruleListMaxRows)) * PanelLook.ruleRowHeight
}

struct RuleRowView<Handle: View>: View {
    let row: RuleRow
    @Bindable var store: PanelStore
    let handle: Handle
    /// The note's width on one line, and the width it was given.
    @State private var noteFullWidth: CGFloat = 0
    @State private var noteShownWidth: CGFloat = 0

    var body: some View {
        HStack(spacing: PanelLook.iconColumnGap) {
            handle
            // A button inside the row's tap area, so VoiceOver and keyboard focus
            // reach the edit screen; the switch and the handle stay their own elements.
            Button {
                // allowsHitTesting below stops only the pointer; a VoiceOver press on a saving row arrives here.
                if !row.saving { store.openEdit(row.id) }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    RuleTitleLine(row: row, noteTooltip: noteTooltip, noteShownWidth: $noteShownWidth, noteFullWidth: $noteFullWidth)
                    RuleDetailLines(row: row)
                        .help(noteTooltip)
                }
                .opacity(store.pendingEnabled[row.id] ?? row.enabled ? 1 : 0.55)
            }
            .buttonStyle(BareButtonStyle())
            .accessibilityLabel(Text(Copy.ruleEditLabel(row.spokenPattern, note: row.note)))
            .accessibilityValue(Text(Copy.ruleRowDetails(row)))
            // Else the button takes every tooltip inside it as its hint, most of which its value has said.
            .accessibilityHint(Text(noteTooltip))
            Spacer(minLength: 4)
            if row.saving {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityLabel(Copy.savingRule)
            } else {
                ReachDotView(dot: row.reach)
            }
            Toggle("", isOn: Binding(get: { store.pendingEnabled[row.id] ?? row.enabled }, set: { store.actions?.setRuleEnabled(row.id, $0) }))
                .toggleStyle(.switch)
                .tint(BrandColor.color)
                .controlSize(.mini)
                .labelsHidden()
                .help(noteTooltip)
                .accessibilityLabel(Text(Copy.ruleSwitchLabel(row.spokenPattern, note: row.note)))
        }
        .frame(height: PanelLook.ruleRowHeight)
        // Behind the row, for the gaps between its parts. Around the row, a
        // help string would hide those of the parts, even when it is empty.
        .background { Color.clear.contentShape(Rectangle()).help(noteTooltip).accessibilityHidden(true) }
        .contentShape(Rectangle())
        .onTapGesture { store.openEdit(row.id) }
        .opacity(row.saving ? 0.5 : 1)
        .allowsHitTesting(!row.saving)
    }

    /// The whole note while the row cuts it; empty, which shows no tooltip, otherwise.
    private var noteTooltip: String {
        noteFullWidth > noteShownWidth + 0.5 ? row.note ?? "" : ""
    }
}

/// The group label with the name while the whole of it and of the note or
/// pattern fit; else the word alone, so the rule's address gives way last.
struct RuleTitleLine: View {
    let row: RuleRow
    var noteTooltip = ""
    @Binding var noteShownWidth: CGFloat
    @Binding var noteFullWidth: CGFloat

    var body: some View {
        ViewThatFits(in: .horizontal) {
            RuleTitle(row: row, groupWordOnly: false, noteTooltip: noteTooltip, noteShownWidth: $noteShownWidth, noteFullWidth: $noteFullWidth)
            RuleTitle(row: row, groupWordOnly: true, noteTooltip: noteTooltip, noteShownWidth: $noteShownWidth, noteFullWidth: $noteFullWidth)
        }
    }
}

/// A rule row's first line: the note, else the pattern, and the rule's badges.
struct RuleTitle: View {
    let row: RuleRow
    let groupWordOnly: Bool
    var noteTooltip = ""
    /// The note's width on one line, and the width it was given.
    @Binding var noteShownWidth: CGFloat
    @Binding var noteFullWidth: CGFloat

    var body: some View {
        HStack(spacing: 6) {
            if let note = row.note {
                Text(note)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(noteTooltip)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { noteShownWidth = $0 }
                    .background {
                        Text(note)
                            .font(.system(size: 13, weight: .medium))
                            .fixedSize()
                            .hidden()
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { noteFullWidth = $0 }
                    }
            } else {
                Text(row.pattern)
                    .font(.system(size: 13, weight: .medium, design: row.isRegex ? .monospaced : .default))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if row.isCLI {
                Text(Copy.cliBadge)
                    .font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.1), in: Capsule())
                    .help(Copy.cliBadgeHelp)
            }
            if let group = row.group {
                // Dimmer than the name, so the two read apart.
                let word = Text(Copy.groupWord).foregroundStyle(.secondary).fixedSize()
                WidthCap(cap: PanelLook.groupBadgeMaxWidth) {
                    HStack(spacing: 3) {
                        word
                        if !groupWordOnly {
                            Text(group)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .font(.system(size: 9, weight: .semibold))
                .padding(.vertical, 1)
                .background(BrandColor.color.opacity(0.16), in: Capsule())
                .layoutPriority(1)
                .help(Copy.groupBadgeTooltip(group))
            }
        }
    }
}

/// A rule row's second line in the first form that fits. The last is taken
/// whether it fits or not, so in it what may still be too wide is cut to any width.
struct RuleDetailLines: View {
    let row: RuleRow

    var body: some View {
        ViewThatFits(in: .horizontal) {
            RuleDetailLine(row: row, activity: row.activityShort, cut: .nothing)
            if row.forcedStatus != nil {
                // Each part is cut only while enough of it reads, then gives
                // way whole: the pattern, the count, the time, the methods, the
                // GraphQL name, the delay, and the words beside the status.
                if row.note != nil {
                    RuleDetailLine(row: row, activity: row.activityShort, cut: .pattern)
                    RuleDetailLine(row: row, activity: row.activityShort, cut: .wholePattern)
                }
                RuleDetailLine(row: row, activity: row.activityTime, cut: .wholePattern)
                RuleDetailLine(row: row, activity: nil, cut: .wholePattern)
                RuleDetailLine(row: row, activity: nil, cut: .target)
                RuleDetailLine(row: row, activity: nil, cut: .names)
                RuleDetailLine(row: row, activity: nil, cut: .methods)
                RuleDetailLine(row: row, activity: nil, cut: .response)
                RuleDetailLine(row: row, activity: nil, cut: .words)
            } else {
                // Whole first; then the count goes; then the target is cut
                // to its tail, and what is left gives way part by part.
                RuleDetailLine(row: row, activity: row.activityTime, cut: .nothing)
                if row.graphQLShown == nil {
                    RuleDetailLine(row: row, activity: row.activityTime, cut: .target)
                    RuleDetailLine(row: row, activity: nil, cut: .target)
                } else {
                    // Without its names a rule would read as one for every
                    // request, so they outlast the pattern and the counts.
                    // They leave the rest little room: each part is cut
                    // only while enough of it reads, then gives way whole.
                    if row.note != nil {
                        RuleDetailLine(row: row, activity: row.activityTime, cut: .pattern)
                        RuleDetailLine(row: row, activity: row.activityTime, cut: .wholePattern)
                    }
                    RuleDetailLine(row: row, activity: nil, cut: .wholePattern)
                    RuleDetailLine(row: row, activity: nil, cut: .target)
                    RuleDetailLine(row: row, activity: nil, cut: .names)
                }
                RuleDetailLine(row: row, activity: nil, cut: .methods)
                RuleDetailLine(row: row, activity: nil, cut: .response)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }
}

/// A rule row's second line: methods, GraphQL names, the pattern when a note took the first
/// line, the target, what the rule makes of the answer, and the counts. A rule that answers
/// here has no arrow and no target.
private struct RuleDetailLine: View {
    let row: RuleRow
    let activity: String?
    let cut: Cut

    /// What gives up width, each with those before it. Everything else keeps
    /// its full width, so `ViewThatFits` takes a line only when that fits.
    /// `pattern`, `wholePattern` and `names` are for a rule with GraphQL names or
    /// one that answers here.
    enum Cut: Int {
        case nothing
        /// The pattern, down to its start.
        case pattern
        /// The pattern, gone.
        case wholePattern
        /// The target down to its tail. Without GraphQL names, the pattern
        /// first, all of it if need be. A rule that answers here, with no
        /// target, cuts its methods to the first and a count.
        case target
        /// The first GraphQL name, in its middle.
        case names
        /// The methods to the first and a count, and the first GraphQL name to its start.
        case methods
        /// What the rule makes of the answer; the target's tail too, for a
        /// host whose labels alone are wider than the row. A rule that answers
        /// here drops its delay.
        case response
        /// The words beside a made status; only for a rule that answers here.
        case words

        func reaches(_ other: Cut) -> Bool { rawValue >= other.rawValue }
    }

    private var whole: Bool { cut == .nothing }
    private var answersHere: Bool { row.forcedStatus != nil }

    var body: some View {
        HStack(spacing: 4) {
            if row.note != nil {
                if let methods {
                    Text(methods)
                        .fixedSize()
                }
                if let names = row.graphQLShown { graphQL(names) }
                if whole || (!answersHere && row.graphQLShown == nil && !cut.reaches(.methods)) {
                    // Gives up width first, all of it if need be: the note above
                    // already names the rule. From `methods` on it is gone, as no
                    // more than a part of a letter would be left.
                    FitsAtLeast {
                        pattern
                            .fixedSize(horizontal: whole, vertical: false)
                    }
                    .layoutPriority(-1)
                } else if cut == .pattern {
                    FitsAtLeast {
                        ShortenedText(least: row.pattern.count > 14 ? row.pattern.prefix(12) + "…" : row.pattern) { pattern }
                    }
                    .layoutPriority(-1)
                }
                if !answersHere {
                    Text("→")
                        .fixedSize()
                }
            } else {
                if let methods {
                    Text(row.graphQLShown == nil ? methods + " ·" : methods)
                        .fixedSize()
                }
                if let names = row.graphQLShown { graphQL(names, end: " ·") }
                if !answersHere {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 9))
                        .accessibilityHidden(true)
                }
            }
            if let status = row.forcedStatus {
                madeResponse(status)
            } else {
                // A target that is all tail (the real server) is never cut: the
                // hidden "…" below would only leave a gap after it.
                if cut == .response {
                    Text(row.target == row.targetTail ? row.target : "…" + row.targetTail)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .layoutPriority(1)
                } else if !cut.reaches(.target) || row.target == row.targetTail {
                    Text(row.target)
                        .fixedSize()
                } else if row.graphQLShown != nil {
                    Text("…" + row.targetTail)
                        .fixedSize()
                } else {
                    // Cut from the front, never past its tail: the hidden tail
                    // holds the least width the target may take.
                    FitsAtLeast {
                        ZStack(alignment: .leading) {
                            Text("…" + row.targetTail)
                                .fixedSize()
                                .hidden()
                            Text(row.target)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                }
                if let response = row.responseShown {
                    Text("· " + response)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: cut != .response, vertical: false)
                }
            }
            if let activity {
                Text("· " + activity)
                    .fixedSize()
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }

    private var methods: String? { cut.reaches(answersHere ? .target : .methods) ? row.methodsShortest : row.methodsShown }

    /// A dot leads only where something stands before it: after a note, the
    /// methods, names or pattern. Without one, those carry their own dot.
    private func madeResponse(_ status: Int) -> some View {
        let words = switch cut {
        case .words: String(status)
        case .response: Copy.forcedStatusShort(status)
        default: row.responseShown ?? ""
        }
        let follows = row.note != nil && (methods != nil || row.graphQLShown != nil || whole || cut == .pattern)
        return Text(follows ? "· " + words : words)
            .fixedSize()
    }

    private var pattern: some View {
        Text(row.pattern)
            .font(.system(size: 11, design: row.isRegex ? .monospaced : .default))
            .lineLimit(1)
            .truncationMode(.tail)
    }

    /// Only the first name is cut; the count of the others behind it and `end` stay whole.
    @ViewBuilder
    private func graphQL(_ names: String, end: String = "") -> some View {
        // A name has no space in it, so what follows one is the count.
        let first = names.prefix { $0 != " " }, rest = names.dropFirst(first.count) + end
        if cut.reaches(.methods), first.count > 8 {
            Text(first.prefix(6) + "…" + rest)
                .fixedSize()
        } else if cut == .names, first.count > 12 {
            HStack(spacing: 0) {
                FitsAtLeast {
                    ShortenedText(least: first.prefix(10) + "…") {
                        Text(first)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Text(rest)
                    .fixedSize()
            }
        } else {
            Text(names + end)
                .fixedSize()
        }
    }
}

/// A text that may be cut, but not to less than the width of `least`, its
/// start as it still reads: narrower, only a letter or a part of one is left.
struct ShortenedText<Content: View, Least: StringProtocol>: View {
    let least: Least
    @ViewBuilder let content: Content

    var body: some View {
        ZStack(alignment: .leading) {
            Text(least)
                .fixedSize()
                .hidden()
            content
        }
    }
}

/// One view that tells `ViewThatFits`, which asks for an ideal size, the
/// least width it can do with: a line with something to cut then fits as
/// long as what may not be cut does. Laid out for real, it takes what it is given.
struct FitsAtLeast: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width ?? 0, height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Draws the label as it is: a row's text that is also a button keeps its look.
struct BareButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// The dot's colour is its whole meaning, so it is read as an image with its words.
private extension View {
    func readAsImage(_ words: String) -> some View {
        accessibilityElement().accessibilityLabel(Text(words)).accessibilityAddTraits(.isImage)
    }
}

struct ReachDotView: View {
    let dot: ReachDot

    var body: some View {
        switch dot {
        case .none:
            Color.clear.frame(width: 7, height: 7).accessibilityHidden(true)
        case .unknown:
            Circle().strokeBorder(Color.secondary, lineWidth: 1).frame(width: 7, height: 7).contentShape(Circle()).help(Copy.reachUnknown).readAsImage(Copy.reachUnknown)
        case .up:
            Circle().fill(Color.green).frame(width: 7, height: 7).help(Copy.reachUp).readAsImage(Copy.reachUp)
        case .down:
            Circle().fill(Color.red).frame(width: 7, height: 7).help(Copy.reachDown).readAsImage(Copy.reachDown)
        }
    }
}

/// A quiet button that lights up under the pointer, so what can be clicked
/// shows before it is pressed. The highlight reaches `inset` past the label
/// without moving it.
struct HoverButtonStyle: ButtonStyle {
    var inset: CGFloat = 5
    /// The label's colour; nil is the quiet grey that turns full on hover.
    var color: Color?

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, inset: inset, color: color)
    }

    private struct Face: View {
        let configuration: Configuration
        let inset: CGFloat
        let color: Color?
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .foregroundStyle(color ?? Color.primary.opacity(hovered ? 1 : 0.7))
                .padding(.horizontal, inset)
                .padding(.vertical, min(inset, 3))
                .background(Color.primary.opacity(configuration.isPressed ? 0.16 : hovered ? 0.09 : 0),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .padding(.horizontal, -inset)
                .padding(.vertical, -min(inset, 3))
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.4)
                .onHover { hovered = $0 && enabled }
                .animation(.easeOut(duration: 0.12), value: hovered)
        }
    }
}

/// Offers its content no more than `cap` and takes the size the content
/// picks, so a short label stays short; a frame with a maximum width would
/// stretch it to that width.
struct WidthCap: Layout {
    let cap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.map { min($0, cap) } ?? cap
        return subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// The group menu at the foot of the main screen: the word, and the names of
/// the groups with any rule on, so which one is active reads without opening it.
struct GroupMenuButton: View {
    @Bindable var store: PanelStore

    var body: some View {
        let items = store.groupItems
        Menu {
            ForEach(items) { item in
                Toggle(item.title, isOn: Binding(get: { item.checked }, set: { _ in store.chooseGroup(item) }))
            }
        } label: {
            HStack(spacing: 4) {
                Text(Copy.groupsMenuTitle(items.map(\.group)))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .frame(height: 22)
        }
        .menuStyle(.button)
        .buttonStyle(HoverButtonStyle(inset: 3))
        .menuIndicator(.hidden)
        .frame(maxWidth: PanelLook.groupMenuMaxWidth, alignment: .trailing)
        .fixedSize(horizontal: false, vertical: true)
        .help(Copy.groupsMenuHelp)
        .accessibilityLabel(Copy.groupsMenu)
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
        .buttonStyle(HoverButtonStyle(inset: 1))
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The top of every screen but the main one.
/// "Add rule" as a menu of the two screens a new rule starts from. The
/// choice sets only the starting screen: either saves the same kind of rule.
struct AddRuleMenu: View {
    @Bindable var store: PanelStore
    /// The empty state's filled button; the bottom row's is quiet.
    let prominent: Bool

    var body: some View {
        Menu {
            Button(Copy.addTargetRule) { store.openAdd() }
            Button(Copy.addRewriteRule) { store.openAddRewrite() }
        } label: {
            Label(Copy.addRule, systemImage: "plus")
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .modifier(AddRuleMenuLook(prominent: prominent))
        .accessibilityLabel(Copy.addRule)
    }
}

private struct AddRuleMenuLook: ViewModifier {
    let prominent: Bool

    func body(content: Content) -> some View {
        if prominent {
            content
                .menuStyle(.button)
                .buttonStyle(PanelButtonStyle(prominent: true))
        } else {
            content
                .menuStyle(.borderlessButton)
        }
    }
}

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
            .buttonStyle(HoverButtonStyle(inset: 1))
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
