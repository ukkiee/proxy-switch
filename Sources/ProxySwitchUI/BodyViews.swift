import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import SwiftUI

/// Keep the body or replace it with the text typed, whole: its format, the
/// code editor or a form's fields, and what is wrong with it.
struct BodySection: View {
    @Bindable var store: PanelStore
    let side: MessageSide
    let reveal: FormReveal

    /// Tall enough for a few lines, and short of taking the form over.
    private static let heights: ClosedRange<CGFloat> = 80...220

    var body: some View {
        let field = FormField.rewrite(.body, side)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(Copy.rewriteSection(.body))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                // Up here rather than under the text, where it would cost the form a line.
                if store.form.rewrite(side).body.replaces {
                    BodySize(bytes: store.form.rewrite(side).body.bytes)
                }
                Spacer()
                SegmentedSwitch(label: Copy.bodyChoiceLabel(side), options: [(false, Copy.bodyKeep), (true, Copy.bodyReplace)],
                                selection: Binding { store.form.rewrite(side).body.replaces } set: { store.setReplacesBody($0, side) })
            }
            if store.form.rewrite(side).body.replaces {
                BodyEditor(store: store, side: side, place: .form(Self.heights, reveal))
            }
            ErrorLines(field, store.formErrors.of(field))
        }
    }
}

/// The body's size against the limit, red past it.
private struct BodySize: View {
    let bytes: Int

    var body: some View {
        Text(Copy.bodySizeOfLimit(bytes))
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(bytes > RuleBook.forcedBodyLimit ? AnyShapeStyle(.red) : AnyShapeStyle(.tertiary))
    }
}

/// The body on a screen of its own, as tall as the panel may be. Always the
/// text itself, a form's fields included.
struct BodyScreen: View {
    @Bindable var store: PanelStore

    private var side: MessageSide { store.form.rewriteTab }

    var body: some View {
        ScreenFrame(scrolls: false) {
            SubscreenHeader(title: Copy.bodyChoiceLabel(side)) { store.back() }
        } middle: {
            BodyEditor(store: store, side: side, place: .screen)
                .font(.callout)
                .padding(.bottom, 10)
                .frame(idealHeight: PanelLook.maxHeight, maxHeight: .infinity)
        } bottom: {
            HStack(spacing: 8) {
                Text(Copy.rewriteSavedFromForm)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(Copy.done) { store.back() }
                    .buttonStyle(PanelButtonStyle(prominent: true))
            }
        }
    }
}

/// The format menu and buttons, the text or fields, and the lines under them.
private struct BodyEditor: View {
    enum Place {
        case form(ClosedRange<CGFloat>, FormReveal)
        case screen
    }

    @Bindable var store: PanelStore
    let side: MessageSide
    let place: Place

    @State private var handle = CodeEditorHandle()
    @State private var reader = BodyReader()
    /// What is said of the body now; nil until the first look, which is said
    /// at once. While typing, the next waits for a pause, since a text half
    /// typed is nearly always broken. The one before it stays until then.
    @State private var said: Said?
    /// The text the format button left alone, and why.
    @State private var unformatted: Unformatted?

    private static let pause = Duration.milliseconds(700)

    /// The type sent, in the menu, and the JSON problem, under the text: one
    /// reading of the body, so the two never speak of different texts.
    private struct Said: Equatable {
        /// The type the header rows set, nil for automatic.
        let declared: String?
        let sentType: String
        /// The format the menu's automatic choice names, nil with no text yet.
        let automatic: BodyFormat?
        let problem: JSONProblem?

        /// Whether typing made this out of `said`. Another declared type was
        /// chosen, and a problem that is gone is no longer to be said.
        func waits(after said: Said) -> Bool {
            self != said && declared == said.declared && (problem != nil || said.problem == nil)
        }
    }

    private struct Watched: Equatable {
        let text: String
        let now: Said
    }

    private struct Unformatted {
        let text: String
        let why: JSONLayout
    }

    private var text: Binding<String> {
        side == .request ? $store.form.request.body.text : $store.form.response.body.text
    }

    private var isScreen: Bool {
        if case .screen = place { return true }
        return false
    }

