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
            SubscreenHeader(title: isEditing ? Copy.editTitle : Copy.addTitle) {
                store.back()
            } trailing: {
                // Up here, away from delete and save: a rarer action that
                // leaves the edited rule as it is.
                if isEditing {
                    Button { store.openDuplicate() } label: {
                        Label(Copy.duplicate, systemImage: "plus.square.on.square")
                            .font(.callout)
                    }
                    .buttonStyle(HoverButtonStyle(inset: 4))
                    .help(Copy.duplicateHelp)
                    .accessibilityLabel(Copy.duplicateRule)
                    .accessibilityHint(Copy.duplicateHelp)
                }
            }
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
            .filter { !store.formErrors.of($0).isEmpty || ($0 == .pattern && !store.formErrors.of(.match).isEmpty) }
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
            // Core's method problems (a replaced request body no chosen method sends) sit under the whole form.
            .onChange(of: store.form.methods) { store.formMethodsChanged() }
    }

    private func fieldStack(_ reveal: FormReveal) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(Copy.patternLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    // Beside the pattern, as a request line puts the method before
                    // the address; a menu so the form stays as tall as it was.
                    MethodMenu(form: $store.form)
                    ModeSwitch(label: Copy.patternModeLabel, off: Copy.patternModeAddress, on: Copy.patternModeRegex, isOn: $store.form.useRegex)
                }
                TextField(store.form.useRegex ? Copy.regexPlaceholder : Copy.patternPlaceholder, text: $store.form.pattern)
                    // A duplicate is saved only on a new pattern, so the keys start there.
                    .panelField(label: Copy.patternLabel, focusedOnAppear: store.form.duplicating != nil)
                    .font(.system(.body, design: store.form.useRegex ? .monospaced : .default))
                ForEach(store.formErrors.of(.pattern) + store.formErrors.of(.match), id: \.self) { ErrorLine($0) }
            }
            .id(FormSpot.field(.pattern))
            if store.form.useRegex {
                FieldBlock(label: Copy.regexHostsLabel, errors: store.formErrors.of(.regexHosts), hint: Copy.regexHostsHint) {
                    TextField(Copy.regexHostsPlaceholder, text: $store.form.regexHosts)
                        .panelField(label: Copy.regexHostsLabel, hint: Copy.regexHostsHint)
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
                               isOn: passthroughChosen)
                }
                switch store.form.targetMode {
                case .server:
                    // The ports stand in for the hint while the field is empty: they
                    // show the form by example, and the form keeps its height.
                    let offersPorts = store.form.suggestsTargetPorts && !store.portChips.isEmpty
                    let hint = offersPorts ? nil : Copy.targetHint
                    VStack(alignment: .leading, spacing: 4) {
                        TextField(Copy.targetPlaceholder, text: $store.form.target)
                            .panelField(label: Copy.targetLabel, hint: hint)
                        FieldNotes(errors: store.formErrors.of(.target), hint: hint)
                        if offersPorts {
                            PortChipRow(chips: store.portChips) { store.form.target = $0.target }
                        }
                    }
                case .passthrough:
                    Text(Copy.passthroughExplained)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Under either choice and outside Advanced, so it shows while
                // Advanced is closed and when "passthrough" is typed in the field.
                if let warning = store.form.passthroughRequestBodyWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .id(FormSpot.field(.target))
            FieldBlock(label: Copy.noteLabel, errors: store.formErrors.of(.note)) {
                TextField(Copy.notePlaceholder, text: $store.form.note)
                    .panelField(label: Copy.noteLabel)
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
                        .accessibilityHidden(true)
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

/// Listening ports on one line; choosing one fills the target field. As
/// many chips as fit with their folder names readable, in the order given:
/// a name cut to a few letters would not tell one server from another.
struct PortChipRow: View {
    let chips: [PortChip]
    let choose: (PortChip) -> Void

    /// Past this a folder name is cut, so one long name cannot push out the rest.
    private static let folderWidth: CGFloat = 80

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Array(stride(from: chips.count, through: 1, by: -1)), id: \.self) { count in
                row(Array(chips.prefix(count)))
            }
        }
    }

    private func row(_ shown: [PortChip]) -> some View {
        HStack(spacing: 6) {
            Text(Copy.portSuggestionsLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
            ForEach(shown) { chip in
                Button { choose(chip) } label: {
                    HStack(spacing: 4) {
                        Text(verbatim: String(chip.port))
                            .monospacedDigit()
                            .fontWeight(.medium)
                        Text(chip.folder)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(maxWidth: Self.folderWidth, alignment: .leading)
                    }
                    .font(.caption)
                    .fixedSize()
                }
                .buttonStyle(ChipButtonStyle(quiet: chip.hasRule))
                .help(chip.help)
                .accessibilityLabel(chip.accessibilityLabel)
            }
            Spacer(minLength: 0)
        }
    }
}

