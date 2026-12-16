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
                    Text(Copy.autoOff)
                    Spacer()
                    Picker(Copy.autoOff, selection: Binding(get: { store.settings.autoOff }, set: { store.actions?.setAutoOff($0) })) {
                        ForEach(AutoOffSetting.choices, id: \.self) { choice in
                            Text(Copy.autoOffChoice(choice)).tag(choice)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }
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
            Section(title: Copy.certificateSection) {
                HStack {
                    certificateLine
                    Spacer()
                    if store.situation.certificate != .ready {
                        Button(Copy.certificateSetUp) { store.actions?.openOnboarding() }
                    }
                    if store.situation.certificate == .ready || store.settings.certificateRemovable {
                        Button(Copy.certificateRemove, role: .destructive) { store.confirmingCertificateRemoval = true }
                    }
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
                    Text(store.settings.cliFolder.map(Copy.cliInstalled) ?? Copy.cliNotInstalled)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if store.settings.cliFolder != nil {
                        Button(Copy.cliUninstall) { store.actions?.uninstallCLI() }
                    } else {
                        Button(Copy.cliInstall) { store.actions?.installCLI() }
                    }
                }
                if let message = store.settings.cliMessage { Note(message) }
                if let line = store.settings.cliShellLine {
                    ShellLineView(line: line) { store.actions?.copy(line) }
                }
            }
        }
    }

    @ViewBuilder private var certificateLine: some View {
        switch store.situation.certificate {
        case .ready:
            Label(Copy.certificateReady, systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        case .incomplete:
            Label(Copy.certificateIncomplete, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .unreadable(let reason):
            Label(Copy.certificateUnreadable(reason), systemImage: "questionmark.circle").foregroundStyle(.orange).lineLimit(2)
        case nil:
            Text(Copy.reachUnknown).foregroundStyle(.secondary)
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

    var body: some View {
        ScreenFrame {
            SubscreenHeader(title: Copy.logTitle, back: { store.back() }) {
                IconButton(symbol: "arrow.clockwise", help: Copy.logTitle) { store.actions?.refreshLog() }
            }
        } middle: {
            if store.logRows.isEmpty {
                Note(Copy.logEmpty)
                    .padding(.vertical, 12)
            } else {
                // Not lazy: a lazy stack guesses the height of rows it has not
                // drawn, and the surface fits this height. The engine keeps a
                // bounded log (`RequestLog.capacity`).
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(store.logRows) { row in
                        LogRowView(row: row)
                        Divider().opacity(0.4)
                    }
                }
            }
        }
    }
}

struct LogRowView: View {
    let row: RequestRow

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(row.time)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                Text(row.method)
                    .font(.system(size: 10, weight: .semibold))
                Text(row.url)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Text(row.outcome)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(row.failed ? Color.red : Color.primary)
            }
            HStack(spacing: 4) {
                Text(row.rule)
                Text("→")
                Text(row.target).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Text(row.duration)
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            if let reason = row.reason {
                Text(reason)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
        .frame(minHeight: 44)
    }
}