    var body: some View {
        let current = store.form.rewrite(side).body
        let type = store.form.bodyType(side)
        let syntax = store.form.bodySyntax(side)
        let declared = store.form.declaredBodyType(side)
        let reading = reader.read(current.text, declared, syntax)
        let automatic = current.text.isEmpty ? nil : BodyFormat(contentType: declared == nil ? reading.sentType : reader.automaticType(current.text))
        let now = Said(declared: declared, sentType: reading.sentType, automatic: automatic, problem: reading.problem)
        let shown = said.flatMap { now.waits(after: $0) ? $0 : nil } ?? now
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                BodyFormatMenu(store: store, side: side, type: type, automatic: shown.automatic)
                Spacer(minLength: 0)
                if syntax == .json {
                    Button(Copy.bodyIndent, action: indent)
                    .buttonStyle(HoverButtonStyle())
                    .disabled(!reading.canIndent)
                    .help(Copy.bodyIndentHelp)
                    .accessibilityHint(Copy.bodyIndentHelp)
                }
                if !isScreen {
                    Button { store.openBodyEditor() } label: {
                        Label(Copy.bodyEnlarge, systemImage: "arrow.up.left.and.arrow.down.right")
                            .labelStyle(EnlargeLabelStyle())
                    }
                    .buttonStyle(HoverButtonStyle())
                    .accessibilityLabel(Copy.bodyEnlargeLabel(side))
                }
            }
            .font(.system(size: 11, weight: .medium))
            switch place {
            case .form(_, let reveal) where store.form.editsBodyAsFields(side):
                BodyFieldRows(store: store, side: side, reveal: reveal)
            case .form(let heights, _):
                editor(syntax, shown.problem, .fitting(heights))
                if store.form.editsFormBodyAsText(side) {
                    Text(Copy.formBodyAsText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .screen:
                editor(syntax, shown.problem, .filling)
            }
            if let problem = shown.problem {
                WarningLine(Copy.jsonProblem(problem, sentType: shown.sentType))
                    .help(Copy.jsonProblemHelp(sentType: shown.sentType))
            }
            if let unformatted, unformatted.text.sameBytes(as: current.text) {
                switch unformatted.why {
                case .overLimit(let bytes): WarningLine(Copy.bodyIndentOverLimit(bytes: bytes))
                case .broken, .text: EmptyView()
                }
            }
            if current.textMissing && current.text.isEmpty {
                Text(Copy.rewriteBodyMissing)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isScreen {
                BodySize(bytes: current.bytes)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .task(id: Watched(text: current.text, now: now)) {
            if let said, now.waits(after: said) {
                do { try await Task.sleep(for: Self.pause) } catch { return }
            }
            said = now
        }
    }

    /// Lays out the text as it is on screen when the button is pressed.
    private func indent() {
        guard let text = handle.finishedText() else { return }
        let layout = JSONLayout(text)
        if case .text(let laidOut) = layout {
            unformatted = nil
            handle.replaceText(with: laidOut)
        } else {
            unformatted = Unformatted(text: text, why: layout)
        }
    }

    private func editor(_ syntax: BodyFormat, _ problem: JSONProblem?, _ height: CodeEditor.Height) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let line: Int? = switch problem {
        case .line(let line), .trailingComma(let line): line
        case .endsEarly, .sentAsText, nil: nil
        }
        return CodeEditor(text: text, contents: ByteText(wrappedValue: text.wrappedValue), syntax: syntax,
                          isAutomatic: store.form.bodyType(side) == .automatic, problemLine: line, height: height, label: Copy.bodyTextLabel(side), handle: handle,
                          keysChanged: store.bodyArea)
            .background(Color.primary.opacity(0.06), in: shape)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(store.editingBody ? BrandColor.color : Color.primary.opacity(0.14), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

private struct WarningLine: View {
    let words: String

    init(_ words: String) { self.words = words }

    var body: some View {
        Label(words, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Keeps the last reading: the form redraws the section for changes that
/// leave the body alone, and a body can be 64 KiB.
@MainActor
private final class BodyReader {
    private var last: (text: String, declared: String?, syntax: BodyFormat, reading: BodyReading)?
    private var lastAutomatic: (text: String, type: String)?

    func read(_ text: String, _ declared: String?, _ syntax: BodyFormat) -> BodyReading {
        if let last, last.declared == declared, last.syntax == syntax, last.text.sameBytes(as: text) { return last.reading }
        let reading = BodyReading(text: text, declared: declared, syntax: syntax)
        last = (text, declared, syntax, reading)
        return reading
    }

    /// The type the body would go out with were no header row to set one.
    func automaticType(_ text: String) -> String {
        if let lastAutomatic, lastAutomatic.text.sameBytes(as: text) { return lastAutomatic.type }
        let type = BodyReading.automaticType(text)
        lastAutomatic = (text, type)
        return type
    }
}

private struct EnlargeLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 9, weight: .semibold))
            configuration.title
        }
    }
}

/// The body's format: automatic, or one that also sets the Content-Type
/// header. A type the menu does not know shows as it is written.
private struct BodyFormatMenu: View {
    let store: PanelStore
    let side: MessageSide
    let type: BodyType
    /// What automatic sends the body as (`BodyEditor.Said`).
    let automatic: BodyFormat?

    /// Past this a type of the person's own is cut in the middle.
    private static let maxWidth: CGFloat = 190

    var body: some View {
        Menu {
            choice(Copy.bodyAutomatic(automatic), chosen: type == .automatic) { store.chooseBodyFormat(nil, side) }
            Divider()
            ForEach(BodyFormat.choices(side), id: \.self) { format in
                choice(Copy.bodyFormat(format), chosen: type == .format(format)) { store.chooseBodyFormat(format, side) }
            }
            if case .other = type {
                Divider()
                choice(title, chosen: true) {}
            }
        } label: {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .modifier(CappedWidth(cap: Self.maxWidth))
        .padding(.horizontal, 7)
        .frame(height: SegmentLook.height)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: SegmentLook.cornerRadius, style: .continuous))
        .help(help)
        .accessibilityLabel(Copy.bodyFormatLabel(side))
        .accessibilityValue(title)
        .accessibilityHint(Copy.bodyFormatHelp)
    }

    /// A type of the person's own is cut in the title, so it is whole here.
    private var help: String {
        if case .other(let value) = type { return value + "\n" + Copy.bodyFormatHelp }
        return Copy.bodyFormatHelp
    }

    private var title: String {
        switch type {
        case .automatic: Copy.bodyAutomatic(automatic)
        case .format(let format): Copy.bodyFormat(format)
        case .other(let value): Copy.bodyOtherType(value)
        }
    }

    private func choice(_ title: String, chosen: Bool, _ choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            if chosen { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

private struct CappedWidth: ViewModifier {
    let cap: CGFloat

    func body(content: Content) -> some View {
        WidthCap(cap: cap) { content }.fixedSize()
    }
}

/// An x-www-form-urlencoded body, a name and a value a row. The body's text
/// stays what is saved; the rows are that text read, and write it when edited.
private struct BodyFieldRows: View {
    @Bindable var store: PanelStore
    let side: MessageSide
    let reveal: FormReveal
    @State private var reader = FieldReader()
    @FocusState private var focusedRow: BodyField.ID?

    private var current: Binding<RewriteBody> {
        side == .request ? $store.form.request.body : $store.form.response.body
    }

    /// The field by its id, as the header rows are: one that is gone still reads and writes once.
    private func binding(_ field: BodyField) -> Binding<BodyField> {
        Binding { reader.field(field.id, in: current.wrappedValue) ?? field } set: { current.wrappedValue.update($0) }
    }

    var body: some View {
        let fields = reader.fields(of: current.wrappedValue)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(fields.enumerated()), id: \.element.id) { index, field in
                let number = index + 1
                HStack(spacing: 6) {
                    TextField(Copy.headerNamePlaceholder, text: binding(field).name)
                        .panelField(label: Copy.fieldNameLabel(number))
                        .nameColumn(field.name, besideValue: true)
                        .focused($focusedRow, equals: field.id)
                    TextField(Copy.headerValuePlaceholder, text: binding(field).value)
                        .panelField(label: Copy.fieldValueLabel(number))
                    Button { current.wrappedValue.removeField(field.id) } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(HoverButtonStyle(inset: 3))
                    .accessibilityLabel(Copy.fieldDeleteRow(number, name: field.name))
                }
                .id(FormSpot.bodyField(field.id))
            }
            Button {
                let id = current.wrappedValue.addField()
                // The new row's field exists only after this update.
                DispatchQueue.main.async { focusedRow = id }
                reveal(.bodyField(id))
            } label: {
                Label(Copy.addField, systemImage: "plus")
                    .font(.callout)
            }
            .buttonStyle(HoverButtonStyle())
            .disabled(fields.count >= RewriteBody.fieldLimit)
            .help(fields.count >= RewriteBody.fieldLimit ? Copy.addFieldAtLimit : "")
        }
        .font(.callout)
    }
}

/// Keeps the rows last read: every row's fields ask for their own, and each
/// reading goes through the whole text.
@MainActor
private final class FieldReader {
    private var last: (body: RewriteBody, fields: [BodyField], places: [BodyField.ID: Int])?

    private func read(_ body: RewriteBody) -> (fields: [BodyField], places: [BodyField.ID: Int]) {
        if let last, last.body.hasSameFields(as: body) { return (last.fields, last.places) }
        let fields = body.fields
        let places = Dictionary(uniqueKeysWithValues: fields.enumerated().map { ($0.element.id, $0.offset) })
        last = (body, fields, places)
        return (fields, places)
    }

    func fields(of body: RewriteBody) -> [BodyField] { read(body).fields }

    func field(_ id: BodyField.ID, in body: RewriteBody) -> BodyField? {
        let (fields, places) = read(body)
        return places[id].map { fields[$0] }
    }
}