/// A small rounded button that brightens under the pointer. A quiet one
/// stands for a choice that is already taken care of.
struct ChipButtonStyle: ButtonStyle {
    var quiet = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, quiet: quiet)
    }

    private struct Face: View {
        let configuration: Configuration
        let quiet: Bool
        @State private var hovered = false

        var body: some View {
            configuration.label
                .foregroundStyle(Color.primary.opacity(quiet && !hovered ? 0.55 : 1))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(configuration.isPressed ? 0.16 : hovered ? 0.11 : 0.06),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
                .animation(.easeOut(duration: 0.12), value: hovered)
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
            if let note = store.form.setWithPxsNote {
                VStack(alignment: .leading, spacing: 3) {
                    Text(note)
                        .foregroundStyle(.secondary)
                    if let warning = store.form.responseCookieWarning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption)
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
                        .panelField(label: Copy.headerNameLabel)
                        .frame(width: 120)
                        .focused($focusedHeader, equals: header.id)
                    TextField(Copy.headerValuePlaceholder, text: $header.value)
                        .panelField(label: Copy.headerValueLabel)
                    Button {
                        store.removeHeaderRow(header.id)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(HoverButtonStyle(inset: 3))
                    .accessibilityLabel(Copy.removeHeader)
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

/// The methods a rule takes, chosen one by one from a menu; none chosen is
/// every method. Shown as the rule row shows them.
struct MethodMenu: View {
    @Binding var form: RuleForm

    var body: some View {
        Menu {
            Button {
                form.methods = nil
            } label: {
                if form.methods == nil { Label(Copy.methodsAny, systemImage: "checkmark") } else { Text(Copy.methodsAny) }
            }
            .accessibilityLabel(Copy.methodsAll)
            ForEach(Copy.methodMenuGroups, id: \.self) { group in
                Divider()
                ForEach(group, id: \.self) { method in
                    Toggle(method.rawValue, isOn: Binding { form.methods?.contains(method) == true } set: { _ in form.toggle(method) })
                }
            }
        } label: {
            Text(form.methods.map(Copy.methodsShort) ?? Copy.methodsAny)
                .font(.system(size: 11, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .padding(.horizontal, 7)
        .frame(height: SegmentLook.height)
        .background(Color.primary.opacity(form.methods == nil ? 0.06 : 0.12),
                    in: RoundedRectangle(cornerRadius: SegmentLook.cornerRadius, style: .continuous))
        .help(Copy.methodsHelp)
        .accessibilityLabel(Copy.methodsLabel)
        .accessibilityValue(form.methods.map(RuleMethod.text) ?? Copy.methodsAll)
        .accessibilityHint(Copy.methodsHelp)
    }
}

/// A two-way choice whose highlight slides to the chosen side.
struct ModeSwitch: View {
    let label: String
    let off: String
    let on: String
    @Binding var isOn: Bool

    var body: some View {
        SegmentedSwitch(label: label, options: [(false, off), (true, on)], selection: $isOn)
    }
}

enum SegmentLook {
    static let height: CGFloat = 20
    /// The same on both sides of every title, so a long title is never
    /// tighter in its segment than a short one.
    static let titlePadding: CGFloat = 9
    static let cornerRadius: CGFloat = 5
}

/// A choice among a few options whose highlight slides to the chosen one.
/// Each segment is as wide as its title.
struct SegmentedSwitch<Value: Hashable>: View {
    let label: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value

    /// The option under the pointer.
    @State private var hovered: Value?
    @Namespace private var highlight

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { index in
                segment(options[index].title, chooses: options[index].value)
            }
        }
        .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: SegmentLook.cornerRadius, style: .continuous))
        .animation(.snappy(duration: 0.22), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private func segment(_ title: String, chooses value: Value) -> some View {
        let chosen = selection == value
        return Button { selection = value } label: {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(chosen ? Color.white : Color.primary.opacity(hovered == value ? 1 : 0.7))
                .padding(.horizontal, SegmentLook.titlePadding)
                .frame(height: SegmentLook.height)
                .background {
                    if chosen {
                        RoundedRectangle(cornerRadius: SegmentLook.cornerRadius, style: .continuous)
                            .fill(BrandColor.color)
                            .matchedGeometryEffect(id: "highlight", in: highlight)
                    }
                }
                .onHover { inside in
                    if inside { hovered = value } else if hovered == value { hovered = nil }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The panel's text field: a quiet box whose outline takes the accent colour
/// while it has the keys. VoiceOver names it by the label shown above it, not
/// by its placeholder, and reads the help line under it as its hint.
private struct PanelField: ViewModifier {
    let label: String
    var hint: String?
    var vertical: CGFloat = 6
    var focusedOnAppear = false
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(label)
            // An empty hint rather than none: a branch here would rebuild the
            // field, and drop its focus, when the hint comes and goes as you type.
            .accessibilityHint(hint ?? "")
            .textFieldStyle(.plain)
            .focused($focused)
            .padding(.horizontal, 8)
            .padding(.vertical, vertical)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(focused ? BrandColor.color : Color.primary.opacity(0.14), lineWidth: 1)
            }
            .onAppear {
                // A turn later: focus set while the screen is still being built is dropped.
                if focusedOnAppear { DispatchQueue.main.async { focused = true } }
            }
    }
}

extension View {
    /// `hint` is the help line under the field, which `FieldNotes` keeps from VoiceOver.
    func panelField(label: String, hint: String? = nil, focusedOnAppear: Bool = false) -> some View {
        modifier(PanelField(label: label, hint: hint, focusedOnAppear: focusedOnAppear))
    }
    /// As tall as a segmented switch, to sit in one row with it.
    func compactPanelField(label: String) -> some View { modifier(PanelField(label: label, vertical: 3)) }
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
/// The field reads the hint itself (`panelField(label:hint:)`), so VoiceOver
/// skips the line here instead of reading it twice.
struct FieldNotes: View {
    let errors: [String]
    var hint: String?

    var body: some View {
        if errors.isEmpty, let hint {
            Text(hint)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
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
