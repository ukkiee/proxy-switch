import SwiftUI
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation

struct SettingsScreen: View {
    @Bindable var store: PanelStore

    var body: some View {
        ScreenFrame {
            SubscreenHeader(title: Copy.settings) { store.back() }
        } middle: {
            sections
        }
        .font(.callout)
        .controlSize(.small)
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 14) {
            Section(title: nil) {
                Toggle(Copy.launchAtLogin, isOn: Binding(get: { store.settings.launchAtLogin }, set: { store.actions?.setLaunchAtLogin($0) }))
                    .toggleStyle(PanelCheckboxStyle())
                if store.settings.launchNeedsApproval {
                    Note(Copy.launchAtLoginNeedsApproval)
                }
                Toggle(Copy.showRuleCount, isOn: Binding(get: { store.settings.showRuleCount }, set: { store.actions?.setShowRuleCount($0) }))
                    .toggleStyle(PanelCheckboxStyle())
                HStack {
                    Text(Copy.language)
                    Spacer()
                    Picker(Copy.language, selection: Binding(get: { store.settings.language }, set: { store.actions?.setLanguage($0) })) {
                        ForEach(LanguageChoice.allCases, id: \.self) { choice in
                            Text(Copy.languageChoice(choice)).tag(choice)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }
                if let failure = store.settings.languageFailure { ErrorLine(failure) }
            }
            Section(title: nil) {
                HStack {
                    Label(Copy.phoneSettingsRow, systemImage: "iphone")
                    Spacer()
                    Text(Copy.phoneSettingsState(on: store.situation.status.phone != nil, devices: store.situation.status.phone?.devices.count ?? 0))
                        .foregroundStyle(.secondary)
                    Button(Copy.phoneOpenScreen) { store.openPhone() }
                }
            }
            Section(title: Copy.rulesSection) {
                HStack(spacing: 8) {
                    Button(Copy.importRules) { store.actions?.chooseImportFile() }
                    Button(Copy.exportRules) {
                        if RuleExport.carriesHeaderValues(store.situation.status.rules) {
                            store.confirmingExport = true
                        } else {
                            store.actions?.export(omitHeaderValues: false)
                        }
                    }
                }
                if let failure = store.importFailure { ErrorLine(failure) }
                if store.confirmingExport {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(Copy.exportWarningTitle, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.orange)
                        Text(Copy.exportWarningBody)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Button(Copy.exportWithoutValues) { store.actions?.export(omitHeaderValues: true) }
                                .buttonStyle(PanelButtonStyle(prominent: true))
                            Button(Copy.exportWithValues) { store.actions?.export(omitHeaderValues: false) }
                        }
                        .controlSize(.small)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if let message = store.settings.exportMessage { Note(message) }
            }
            AddressTestSection(store: store)
            Section(title: Copy.certificateSection) {
                HStack {
                    certificateLine
                    Spacer()
                    if store.situation.certificate?.isUsable != true {
                        Button(Copy.certificateSetUp) { store.actions?.openOnboarding() }
                    }
                    if store.situation.certificateExpiringDays != nil {
                        Button(Copy.certificateRenew) {
                            store.confirmingCertificateRemoval = false
                            store.confirmingCertificateRenewal = true
                        }
                    }
                    if store.situation.certificate?.isUsable == true || store.settings.certificateRemovable {
                        Button(Copy.certificateRemove, role: .destructive) {
                            store.confirmingCertificateRenewal = false
                            store.confirmingCertificateRemoval = true
                        }
                    }
                }
                if store.confirmingCertificateRenewal {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(Copy.certificateRenewConfirm)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button(Copy.cancel) { store.confirmingCertificateRenewal = false }
                            Button(Copy.certificateRenew) { store.actions?.renewCertificate() }
                                .buttonStyle(PanelButtonStyle(prominent: true))
                        }
                        .controlSize(.small)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if store.confirmingCertificateRemoval {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(Copy.certificateRemoveConfirm)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button(Copy.cancel) { store.confirmingCertificateRemoval = false }
                            Button(Copy.certificateRemove, role: .destructive) { store.actions?.removeCertificate() }
                        }
                        .controlSize(.small)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if let message = store.settings.certificateMessage { Note(message) }
            }
            Section(title: nil) {
                HStack {
                    Text(Copy.cliSection)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    Text(cliStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if store.settings.cliWork != nil {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Group {
                        if store.settings.cliFolder != nil {
                            Button(Copy.cliUninstall) { store.actions?.uninstallCLI() }
                        } else {
                            Button(Copy.cliInstall) { store.actions?.installCLI() }
                        }
                    }
                    .disabled(store.settings.cliWork != nil)
                }
                if let message = store.settings.cliMessage { Note(message) }
                if let line = store.settings.cliShellLine {
                    ShellLineView(line: line) { store.actions?.copy(line) }
                }
            }
            if let version = store.appVersion {
                VersionLine(store: store, version: version)
            }
        }
    }

    private var cliStatus: String {
        switch store.settings.cliWork {
        case .installing: Copy.cliInstalling
        case .uninstalling: Copy.cliUninstalling
        case nil: store.settings.cliFolder.map(Copy.cliInstalled) ?? Copy.cliNotInstalled
        }
    }

    @ViewBuilder private var certificateLine: some View {
        switch store.situation.certificate {
        case .ready:
            Label(Copy.certificateReady, systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        case .expiringSoon(let days):
            Label(Copy.certificateExpiringStatus(days), systemImage: "calendar.badge.clock").foregroundStyle(.secondary)
        case .incomplete:
            Label(Copy.certificateIncomplete, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .unreadable(let reason):
            Label(Copy.certificateUnreadable(reason), systemImage: "questionmark.circle").foregroundStyle(.orange).lineLimit(2)
        case nil:
            Text(Copy.reachUnknown).foregroundStyle(.secondary)
        }
    }
}

/// This app's version and one button: Check for Updates, or once a newer
/// release is shown here, the install it offers (`PanelStore.settingsVersionButton`).
/// What the check said, an install's step, its question or why it stopped
/// sits under the line (`settingsVersionNote`) until settings opens again;
/// an install's outlast that (`PanelStore.settingsShowsUpdate`).
private struct VersionLine: View {
    @Bindable var store: PanelStore
    let version: ReleaseVersion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(Copy.appVersion(version.description))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                let button = store.settingsVersionButton
                Button(button.title) { press(button.action) }
                    .disabled(!button.enabled)
            }
            switch store.settingsVersionNote {
            case nil: EmptyView()
            case .text(let text): Note(text)
            case .progress(let text):
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Note(text)
                    Spacer(minLength: 0)
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityHidden(true)
                }
            case .problem(let text):
                Label(text, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            case .confirm: UpdateConfirmBox(store: store)
            }
        }
    }

    private func press(_ action: SettingsVersionButton.Action) {
        switch action {
        case .check: store.actions?.checkForUpdateNow()
        case .install: store.actions?.installUpdate()
        case .download: store.actions?.openReleasePage()
        }
    }
}

private struct Section<Content: View>: View {
    let title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            content
        }
    }
}

