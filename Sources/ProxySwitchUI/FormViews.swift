import SwiftUI
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation

/// A place the form scrolls to so it can be seen: the first error said under
/// a field, a row of the request and response editor, its tabs, or the errors
/// under the whole form.
enum FormSpot: Hashable {
    case error(FormField)
    case rewriteRow(RewriteRow.ID)
    case bodyField(BodyField.ID)
    case rewriteTabs
    case formErrors
}

/// Scrolls the form the least that shows the spot whole, or puts it at
/// `anchor`. An error goes to the middle: at an edge it would sit under the
/// fade (`EdgeFade`), away from the row it is about. Waits a turn: the spot is
/// often a view that only exists after this update.
@MainActor
struct FormReveal {
    let proxy: ScrollViewProxy
    let reduceMotion: Bool

    func callAsFunction(_ spot: FormSpot, anchor: UnitPoint? = nil) {
        DispatchQueue.main.async {
            if reduceMotion {
                proxy.scrollTo(spot, anchor: anchor)
            } else {
                withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(spot, anchor: anchor) }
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

    /// Duplicate and delete are about the rule in the list, which can be
    /// deleted elsewhere while this screen is open.
    private var actsOnSavedRule: Bool { isEditing && store.editingRule != nil }

    var body: some View {
        ScreenFrame {
            SubscreenHeader(title: isEditing ? Copy.editTitle : Copy.addTitle) {
                store.back()
            } trailing: {
                // Up here, away from delete and save: a rarer action that
                // leaves the edited rule as it is.
                if actsOnSavedRule {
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
                    // At once too: the form comes back with the Controller's refusal.
                    .onChange(of: store.refusedSaves, initial: true) {
                        if let spot = errorSpots.first { reveal(spot, anchor: .center) }
                    }
            }
        } bottom: {
            actions
        }
    }

    /// The spots that hold an error, top to bottom. The editor's are on its
    /// tab shown under the target, or on the row that leads to its screen.
    private var errorSpots: [FormSpot] {
        var spots = [FormField.pattern, .graphQL, .regexHosts, .target]
            .filter { !store.formErrors.of($0).isEmpty || ($0 == .pattern && !store.formErrors.of(.match).isEmpty) }
            .map(FormSpot.error)
        switch store.form.rewriteLayout {
        case .inline:
            spots += FormField.editorFields(store.form.rewriteTab)
                .filter { !store.formErrors.of($0).isEmpty }
                .map(FormSpot.error)
        case .separate:
            if store.formErrors.any(on: .request) || store.formErrors.any(on: .response) { spots.append(.rewriteTabs) }
        }
        if !store.formErrors.of(.note).isEmpty { spots.append(.error(.note)) }
        if !store.formErrors.of(.group).isEmpty { spots.append(.error(.group)) }
        if !store.formErrors.of(.general).isEmpty || store.formFailure != nil { spots.append(.formErrors) }
        return spots
    }

    private func fields(_ reveal: FormReveal) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(Copy.patternLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    // Beside the pattern, as a request line puts the method before
                    // the address; a menu so the form stays as tall as it was.
                    MethodMenu(form: $store.form) { store.askForGraphQLNames() }
                    ModeSwitch(label: Copy.patternModeLabel, off: Copy.patternModeAddress, on: Copy.patternModeRegex, isOn: $store.form.useRegex)
                }
                TextField(store.form.useRegex ? Copy.regexPlaceholder : Copy.patternPlaceholder, text: $store.form.pattern)
                    // A duplicate is saved only on a new pattern, so the keys start there.
                    .panelField(label: Copy.patternLabel, focusedOnAppear: store.form.duplicating != nil)
                    .font(.system(.body, design: store.form.useRegex ? .monospaced : .default))
                ErrorLines(.pattern, store.formErrors.of(.pattern) + store.formErrors.of(.match))
            }
            if store.form.showsGraphQL {
                FieldBlock(label: Copy.graphQLLabel, field: .graphQL, errors: store.formErrors.of(.graphQL), hint: Copy.graphQLHint) {
                    TextField(Copy.graphQLPlaceholder, text: $store.form.graphQLNames)
                        .panelField(label: Copy.graphQLLabel, hint: Copy.graphQLHint, focusAsks: store.graphQLFieldAsks)
                        .autocorrectionDisabled()
                }
            }
            if store.form.useRegex {
                FieldBlock(label: Copy.regexHostsLabel, field: .regexHosts, errors: store.formErrors.of(.regexHosts), hint: Copy.regexHostsHint) {
                    TextField(Copy.regexHostsPlaceholder, text: $store.form.regexHosts)
                        .panelField(label: Copy.regexHostsLabel, hint: Copy.regexHostsHint)
                }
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
                        FieldNotes(field: .target, errors: store.formErrors.of(.target), hint: hint)
                        if offersPorts {
                            PortChipRow(chips: store.portChips) { store.form.target = $0.target }
                        }
                    }
                case .passthrough:
                    Text(store.form.passthroughNote)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Under either choice, so it shows when "passthrough" is typed
                // in the field and while the body is on another screen.
                if let warning = store.form.passthroughRequestBodyWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            switch store.form.rewriteLayout {
            case .inline: RewriteEditor(store: store, reveal: reveal, boxed: true)
            case .separate: RewriteRowLink(store: store).id(FormSpot.rewriteTabs)
            }
            FieldBlock(label: Copy.noteLabel, field: .note, errors: store.formErrors.of(.note)) {
                TextField(Copy.notePlaceholder, text: $store.form.note)
                    .panelField(label: Copy.noteLabel)
            }
            advancedFold(reveal)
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

    @ViewBuilder
    private func advancedFold(_ reveal: FormReveal) -> some View {
            Button {
                // Fields appear at once and the surface grows over them: a
                // text field fading in draws a black box for a moment.
                store.form.showsAdvanced.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(store.form.showsAdvanced ? 90 : 0))
                        .animation(reduceMotion ? nil : PanelLook.screenAnimation, value: store.form.showsAdvanced)
                        .accessibilityHidden(true)
                    Text(Copy.advanced)
                        .font(.callout.weight(.medium))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(HoverButtonStyle(color: .primary))
            if store.form.showsAdvanced {
                AdvancedFields(store: store)
            }
    }

    private var passthroughChosen: Binding<Bool> {
        Binding { store.form.targetMode == .passthrough } set: { store.form.targetMode = $0 ? .passthrough : .server }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if actsOnSavedRule {
                Button(Copy.delete, role: .destructive) {
                    if let rule = store.editingRule { store.actions?.deleteRule(rule.id) }
                }
                .buttonStyle(HoverButtonStyle(color: .red))
            }
            Spacer()
            Button(Copy.cancel) { store.back() }
            Button(Copy.save) { store.actions?.saveForm() }
                .buttonStyle(PanelButtonStyle(prominent: true))
                // Return types a line break in a body field.
                .keyboardShortcut(store.editingBody ? nil : .defaultAction)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.form.uses(.keepHost) {
                Toggle(Copy.keepHost, isOn: $store.form.keepHost)
            }
            if store.form.uses(.rewriteOrigin) {
                HintedToggle(title: Copy.rewriteOrigin, hint: Copy.rewriteOriginHint, isOn: $store.form.rewriteOrigin)
            }
            if store.form.uses(.cors) {
                HintedToggle(title: Copy.cors, hint: Copy.corsHint, isOn: $store.form.cors)
            }
            if store.form.uses(.cacheOff) {
                HintedToggle(title: Copy.cacheOff, hint: Copy.cacheOffHint, isOn: $store.form.cacheOff)
            }
            GroupField(store: store)
            if let note = store.form.setWithPxsNote {
                Text(note)
                    .foregroundStyle(.secondary)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(PanelCheckboxStyle())
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// The rule's group: typed, or picked from the groups there are.
struct GroupField: View {
    @Bindable var store: PanelStore

    var body: some View {
        let names = store.savedGroups
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(Copy.groupWord)
                TextField(Copy.groupNone, text: $store.form.group)
                    .autocorrectionDisabled()
                    // Room for the button over the field's end.
                    .padding(.trailing, names.isEmpty ? 0 : 18)
                    .panelField(label: Copy.groupWord, hint: Copy.groupHint, vertical: 3)
                    .overlay(alignment: .trailing) {
                        if !names.isEmpty { menu(names).padding(.trailing, 4) }
                    }
            }
            FieldNotes(field: .group, errors: store.formErrors.of(.group), hint: Copy.groupHint)
        }
    }

    private func menu(_ names: [String]) -> some View {
        let sections = GroupMenu.formChoices(saved: names, typed: store.form.group)
        return Menu {
            ForEach(sections.indices, id: \.self) { index in
                if index > 0 { Divider() }
                ForEach(sections[index]) { choice in
                    Toggle(choice.title, isOn: Binding { choice.checked } set: { _ in store.chooseFormGroup(choice.name) })
                }
            }
        } label: {
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .frame(width: 14, height: 14)
        }
        .menuStyle(.button)
        .buttonStyle(HoverButtonStyle(inset: 2))
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Copy.groupChoose)
        .accessibilityLabel(Copy.groupChoose)
    }
}

/// The methods a rule takes, chosen one by one from a menu; none chosen is
/// every method. Shown as the rule row shows them.
struct MethodMenu: View {
    @Binding var form: RuleForm
    /// The last item: a second condition of the request, kept out of the form until asked for.
    let askForGraphQL: () -> Void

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
            Divider()
            Button(Copy.graphQLMenuItem, action: askForGraphQL)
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

/// A choice among a few options whose highlight slides to the chosen one, or
/// is there at once with reduced motion. Each segment is as wide as its title.
struct SegmentedSwitch<Value: Hashable>: View {
    let label: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value

    /// The option under the pointer.
    @State private var hovered: Value?
    @Namespace private var highlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { index in
                segment(options[index].title, chooses: options[index].value)
            }
        }
        .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: SegmentLook.cornerRadius, style: .continuous))
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: selection)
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
    /// Counts up each time something else on screen puts the keys here; 0 before the first.
    var focusAsks = 0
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
                if focusedOnAppear || focusAsks > 0 { DispatchQueue.main.async { focused = true } }
            }
            .onChange(of: focusAsks) { DispatchQueue.main.async { focused = true } }
    }
}

