import AppKit
import SwiftUI
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation

/// The request and response editor: two tabs, each with headers, cookies
/// and a body. The add screen for a rule that only changes messages shows
/// it under the target; every other form reaches it on its own screen
/// (`RewriteScreen`). Both edit `store.form`, so what is typed stays when
/// going back, and the form saves it.
struct RewriteEditor: View {
    @Bindable var store: PanelStore
    let reveal: FormReveal
    /// On the add and edit screen, inside a box that sets it apart from the
    /// form's own fields; on its own screen, bare.
    var boxed = false
    /// The row whose name field has the keys.
    @FocusState private var focusedRow: UUID?

    private var side: MessageSide { store.form.rewriteTab }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RewriteTabs(store: store)
                .id(FormSpot.rewriteTabs)
            rowsSection(.headers)
            rowsSection(.cookies)
            BodySection(store: store, side: side)
                .id(FormSpot.field(.rewrite(.body, side)))
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(boxed ? 10 : 0)
        .background(boxed ? Color.primary.opacity(0.04) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onChange(of: store.form.request.headers) { store.formErrors.edited(.headers) }
        .onChange(of: store.form.request.cookies) { store.formErrors.edited(.cookies) }
        .onChange(of: store.form.request.body) { store.formErrors.edited(.requestBody) }
        .onChange(of: store.form.response.headers) { store.formErrors.edited(.responseHeaders) }
        .onChange(of: store.form.response.cookies) { store.formErrors.edited(.responseCookies) }
        .onChange(of: store.form.response.body) { store.formErrors.edited(.responseBody) }
    }

    private func rows(_ section: RewriteSection) -> Binding<[RewriteRow]> {
        switch (section, side) {
        case (.cookies, .request): $store.form.request.cookies
        case (.cookies, .response): $store.form.response.cookies
        case (_, .request): $store.form.request.headers
        case (_, .response): $store.form.response.headers
        }
    }

    private func rowsSection(_ section: RewriteSection) -> some View {
        let field = FormField.rewrite(section, side)
        let rows = rows(section)
        return VStack(alignment: .leading, spacing: 6) {
            Text(Copy.rewriteSection(section))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            if rows.wrappedValue.contains(where: { $0.action == .set && $0.valueMissing && $0.value.isEmpty }) {
                Text(Copy.rewriteValuesMissing)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(rows) { $row in
                let number = (rows.wrappedValue.firstIndex { $0.id == row.id } ?? 0) + 1
                RewriteRowView(row: $row, section: section, side: side, number: number, focusedRow: $focusedRow) {
                    store.removeRewriteRow(row.id, section, side)
                }
                .id(FormSpot.rewriteRow(row.id))
            }
            Button {
                let row = store.addRewriteRow(section, side)
                // The new row's field exists only after this update.
                DispatchQueue.main.async { focusedRow = row }
                reveal(.rewriteRow(row))
            } label: {
                Label(section == .cookies ? Copy.addCookie : Copy.addHeader, systemImage: "plus")
                    .font(.callout)
            }
            .buttonStyle(HoverButtonStyle())
            if section == .cookies, side == .response, let warning = store.form.responseCookieWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(store.formErrors.of(field), id: \.self) { ErrorLine($0) }
        }
        .id(FormSpot.field(field))
    }
}

/// The request and response tabs. Each says how many settings it holds and
/// marks an error, so neither side's state hides behind the other.
struct RewriteTabs: View {
    @Bindable var store: PanelStore

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MessageSide.allCases, id: \.self) { side in
                tab(side)
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Copy.rewriteTabsLabel)
    }

    private func tab(_ side: MessageSide) -> some View {
        let chosen = store.form.rewriteTab == side
        let count = store.form.rewrite(side).count.total
        let wrong = store.formErrors.any(on: side)
        return Button { store.form.rewriteTab = side } label: {
            HStack(spacing: 5) {
                Text(Copy.rewriteTab(side))
                    .foregroundStyle(chosen ? .primary : .secondary)
                if count > 0 {
                    Text(verbatim: String(count))
                        .monospacedDigit()
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(chosen ? Color.white : Color.primary.opacity(0.7))
                        .padding(.horizontal, 5)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(chosen ? BrandColor.color : Color.primary.opacity(0.12), in: Capsule())
                }
                if wrong {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                }
            }
            .font(.callout.weight(.medium))
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .background(chosen ? Color.primary.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Copy.rewriteTab(side))
        .accessibilityValue(Copy.rewriteTabValue(count: count, hasErrors: wrong))
        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
    }
}