struct Note: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ShellLineView: View {
    let line: String
    let copy: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(line)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(Copy.copy, action: copy)
                .controlSize(.small)
        }
        .padding(8)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: PanelLook.innerCornerRadius, style: .continuous))
    }
}

// MARK: Import preview

struct ImportPreviewScreen: View {
    @Bindable var store: PanelStore

    var body: some View {
        ScreenFrame {
            SubscreenHeader(title: Copy.importTitle) { store.back() }
        } middle: {
            VStack(alignment: .leading, spacing: 12) {
                if let preview = store.importPreview {
                    group(Copy.importAdds(preview.additions.count), symbol: "plus.circle.fill", color: .green, lines: preview.additions)
                    if !preview.skipped.isEmpty {
                        group(Copy.importSkips(preview.skipped.count), symbol: "equal.circle", color: .secondary, lines: preview.skipped)
                    }
                    if !preview.conflicts.isEmpty {
                        group(Copy.importConflicts(preview.conflicts.count), symbol: "exclamationmark.triangle.fill", color: .orange,
                              lines: preview.conflicts)
                    }
                    if !preview.shadowed.isEmpty { shadowed(preview) }
                    if !preview.canImport { Note(Copy.importNothing) }
                }
                if let failure = store.importFailure { ErrorLine(failure) }
            }
        } bottom: {
            HStack {
                Spacer()
                Button(Copy.cancel) { store.back() }
                Button(Copy.importConfirm) { store.actions?.confirmImport() }
                    .buttonStyle(PanelButtonStyle(prominent: true))
                    .disabled(!(store.importPreview?.canImport ?? false) || store.busy)
            }
        }
        .font(.callout)
    }