extension View {
    /// `hint` is the help line under the field, which `FieldNotes` keeps from VoiceOver.
    func panelField(label: String, hint: String? = nil, vertical: CGFloat = 6, focusedOnAppear: Bool = false, focusAsks: Int = 0) -> some View {
        modifier(PanelField(label: label, hint: hint, vertical: vertical, focusedOnAppear: focusedOnAppear, focusAsks: focusAsks))
    }
    /// As tall as a segmented switch, to sit in one row with it.
    func compactPanelField(label: String) -> some View { modifier(PanelField(label: label, vertical: 3)) }
}

struct FieldBlock<Input: View>: View {
    let label: String
    let field: FormField
    let errors: [String]
    var hint: String?
    @ViewBuilder var input: Input

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            input
            FieldNotes(field: field, errors: errors, hint: hint)
        }
    }
}

/// What sits under a field: its errors, or its hint while there are none.
/// The field reads the hint itself (`panelField(label:hint:)`), so VoiceOver
/// skips the line here instead of reading it twice.
struct FieldNotes: View {
    let field: FormField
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
        ErrorLines(field, errors)
    }
}

/// What is said under `field`, line by line. A refused save scrolls to the first.
struct ErrorLines: View {
    let field: FormField
    let messages: [String]

    init(_ field: FormField, _ messages: [String]) {
        self.field = field
        self.messages = messages
    }

    var body: some View {
        if let first = messages.first {
            ErrorLine(first).id(FormSpot.error(field))
        }
        // By place: two rows wrong in the same way are said twice.
        ForEach(Array(messages.enumerated().dropFirst()), id: \.offset) { ErrorLine($0.element) }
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