/// One header or cookie: its name, what to do with it, and the value the
/// set action sends. Removing a name has no value, so the field goes.
struct RewriteRowView: View {
    @Binding var row: RewriteRow
    let section: RewriteSection
    let side: MessageSide
    /// The row's place in its section, from 1: what VoiceOver tells rows apart by.
    let number: Int
    var focusedRow: FocusState<UUID?>.Binding
    let delete: () -> Void

    private var valuePlaceholder: String {
        if row.valueMissing { return Copy.rewriteValueMissing }
        return section == .cookies && side == .response ? Copy.responseCookieValuePlaceholder : Copy.headerValuePlaceholder
    }

    var body: some View {
        HStack(spacing: 6) {
            TextField(Copy.headerNamePlaceholder, text: $row.name)
                .panelField(label: Copy.rewriteNameLabel(section, side, row: number))
                .frame(width: 104)
                .focused(focusedRow, equals: row.id)
            ActionMenu(row: $row, section: section, label: Copy.rewriteActionLabel(section, side, row: number))
            if row.action == .set {
                TextField(valuePlaceholder, text: $row.value)
                    .panelField(label: Copy.rewriteValueLabel(section, side, row: number))
                    .font(.system(.callout, design: section == .cookies ? .monospaced : .default))
            } else {
                Spacer(minLength: 0)
            }
            Button(action: delete) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(HoverButtonStyle(inset: 3))
            .accessibilityLabel(Copy.rewriteDeleteRow(section, side, row: number, name: row.trimmedName))
        }
    }
}

/// Set or remove, as a small menu the size of the methods menu.
private struct ActionMenu: View {
    @Binding var row: RewriteRow
    let section: RewriteSection
    let label: String

    var body: some View {
        Menu {
            ForEach(RewriteAction.allCases, id: \.self) { action in
                Button {
                    row.action = action
                } label: {
                    if row.action == action {
                        Label(Copy.rewriteAction(action, section), systemImage: "checkmark")
                    } else {
                        Text(Copy.rewriteAction(action, section))
                    }
                }
            }
        } label: {
            Text(Copy.rewriteAction(row.action, section))
                .font(.system(size: 11, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .padding(.horizontal, 7)
        .frame(height: SegmentLook.height)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: SegmentLook.cornerRadius, style: .continuous))
        .accessibilityLabel(label)
        .accessibilityValue(Copy.rewriteAction(row.action, section))
    }
}

/// Keep the body or replace it with the text typed, whole.
struct BodySection: View {
    @Bindable var store: PanelStore
    let side: MessageSide

    private var body_: Binding<RewriteBody> {
        side == .request ? $store.form.request.body : $store.form.response.body
    }

    var body: some View {
        let field = FormField.rewrite(.body, side)
        let current = body_.wrappedValue
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(Copy.rewriteSection(.body))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                SegmentedSwitch(label: Copy.bodyChoiceLabel(side), options: [(false, Copy.bodyKeep), (true, Copy.bodyReplace)],
                                selection: body_.replaces)
            }
            if current.replaces {
                BodyTextView(text: body_.text, label: Copy.bodyTextLabel(side), editing: $store.editingBody)
                    .frame(height: 80)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                    }
                HStack(alignment: .firstTextBaseline) {
                    if current.textMissing && current.text.isEmpty {
                        Text(Copy.rewriteBodyMissing)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Text(Copy.bodySizeOfLimit(current.bytes))
                        .monospacedDigit()
                        .foregroundStyle(current.bytes > RuleBook.forcedBodyLimit ? AnyShapeStyle(.red) : AnyShapeStyle(.tertiary))
                }
                .font(.caption)
            }
            ForEach(store.formErrors.of(field), id: \.self) { ErrorLine($0) }
        }
    }
}

