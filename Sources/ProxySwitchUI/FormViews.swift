import SwiftUI
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation

/// A place the form scrolls to so it can be seen: a field and its errors, a
/// header row, or the errors under the whole form.
enum FormSpot: Hashable {
    case field(FormField)
    case headerRow(HeaderField.ID)
    case headerErrors
    case formErrors
}

/// Scrolls the form the least that shows the spot whole. Waits a turn: the
/// spot is often a view that only exists after this update.
@MainActor
struct FormReveal {
    let proxy: ScrollViewProxy
    let reduceMotion: Bool

    func callAsFunction(_ spot: FormSpot) {
        DispatchQueue.main.async {
            if reduceMotion {
                proxy.scrollTo(spot)
            } else {
                withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(spot) }
            }
        }
    }
}

/// Adding and editing share one screen; editing adds "규칙 삭제".
struct RuleFormScreen: View {
    @Bindable var store: PanelStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isEditing: Bool {
        if case .edit = store.navigation.screen { return true }
        return false
    }

    var body: some View {
        ScreenFrame {
            SubscreenHeader(title: isEditing ? Copy.editTitle : Copy.addTitle) { store.back() }
        } middle: {
            ScrollViewReader { proxy in
                let reveal = FormReveal(proxy: proxy, reduceMotion: reduceMotion)
                fields(reveal)
                    .onChange(of: errorSpots) { old, new in
                        if let spot = new.first(where: { !old.contains($0) }) { reveal(spot) }
                    }
            }
        } bottom: {
            actions
        }
    }

    /// The spots that hold an error, top to bottom.
    private var errorSpots: [FormSpot] {
        var spots = [FormField.pattern, .regexHosts, .target, .note]
            .filter { !store.formErrors.of($0).isEmpty }
            .map(FormSpot.field)
        if !store.formErrors.of(.headers).isEmpty { spots.append(.headerErrors) }
        if !store.formErrors.of(.general).isEmpty || store.formFailure != nil { spots.append(.formErrors) }
        return spots
    }

    private func fields(_ reveal: FormReveal) -> some View {
        fieldStack(reveal)
            .onChange(of: store.form.pattern) { store.formErrors.edited(.pattern) }
            .onChange(of: store.form.useRegex) { store.formErrors.edited(.pattern) }
            .onChange(of: store.form.regexHosts) { store.formErrors.edited(.regexHosts) }
            .onChange(of: store.form.target) { store.formErrors.edited(.target) }
            .onChange(of: store.form.targetMode) { store.formErrors.edited(.target) }
            .onChange(of: store.form.note) { store.formErrors.edited(.note) }
            .onChange(of: store.form.headers) { store.formErrors.edited(.headers) }
    }

    private func fieldStack(_ reveal: FormReveal) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(Copy.patternLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    ModeSwitch(label: Copy.patternModeLabel, off: Copy.patternModeAddress, on: Copy.patternModeRegex, isOn: $store.form.useRegex)
                }
                TextField(store.form.useRegex ? Copy.regexPlaceholder : Copy.patternPlaceholder, text: $store.form.pattern)
                    .panelField()
                    .font(.system(.body, design: store.form.useRegex ? .monospaced : .default))
                ForEach(store.formErrors.of(.pattern), id: \.self) { ErrorLine($0) }
            }
            .id(FormSpot.field(.pattern))
            if store.form.useRegex {
                FieldBlock(label: Copy.regexHostsLabel, errors: store.formErrors.of(.regexHosts), hint: Copy.regexHostsHint) {
                    TextField(Copy.regexHostsPlaceholder, text: $store.form.regexHosts)
                        .panelField()
                }
                .id(FormSpot.field(.regexHosts))
            }
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(Copy.targetLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    ModeSwitch(label: Copy.targetModeLabel, off: Copy.targetModeServer, on: Copy.targetModePassthrough,
                               isOn: passthroughChosen, segmentWidth: 64)
                }
                switch store.form.targetMode {
                case .server:
                    VStack(alignment: .leading, spacing: 4) {
                        TextField(Copy.targetPlaceholder, text: $store.form.target)
                            .panelField()
                        FieldNotes(errors: store.formErrors.of(.target), hint: Copy.targetHint)
                    }
                case .passthrough:
                    Text(Copy.passthroughExplained)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .id(FormSpot.field(.target))
            FieldBlock(label: Copy.noteLabel, errors: store.formErrors.of(.note)) {
                TextField(Copy.notePlaceholder, text: $store.form.note)
                    .panelField()
            }
            .id(FormSpot.field(.note))
            Button {
                // Fields appear at once and the surface grows over them: a
                // text field fading in draws a black box for a moment.
                store.form.showsAdvanced.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(store.form.showsAdvanced ? 90 : 0))
                        .animation(PanelLook.screenAnimation, value: store.form.showsAdvanced)
                    Text(Copy.advanced)
                        .font(.callout.weight(.medium))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(HoverButtonStyle(color: .primary))
            if store.form.showsAdvanced {
                AdvancedFields(store: store, reveal: reveal)
            }
            // A stack only while there is something in it: an empty one
            // would still take the stack's spacing.
            if !store.formErrors.of(.general).isEmpty || store.formFailure != nil {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(store.formErrors.of(.general), id: \.self) { message in
                        ErrorLine(message)
                    }
                    if let failure = store.formFailure {
                        ErrorLine(failure)
                    }
                }
                .id(FormSpot.formErrors)
            }
        }
    }

    private var passthroughChosen: Binding<Bool> {
        Binding { store.form.targetMode == .passthrough } set: { store.form.targetMode = $0 ? .passthrough : .server }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if isEditing {
                Button(Copy.delete, role: .destructive) {
                    if let rule = store.editingRule { store.actions?.deleteRule(rule.id) }
                }
                .buttonStyle(HoverButtonStyle(color: .red))
            }
            Spacer()
            Button(Copy.cancel) { store.back() }
            Button(Copy.save) { store.actions?.saveForm() }
                .buttonStyle(PanelButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(store.busy)
        }
    }
}