    private func shadowed(_ preview: ImportPreview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(Copy.importShadowed(preview.shadowedRules), systemImage: "eye.slash")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(preview.shadowed.enumerated()), id: \.offset) { _, line in
                    Text(line).fixedSize(horizontal: false, vertical: true)
                }
                Text(Copy.importShadowedHint)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: PanelLook.innerCornerRadius, style: .continuous))
        }
    }

    private func group(_ title: String, symbol: String, color: Color, lines: [ImportPreview.Line]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
            ForEach(lines) { line in
                VStack(alignment: .leading, spacing: 2) {
                    // Hosts wrap rather than shorten: a cut-off host is the
                    // one fact this preview exists to show.
                    ForEach(Array(line.hosts.enumerated()), id: \.offset) { _, host in
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(host.text)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .fixedSize(horizontal: false, vertical: true)
                            if host.isWildcard {
                                Text(Copy.importWildcard)
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.orange, in: Capsule())
                            }
                        }
                    }
                    if line.isRegex || line.hosts.map(\.text) != [line.pattern] {
                        Text((line.isRegex ? Copy.regexLabel + " " : "") + line.pattern)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.tail)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "arrow.turn.down.right").font(.system(size: 9))
                            .accessibilityHidden(true)
                        Text(line.target)
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(line.targetIsOtherRemote ? Color.orange : BrandColor.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if line.targetIsOtherRemote {
                        Label(Copy.importOtherRemote, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.orange)
                    }
                    if !line.headerNames.isEmpty {
                        Text(Copy.importHeaders(line.headerNames))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.orange)
                    }
                    if !line.responseHeaderNames.isEmpty {
                        Text(Copy.importResponseHeaders(line.responseHeaderNames))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.orange)
                    }
                    Text(([line.enabled ? Copy.importAddsOn : Copy.importAddsOff] + line.options).joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let current = line.currentTarget {
                        Text(Copy.importCurrent + " " + current)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    if let note = line.note {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: PanelLook.innerCornerRadius, style: .continuous))
            }
        }
    }
}

// MARK: Request log

