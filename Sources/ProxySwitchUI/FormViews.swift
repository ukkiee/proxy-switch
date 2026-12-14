import SwiftUI
import ProxySwitchControl
import ProxySwitchCore
import ProxySwitchPresentation

/// Adding and editing share one screen; editing adds "규칙 삭제".
struct RuleFormScreen: View {
    @Bindable var store: PanelStore

    private var isEditing: Bool {
        if case .edit = store.navigation.screen { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SubscreenHeader(title: isEditing ? Copy.editTitle : Copy.addTitle) { store.back() }
            FieldBlock(label: store.form.useRegex ? Copy.regexLabel : Copy.patternLabel, errors: store.formErrors.of(.pattern)) {
                TextField(store.form.useRegex ? Copy.regexPlaceholder : Copy.patternPlaceholder, text: $store.form.pattern)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: store.form.useRegex ? .monospaced : .default))
            }
            FieldBlock(label: Copy.targetLabel, errors: store.formErrors.of(.target), hint: Copy.targetHint) {
                TextField(Copy.targetPlaceholder, text: $store.form.target)
                    .textFieldStyle(.roundedBorder)
            }
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { store.form.showsAdvanced.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(store.form.showsAdvanced ? 90 : 0))
                    Text(Copy.advanced)
                        .font(.callout.weight(.medium))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if store.form.showsAdvanced {
                AdvancedFields(store: store)
            }
            ForEach(store.formErrors.of(.general), id: \.self) { message in
                ErrorLine(message)
            }
            if let failure = store.formFailure {
                ErrorLine(failure)
            }
            HStack(spacing: 8) {
                if isEditing {
                    if store.confirmingDelete {
                        Text(Copy.deleteConfirm)
                            .font(.callout)
                        Button(Copy.delete, role: .destructive) {
                            if let rule = store.editingRule { store.actions?.deleteRule(rule.id) }
                        }
                        .controlSize(.small)
                    } else {
                        Button(Copy.delete, role: .destructive) { store.confirmingDelete = true }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.red)
                    }
                }
                Spacer()
                Button(Copy.cancel) { store.back() }
                Button(Copy.save) { store.actions?.saveForm() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(store.busy)
            }
            .padding(.top, 2)
        }
        .padding(PanelLook.padding)
    }
}

struct AdvancedFields: View {
    @Bindable var store: PanelStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(Copy.useRegex, isOn: $store.form.useRegex)
            if store.form.useRegex {
                FieldBlock(label: Copy.regexHostsLabel, errors: store.formErrors.of(.regexHosts)) {
                    TextField(Copy.regexHostsPlaceholder, text: $store.form.regexHosts)
                        .textFieldStyle(.roundedBorder)
                }
                FieldBlock(label: Copy.stripPrefixLabel, errors: store.formErrors.of(.stripPrefix)) {
                    TextField(Copy.stripPrefixPlaceholder, text: $store.form.stripPrefix)
                        .textFieldStyle(.roundedBorder)
                }
            } else {
                Toggle(Copy.stripPath, isOn: $store.form.strip)
            }
            Toggle(Copy.keepHost, isOn: $store.form.keepHost)
            VStack(alignment: .leading, spacing: 2) {
                Toggle(Copy.rewriteOrigin, isOn: $store.form.rewriteOrigin)
                Text(Copy.rewriteOriginHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 20)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(Copy.headersLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                ForEach($store.form.headers) { $header in
                    HStack(spacing: 6) {
                        TextField(Copy.headerNamePlaceholder, text: $header.name)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 120)
                        TextField(Copy.headerValuePlaceholder, text: $header.value)
                            .textFieldStyle(.roundedBorder)
                        Button {
                            store.removeHeaderRow(header.id)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                Button {
                    store.addHeaderRow()
                } label: {
                    Label(Copy.addHeader, systemImage: "plus")
                        .font(.callout)
                }
                .buttonStyle(.borderless)
                ForEach(store.formErrors.of(.headers), id: \.self) { message in
                    ErrorLine(message)
                }
            }
        }
        .toggleStyle(.checkbox)
        .font(.callout)
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct FieldBlock<Field: View>: View {
    let label: String
    let errors: [String]
    var hint: String?
    @ViewBuilder var field: Field

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            field
            if errors.isEmpty, let hint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(errors, id: \.self) { ErrorLine($0) }
        }
    }
}

struct ErrorLine: View {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var body: some View {
        Label(message, systemImage: "exclamationmark.circle.fill")
            .font(.caption)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
    }
}