/// A checkbox with a line under it saying when to use it.
struct HintedToggle: View {
    let title: String
    let hint: String
    @Binding var isOn: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(title, isOn: $isOn)
            Text(hint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 20)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct AdvancedFields: View {
    @Bindable var store: PanelStore
    let reveal: FormReveal
    /// The header row whose name field has the keyboard.
    @FocusState private var focusedHeader: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.form.targetMode.uses(.keepHost) {
                Toggle(Copy.keepHost, isOn: $store.form.keepHost)
            }
            if store.form.targetMode.uses(.rewriteOrigin) {
                HintedToggle(title: Copy.rewriteOrigin, hint: Copy.rewriteOriginHint, isOn: $store.form.rewriteOrigin)
            }
            if store.form.targetMode.uses(.cors) {
                HintedToggle(title: Copy.cors, hint: Copy.corsHint, isOn: $store.form.cors)
            }
            if store.form.targetMode.uses(.cacheOff) {
                HintedToggle(title: Copy.cacheOff, hint: Copy.cacheOffHint, isOn: $store.form.cacheOff)
            }
            if store.form.targetMode.uses(.responseHeaders), !store.form.responseHeaders.isEmpty {
                Text(Copy.responseHeadersSetWithPxs(store.form.responseHeaders.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if store.form.targetMode.uses(.headers) {
                headerRows
            }
        }
        .toggleStyle(PanelCheckboxStyle())
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var headerRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Copy.headersLabel)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            ForEach($store.form.headers) { $header in
                HStack(spacing: 6) {
                    TextField(Copy.headerNamePlaceholder, text: $header.name)
                        .panelField()
                        .frame(width: 120)
                        .focused($focusedHeader, equals: header.id)
                    TextField(Copy.headerValuePlaceholder, text: $header.value)
                        .panelField()
                    Button {
                        store.removeHeaderRow(header.id)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(HoverButtonStyle(inset: 3))
                }
                .id(FormSpot.headerRow(header.id))
            }
            Button {
                // One unnamed row at a time: asking again goes to it.
                let unnamed = store.form.headers.first { $0.name.trimmingCharacters(in: .whitespaces).isEmpty }
                let row = unnamed?.id ?? store.addHeaderRow()
                // The new row's field exists only after this update.
                DispatchQueue.main.async { focusedHeader = row }
                reveal(.headerRow(row))
            } label: {
                Label(Copy.addHeader, systemImage: "plus")
                    .font(.callout)
            }
            .buttonStyle(HoverButtonStyle())
            let errors = store.formErrors.of(.headers)
            if !errors.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(errors, id: \.self) { ErrorLine($0) }
                }
                .id(FormSpot.headerErrors)
            }
        }
    }
}

/// A two-way choice whose highlight slides to the chosen side.
struct ModeSwitch: View {
    let label: String
    let off: String
    let on: String
    @Binding var isOn: Bool
    /// Wide enough for the longer of the two titles.
    var segmentWidth: CGFloat = 46

    /// The side under the pointer.
    @State private var hovered: Bool?

    private static let height: CGFloat = 20

    var body: some View {
        HStack(spacing: 0) {
            segment(off, chooses: false)
            segment(on, chooses: true)
        }
        .background(alignment: .leading) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(BrandColor.color)
                .frame(width: segmentWidth, height: Self.height)
                .offset(x: isOn ? segmentWidth : 0)
                .animation(.snappy(duration: 0.22), value: isOn)
        }
        .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private func segment(_ title: String, chooses value: Bool) -> some View {
        Button { isOn = value } label: {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isOn == value ? Color.white : Color.primary.opacity(hovered == value ? 1 : 0.7))
                .onHover { inside in
                    if inside { hovered = value } else if hovered == value { hovered = nil }
                }
                .frame(width: segmentWidth, height: Self.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn == value ? .isSelected : [])
    }
}

/// The panel's text field: a quiet box whose outline takes the accent colour
/// while it has the keys.
private struct PanelField: ViewModifier {
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .focused($focused)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(focused ? BrandColor.color : Color.primary.opacity(0.14), lineWidth: 1)
            }
    }
}

extension View {
    func panelField() -> some View { modifier(PanelField()) }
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
            FieldNotes(errors: errors, hint: hint)
        }
    }
}

/// What sits under a field: its errors, or its hint while there are none.
struct FieldNotes: View {
    let errors: [String]
    var hint: String?

    var body: some View {
        if errors.isEmpty, let hint {
            Text(hint)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(errors, id: \.self) { ErrorLine($0) }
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