struct LogScreen: View {
    @Bindable var store: PanelStore
    /// Bumped to bring the list back to its top.
    @State private var topRequest = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let rows = store.logRows
        let shown = store.shownLogRows
        ScreenFrame {
            VStack(alignment: .leading, spacing: 6) {
                SubscreenHeader(title: Copy.logTitle, back: { store.back() }) {
                    // Fetching runs on its own while the screen shows; a manual
                    // fetch means something only while that is paused.
                    if store.logPaused {
                        IconButton(symbol: "arrow.clockwise", help: Copy.logRefresh) { store.actions?.refreshLog() }
                    }
                    IconButton(symbol: store.logPaused ? "play.fill" : "pause.fill", help: store.logPaused ? Copy.logResume : Copy.logPause) {
                        store.logPaused.toggle()
                    }
                    LogMoreMenu(store: store)
                }
                if !rows.isEmpty {
                    HStack(spacing: 8) {
                        LogSearchField(text: $store.logQuery.search)
                        SegmentedSwitch(label: Copy.logFilterLabel,
                                        options: RequestFilter.allCases.map { ($0, Copy.logFilter($0)) },
                                        selection: $store.logQuery.filter)
                    }
                    HStack(spacing: 8) {
                        Text(Copy.logSummary(RequestSummary(shown), order: store.logQuery.order, paused: store.logPaused))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            // The counts stay whole; a long rule name in the chip is cut instead.
                            .layoutPriority(1)
                        Spacer(minLength: 0)
                        if let rule = store.logQuery.rule {
                            LogRuleChip(title: Copy.logRuleFilter(rule.title)) { store.logQuery.rule = nil }
                        }
                        let waiting = store.logFeed.newCount
                        if waiting > 0 {
                            Button {
                                store.showNewLogRows()
                                topRequest += 1
                            } label: {
                                Label(Copy.logNewRows(waiting), systemImage: "arrow.up")
                                    .font(.caption.weight(.semibold))
                                    .fixedSize()
                            }
                            .buttonStyle(HoverButtonStyle(inset: 4, color: BrandColor.color))
                            .help(Copy.logNewRowsHint)
                        }
                    }
                }
                if let failure = store.logFailure {
                    ErrorLine(failure)
                }
            }
        } middle: {
            if rows.isEmpty {
                Note(store.logCleared ? Copy.logCleared : store.situation.status.power == .off ? Copy.logEmptyOff : Copy.logEmpty)
                    .padding(.vertical, 12)
            } else if shown.isEmpty {
                Note(store.logQuery.narrowsBeyondFilter ? Copy.logQueryEmpty : Copy.logFilterEmpty(store.logQuery.filter))
                    .padding(.vertical, 12)
            } else {
                ScrollViewReader { reader in
                    // Not lazy: a lazy stack guesses the height of rows it has not
                    // drawn, and the surface fits this height. The engine keeps a
                    // bounded log (`RequestLog.capacity`).
                    VStack(alignment: .leading, spacing: 2) {
                        Color.clear.frame(height: 0).id(LogLook.topAnchor)
                        ForEach(shown) { row in
                            LogRowView(row: row, expanded: store.logExpanded == row.id,
                                       actions: rowActions(row),
                                       toggle: { store.logExpanded = store.logExpanded == row.id ? nil : row.id },
                                       copy: { store.actions?.copy($0) })
                        }
                    }
                    // Rows reach to the screen's edges less the hover plate's own inset.
                    .padding(.horizontal, -LogLook.inset)
                    // Scrolled down, the person is reading: new rows wait (`PanelStore.logHolds`).
                    .onGeometryChange(for: Bool.self, of: { $0.frame(in: .scrollView).minY < -1 }) { store.logScrolledDown = $0 }
                    .onChange(of: topRequest) { withAnimation(reduceMotion ? nil : PanelLook.screenAnimation) { reader.scrollTo(LogLook.topAnchor, anchor: .top) } }
                }
            }
        }
        // Only while this screen shows: it ends when the screen goes, the
        // panel closes (`AppModel.panelClosed`) or fetching is paused.
        .task(id: store.logPaused) {
            guard !store.logPaused else { return }
            await store.actions?.followLog()
        }
    }

    private func rowActions(_ row: RequestRow) -> LogRowActions {
        LogRowActions(
            showRule: row.ruleID == nil ? nil : { store.filterLog(byRuleOf: row) },
            editRule: store.logRuleEditable(row) ? { row.ruleID.map(store.openEdit) } : nil,
            addRule: row.newRulePattern == nil ? nil : { store.addRule(from: row) },
            projectRule: store.logRuleIsProject(row))
    }
}

/// What an opened row offers besides copying its address.
struct LogRowActions {
    var showRule: (() -> Void)?
    var editRule: (() -> Void)?
    var addRule: (() -> Void)?
    /// A project rule: listed, but edited in its file.
    var projectRule = false
}

/// The log's search: the panel's text field with a magnifier and a clear button.
private struct LogSearchField: View {
    @Binding var text: String

    var body: some View {
        TextField(Copy.logSearchPlaceholder, text: $text)
            .padding(.leading, 18)
            .padding(.trailing, text.isEmpty ? 0 : 18)
            .compactPanelField(label: Copy.logSearchPlaceholder)
            .overlay(alignment: .leading) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 9)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .trailing) {
                if !text.isEmpty {
                    Button { text = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(HoverButtonStyle(inset: 2))
                    .padding(.trailing, 7)
                    .help(Copy.logSearchClear)
                    .accessibilityLabel(Copy.logSearchClear)
                }
            }
            .font(.system(size: 11))
            .frame(minWidth: 110)
    }
}

/// Shows that one rule's requests are shown, and lets them all back in one press.
private struct LogRuleChip: View {
    let title: String
    let clear: () -> Void

    var body: some View {
        Button(action: clear) {
            HStack(spacing: 4) {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 7)
            .frame(height: SegmentLook.height)
            .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: SegmentLook.cornerRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle(inset: 0, color: .primary))
        .help(Copy.logRuleFilterClear)
        .accessibilityLabel(title)
        .accessibilityHint(Copy.logRuleFilterClear)
    }
}

/// The less used: the order and clearing the log. Clearing sits in here,
/// two presses away, so a stray click cannot empty the log.
private struct LogMoreMenu: View {
    @Bindable var store: PanelStore