/// A plain-text area for a body. JSON is typed here, so every automatic
/// change macOS makes to text is off: quotes, dashes, replacements,
/// corrections. Return types a line break; Tab moves on, Option-Tab types a tab.
struct BodyTextView: NSViewRepresentable {
    @Binding var text: String
    let label: String
    /// True while the area has the keys: the save button gives up Return then.
    @Binding var editing: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = BodyNSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 96))
        view.coordinator = context.coordinator
        view.delegate = context.coordinator
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.textColor = .labelColor
        view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .regular)
        view.textContainerInset = NSSize(width: 3, height: 5)
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.smartInsertDeleteEnabled = false
        view.string = text
        view.setAccessibilityLabel(label)
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? NSTextView else { return }
        // Only a change from outside: setting the same text again would move the caret.
        if view.string != text { view.string = text }
        view.setAccessibilityLabel(label)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: BodyTextView

        init(_ parent: BodyTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertTab(_:)):
                textView.window?.selectNextKeyView(nil)
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                textView.window?.selectPreviousKeyView(nil)
                return true
            default:
                return false
            }
        }

        func focusChanged(_ focused: Bool) {
            if parent.editing != focused { parent.editing = focused }
        }
    }
}

/// Reports when it gains and loses the keys, which NSTextViewDelegate does not.
final class BodyNSTextView: NSTextView {
    weak var coordinator: BodyTextView.Coordinator?

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { coordinator?.focusChanged(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { coordinator?.focusChanged(false) }
        return resigned
    }
}

/// The form's way to the editor's own screen, with what the editor changes.
struct RewriteRowLink: View {
    @Bindable var store: PanelStore

    var body: some View {
        let summary = store.form.rewriteSummary
        let wrong = store.formErrors.any(on: .request) || store.formErrors.any(on: .response)
        let lacking = store.form.request.lacksValues || store.form.request.lacksBody
        Button { store.openRewrites() } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Copy.rewriteTitle)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if wrong {
                        Text(Copy.rewriteHasErrors)
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else if lacking {
                        Text(Copy.rewriteValuesMissing)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 4)
                if wrong {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .accessibilityHidden(true)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Copy.rewriteTitle)
        .accessibilityValue(wrong ? summary + ", " + Copy.rewriteHasErrors : lacking ? summary + ", " + Copy.rewriteValuesMissing : summary)
        .accessibilityHint(Copy.rewriteRowHint)
        .accessibilityAddTraits(.isButton)
    }
}

/// The editor on a screen of its own, over the add or edit screen.
struct RewriteScreen: View {
    @Bindable var store: PanelStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScreenFrame {
            SubscreenHeader(title: Copy.rewriteTitle) { store.back() }
        } middle: {
            ScrollViewReader { proxy in
                let reveal = FormReveal(proxy: proxy, reduceMotion: reduceMotion)
                RewriteEditor(store: store, reveal: reveal)
                    .onChange(of: errorSpots) { old, new in
                        if let spot = new.first(where: { !old.contains($0) }) { reveal(spot) }
                    }
                    .onAppear {
                        // Opened by a refused save: the first error is in view.
                        if let spot = errorSpots.first { reveal(spot) }
                    }
            }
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

    private var errorSpots: [FormSpot] {
        RewriteSection.allCases.map { FormField.rewrite($0, store.form.rewriteTab) }
            .filter { !store.formErrors.of($0).isEmpty }
            .map(FormSpot.field)
    }
}
