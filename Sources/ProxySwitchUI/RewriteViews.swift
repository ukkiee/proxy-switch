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
        VStack(alignment: .leading, spacing: 10) {
            RewriteTabs(store: store)
                .id(FormSpot.rewriteTabs)
            switch side {
            case .request:
                if let note = store.form.unusedRequestNote { EditorNote(note) }
            case .response:
                AnswerFields(store: store)
            }
            rowsSection(.headers)
            rowsSection(.cookies)
            // A body area of its own per side, as with the rows below.
            BodySection(store: store, side: side, reveal: reveal)
                .id(FormField.rewrite(.body, side))
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(boxed ? 10 : 0)
        .background(boxed ? Color.primary.opacity(0.04) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func rows(_ section: RewriteSection) -> Binding<[RewriteRow]> {
        switch (section, side) {
        case (.cookies, .request): $store.form.request.cookies
        case (.cookies, .response): $store.form.response.cookies
        case (_, .request): $store.form.request.headers
        case (_, .response): $store.form.response.headers
        }
    }

    /// The row by its id. The field of a deleted row still reads and writes
    /// once as it goes: by its place it would reach past the end and crash.
    private func binding(_ row: RewriteRow, in rows: Binding<[RewriteRow]>) -> Binding<RewriteRow> {
        Binding { rows.wrappedValue.first { $0.id == row.id } ?? row } set: { new in
            if let index = rows.wrappedValue.firstIndex(where: { $0.id == row.id }) { rows.wrappedValue[index] = new }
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
            ForEach(rows.wrappedValue) { row in
                let number = (rows.wrappedValue.firstIndex { $0.id == row.id } ?? 0) + 1
                RewriteRowView(row: binding(row, in: rows), section: section, side: side, number: number, focusedRow: $focusedRow) {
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
            ErrorLines(field, store.formErrors.of(field))
        }
        // One side's fields never turn into the other's: each keeps its own keys and text.
        .id(field)
    }
}

/// The top of the response tab: who answers, the direct answer's status and
/// the delay, with what a direct answer leaves unused.
private struct AnswerFields: View {
    @Bindable var store: PanelStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // The delay shares the mode's row: it holds either way, and a row
            // of its own would push the add screen to the panel's full height.
            HStack {
                label(Copy.answerModeLabel)
                SegmentedSwitch(label: Copy.answerModeLabel, options: [(false, Copy.answerModeServer), (true, Copy.answerModeDirect)],
                                selection: Binding { store.form.answersDirectly } set: { store.setAnswersDirectly($0) })
                Spacer()
                label(Copy.delayLabel)
                TextField(Copy.delayPlaceholder, text: $store.form.delayText)
                    .compactPanelField(label: Copy.delayLabel)
                    .monospacedDigit()
                    .frame(width: 64)
                Text(verbatim: Copy.delayUnit)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            ErrorLines(.delay, store.formErrors.of(.delay))
            if store.form.answersDirectly {
                EditorNote(Copy.answerModeDirectExplained)
                HStack {
                    label(Copy.statusLabel)
                    Spacer()
                    TextField("", text: $store.form.statusText)
                        .compactPanelField(label: Copy.statusLabel)
                        .monospacedDigit()
                        .frame(width: 64)
                        // Digits only. Put back once the field has reported
                        // them, so what it shows follows.
                        .onChange(of: store.form.statusText) { _, typed in
                            let digits = typed.filter { $0.isASCII && $0.isNumber }
                            if digits != typed { store.form.statusText = digits }
                        }
                }
                ErrorLines(.status, store.formErrors.of(.status))
            }
            if let note = store.form.unusedDropsNote { EditorNote(note) }
            if let note = store.form.directNeedsCORSNote { EditorNote(note) }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
    }
}

/// A line in the editor about what the choices above do.
private struct EditorNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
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
        let count = store.form.count(side).total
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
            // One field for both widths: another view would lose the keys and
            // what is being composed when the action changes.
            TextField(Copy.headerNamePlaceholder, text: $row.name)
                .panelField(label: Copy.rewriteNameLabel(section, side, row: number))
                .nameColumn(row.name, besideValue: row.action == .set)
                .focused(focusedRow, equals: row.id)
            ActionMenu(row: $row, section: section, label: Copy.rewriteActionLabel(section, side, row: number))
            if row.action == .set {
                TextField(valuePlaceholder, text: $row.value)
                    .panelField(label: Copy.rewriteValueLabel(section, side, row: number))
                    .font(.system(.callout, design: section == .cookies ? .monospaced : .default))
            }
            Button(action: delete) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(HoverButtonStyle(inset: 3))
            .accessibilityLabel(Copy.rewriteDeleteRow(section, side, row: number, name: row.trimmedName))
        }
    }
}

extension View {
    /// A row's name field: a column beside a value, else all the room there
    /// is. A name the column cuts is shown whole under the pointer.
    func nameColumn(_ name: String, besideValue: Bool) -> some View {
        frame(minWidth: NameColumn.width, maxWidth: besideValue ? NameColumn.width : .infinity)
            .help(besideValue && NameColumn.cuts(name) ? name : "")
    }
}

enum NameColumn {
    static let width: CGFloat = 104
    /// The field's own padding, on both sides.
    private static let padding: CGFloat = 16

    @MainActor static func cuts(_ name: String) -> Bool {
        (name as NSString).size(withAttributes: [.font: NSFont.preferredFont(forTextStyle: .callout)]).width > width - padding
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
                    // At once too: a refused save opens this screen.
                    .onChange(of: store.refusedSaves, initial: true) {
                        if let spot = errorSpots.first { reveal(spot, anchor: .center) }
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
        FormField.editorFields(store.form.rewriteTab)
            .filter { !store.formErrors.of($0).isEmpty }
            .map(FormSpot.error)
    }
}