    var body: some View {
        Menu {
            Picker(Copy.logOrderLabel, selection: $store.logQuery.order) {
                ForEach(RequestOrder.allCases, id: \.self) { Text(Copy.logOrder($0)).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Button(Copy.logClear, role: .destructive) { store.actions?.clearLog() }
                .disabled(store.logRows.isEmpty)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 13))
                .frame(width: 26, height: 22)
        }
        .menuStyle(.button)
        .buttonStyle(HoverButtonStyle(inset: 1))
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Copy.logMore)
        .accessibilityLabel(Copy.logMore)
    }
}

enum LogLook {
    /// The status column: a mark and the code, or the word for a failure.
    static let statusWidth: CGFloat = 52
    static let columnGap: CGFloat = 6
    /// A longer host is cut in its middle, so the path keeps room for its end.
    static let hostMaxWidth: CGFloat = 170
    /// A longer GraphQL name is cut in its middle, so where the request went stays readable.
    static let graphQLMaxWidth: CGFloat = 110
    static let inset: CGFloat = 6
    static let topAnchor = "log-top"
}

/// The mark beside a status: a different shape for each outcome, so the
/// colour is never the only cue.
private struct OutcomeMark: View {
    let outcome: RequestOutcome

    var body: some View {
        switch outcome {
        case .success:
            Image(systemName: "circle.fill").font(.system(size: 6)).foregroundStyle(.green)
                .frame(width: 11)
        case .clientError:
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(.orange)
        case .serverError:
            Image(systemName: "exclamationmark.octagon.fill").font(.system(size: 10)).foregroundStyle(.red)
        case .failed:
            Image(systemName: "xmark.circle.fill").font(.system(size: 10)).foregroundStyle(.red)
        }
    }
}

struct LogRowView: View {
    let row: RequestRow
    let expanded: Bool
    var actions = LogRowActions()
    let toggle: () -> Void
    let copy: (String) -> Void

    /// A request no rule took: shown, but quieter than the ones rules sent.
    private var quiet: Bool { row.rule == .none && !row.outcome.isProblem }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) { summary }
                .buttonStyle(LogRowButtonStyle(expanded: expanded))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.accessibilityLabel)
                .accessibilityHint(Copy.logExpandHint)
                .accessibilityAddTraits(expanded ? .isSelected : [])
            if expanded {
                details
                    .padding(.leading, LogLook.inset + LogLook.statusWidth + LogLook.columnGap)
                    .padding(.trailing, LogLook.inset)
                    .padding(.bottom, 8)
            }
        }
        .background(Color.primary.opacity(expanded ? 0.05 : 0), in: RoundedRectangle(cornerRadius: PanelLook.innerCornerRadius, style: .continuous))
    }

    private var summary: some View {
        HStack(alignment: .firstTextBaseline, spacing: LogLook.columnGap) {
            HStack(spacing: 4) {
                OutcomeMark(outcome: row.outcome)
                Text(row.status)
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .frame(width: LogLook.statusWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    WidthCap(cap: LogLook.hostMaxWidth) {
                        Text(row.host)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(quiet ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(row.path)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Spacer(minLength: 8)
                    Text(row.time)
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }
                Group {
                    if row.graphQL == nil {
                        route(showsRule: true)
                    } else {
                        // A name leaves the rule little room: it is cut only
                        // while enough of it reads, and goes whole after that.
                        // The opened row names it in full.
                        ViewThatFits(in: .horizontal) {
                            route(showsRule: true)
                            route(showsRule: false)
                        }
                    }
                }
                .font(.system(size: 11))
                if let reason = row.reason, !expanded {
                    Text(reason)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .padding(.horizontal, LogLook.inset)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// The second line: the method, the GraphQL name, where the request went, the rule and the time it took.
    private func route(showsRule: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(row.method)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .fixedSize()
            if let name = row.graphQL {
                WidthCap(cap: LogLook.graphQLMaxWidth) {
                    Text(name)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .layoutPriority(1)
            }
            destination
            if let bodies = row.bodies {
                // The words are in the details and the row's spoken label.
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .help(bodies)
            }
            if showsRule {
                Text("·").foregroundStyle(.tertiary)
                if row.graphQL == nil {
                    ruleName
                } else {
                    let name = Copy.logRule(row.rule)
                    FitsAtLeast {
                        ShortenedText(least: name.count > 10 ? name.prefix(8) + "…" : name) { ruleName }
                    }
                }
            }
            Spacer(minLength: 8)
            duration
        }
    }

    private var ruleName: some View {
        Text(Copy.logRule(row.rule))
            .foregroundStyle(row.rule == .none ? .tertiary : .secondary)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private var destination: some View {
        let symbol: String? = switch row.destination {
        case .local: "laptopcomputer"
        case .remote: "server.rack"
        case .realServer: "arrow.right"
        case .unrouted: nil
        case .forced, .forcedBody: "bolt.fill"
        case .preflight: "checkmark.shield"
        case .refused: "nosign"
        }
        let marked = row.destination == .forced || row.destination == .forcedBody || row.destination == .refused
        return HStack(spacing: 3) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 9))
                    .imageScale(.medium)
            }
            Text(Copy.logDestination(row.destination))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .fontWeight(marked ? .semibold : .regular)
        .foregroundStyle(quiet ? AnyShapeStyle(.tertiary) : marked ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        .layoutPriority(1)
    }

    private var duration: some View {
        HStack(spacing: 2) {
            // The rule waits on purpose: a mark by the time, the words in the details.
            if row.delay != nil {
                Image(systemName: "timer")
                    .font(.system(size: 9))
            }
            if row.slow {
                Image(systemName: "tortoise.fill")
                    .font(.system(size: 9))
            }
            Text(row.duration)
                .monospacedDigit()
        }
        .help(row.delay ?? (row.slow ? Copy.logSlow : ""))
        .font(.system(size: 11, weight: row.slow ? .semibold : .regular))
        .foregroundStyle(row.slow ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
        .fixedSize()
    }

    private var details: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 5) {
            GridRow {
                label(Copy.logDetailAddress)
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.url)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { copy(row.url) } label: {
                        Label(Copy.logCopyAddress, systemImage: "doc.on.doc")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(HoverButtonStyle(inset: 3))
                }
            }
            if let name = row.graphQL {
                GridRow {
                    label(Copy.logDetailGraphQL)
                    Text(name)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            GridRow {
                label(Copy.logDetailResult)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Copy.logOutcome(row.outcome, status: row.status))
                    if let reason = row.reason {
                        Text(reason).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            GridRow {
                label(Copy.logDetailTarget)
                Text(row.target ?? Copy.logDestination(row.destination))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let bodies = row.bodies {
                GridRow {
                    label(Copy.logDetailBodies)
                    Text(bodies)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            GridRow {
                label(Copy.logDetailRule)
                VStack(alignment: .leading, spacing: 4) {
                    if let showRule = actions.showRule {
                        // The name itself narrows the list to this rule's requests.
                        Button(action: showRule) {
                            Label(Copy.logRule(row.rule), systemImage: "line.3.horizontal.decrease.circle")
                                .font(.system(size: 11))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .buttonStyle(HoverButtonStyle(inset: 3))
                        .help(Copy.logShowRule)
                        .accessibilityHint(Copy.logShowRule)
                    } else {
                        Text(Copy.logRule(row.rule))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let editRule = actions.editRule {
                        Button(action: editRule) {
                            Label(Copy.logEditRule, systemImage: "pencil")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(HoverButtonStyle(inset: 3))
                    } else if actions.projectRule {
                        Text(Copy.logProjectRule)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let addRule = actions.addRule {
                        Button(action: addRule) {
                            Label(Copy.logAddRule, systemImage: "plus")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(HoverButtonStyle(inset: 3))
                    }
                }
            }
            GridRow {
                label(Copy.logDetailDuration)
                Text(row.duration + (row.delay.map { " (" + Copy.logIncludesDelay($0) + ")" } ?? ""))
            }
            GridRow {
                label(Copy.logDetailTime)
                Text(row.time).monospacedDigit()
            }
        }
        .font(.system(size: 11))
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.leading)
    }
}

/// A log row's plate: lights up under the pointer so the row reads as
/// something to open.
private struct LogRowButtonStyle: ButtonStyle {
    let expanded: Bool

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, expanded: expanded)
    }

    private struct Face: View {
        let configuration: Configuration
        let expanded: Bool
        @State private var hovered = false

        var body: some View {
            configuration.label
                .background(Color.primary.opacity(configuration.isPressed ? 0.1 : hovered && !expanded ? 0.05 : 0),
                            in: RoundedRectangle(cornerRadius: PanelLook.innerCornerRadius, style: .continuous))
                .onHover { hovered = $0 }
                .animation(.easeOut(duration: 0.12), value: hovered)
        }
    }
}
