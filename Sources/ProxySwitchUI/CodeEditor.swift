import AppKit
import ProxySwitchPresentation
import SwiftUI

/// Lets a button beside the editor change its text as typing does.
@MainActor
final class CodeEditorHandle {
    fileprivate weak var view: CodeTextView?

    /// The text on screen, what was being composed taken as typed.
    func finishedText() -> String? {
        view?.finishComposing()
        return view?.contents
    }

    /// Puts `text` in place of everything; undo brings the old text back.
    /// The keys go to the text, where the undo command looks for that step.
    func replaceText(with text: String) {
        guard let view else { return }
        view.finishComposing()
        view.window?.makeFirstResponder(view)
        guard !view.string.sameBytes(as: text) else { return }
        view.replace(NSRange(location: 0, length: view.string.utf16.count), with: text, selecting: NSRange(location: 0, length: 0))
    }
}

/// A body's text with line numbers and colours. JSON is typed here, so every
/// automatic change macOS makes to text is off: quotes, dashes, replacements,
/// corrections. What helps instead is `CodeText`'s: closing halves, tags and
/// indentation. Tab moves on, Option-Tab types a tab.
///
/// `text` always holds what the area shows, a syllable an input method has
/// not finished included. A text that lagged behind would be set back over the
/// syllable at the next redraw, and lost when the area goes.
struct CodeEditor: NSViewRepresentable {
    enum Height {
        /// As tall as the text, between these; past the second it scrolls inside.
        case fitting(ClosedRange<CGFloat>)
        /// All the room there is.
        case filling
    }

    @Binding var text: String
    /// What a step of undo or redo sets back with the text, to the value it had
    /// then; nil, or nil inside, when there is nothing.
    var alongside: Binding<String?>?
    /// `text` again, told apart by its bytes: SwiftUI leaves the update out
    /// while every property equals its last, and a String does by "==".
    let contents: ByteText
    let syntax: BodyFormat
    /// The syntax follows the text, so it can change with the key just typed.
    let isAutomatic: Bool
    /// The line, from 1, to mark as unreadable.
    var problemLine: Int?
    let height: Height
    let label: String
    let handle: CodeEditorHandle
    /// The area got (true) or lost the keys, or is gone: the save button
    /// gives up Return while it has them.
    let keysChanged: @MainActor (ObjectIdentifier, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = CodeScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScrollElasticity = .none
        let view = CodeTextView.make(storage: context.coordinator.storage)
        view.coordinator = context.coordinator
        view.delegate = context.coordinator
        view.layoutManager?.delegate = context.coordinator
        view.string = text
        view.read(syntax, isAutomatic: isAutomatic)
        view.problemLine = problemLine
        view.setAccessibilityLabel(label)
        scroll.documentView = view
        handle.view = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? CodeTextView else { return }
        handle.view = view
        // Only a change from outside: setting the same text again would move
        // the caret. By bytes: "==" takes a composed and a decomposed syllable as one.
        if !view.contents.sameBytes(as: contents.wrappedValue) { context.coordinator.show(contents.wrappedValue, in: view) }
        if view.code.syntax != syntax || view.isAutomatic != isAutomatic { view.read(syntax, isAutomatic: isAutomatic) }
        view.problemLine = problemLine
        view.setAccessibilityLabel(label)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard case .fitting(let heights) = height, let width = proposal.width, width.isFinite, width > 0,
              let view = scroll.documentView as? CodeTextView else { return nil }
        return CGSize(width: width, height: view.fittingHeight(width: width, in: heights))
    }

    /// The window drops a removed view's keys without telling it.
    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.leave()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, @MainActor NSLayoutManagerDelegate, @MainActor NSTextStorageDelegate {
        var parent: CodeEditor
        /// A text view does not keep its storage alive.
        let storage = NSTextStorage()
        /// The editor's own: the window's would hold undo steps of an area
        /// that is gone, and of one-line fields, among this text's.
        private let undo = UndoManager()
        /// Set while the text comes from outside, and once the area is gone:
        /// what the view says then is not something typed.
        private var silent = false
        /// `parent.alongside` before the step being undone or redone, and after it.
        private var steppingFrom: String?
        private var steppingTo: String?

        init(_ parent: CodeEditor) {
            self.parent = parent
            super.init()
            storage.delegate = self
            for (name, action) in [
                (Notification.Name.NSUndoManagerDidOpenUndoGroup, #selector(stepBegins)),
                (.NSUndoManagerWillUndoChange, #selector(willStep)), (.NSUndoManagerWillRedoChange, #selector(willStep)),
                (.NSUndoManagerDidUndoChange, #selector(didStep)), (.NSUndoManagerDidRedoChange, #selector(didStep)),
            ] { NotificationCenter.default.addObserver(self, selector: action, name: name, object: undo) }
        }

        /// AppKit opens a group with the first change of a step, before the text
        /// has it, and adds the keys that go with that one to the same group.
        @objc private func stepBegins() {
            guard undo.groupingLevel == 1, !undo.isUndoing, !undo.isRedoing, let now = parent.alongside?.wrappedValue else { return }
            setBack(now)
        }

        private func setBack(_ value: String) {
            undo.registerUndo(withTarget: self) { coordinator in
                coordinator.steppingTo = value
                if let from = coordinator.steppingFrom { coordinator.setBack(from) }
            }
        }

        @objc private func willStep() { steppingFrom = parent.alongside?.wrappedValue }

        /// Only now: the text put back is reported as typed text is, which can change it.
        @objc private func didStep() {
            if let steppingTo, !silent { parent.alongside?.wrappedValue = steppingTo }
            (steppingFrom, steppingTo) = (nil, nil)
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? CodeTextView else { return }
            typed(in: view)
        }

        /// Every change passes here, undo and composing included.
        func textStorage(_ storage: NSTextStorage, willProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength change: Int) {
            guard mask.contains(.editedCharacters) else { return }
            let view = storage.layoutManagers.first?.firstTextView as? CodeTextView
            view?.added.textChanged(range.location..<(range.location + range.length - change), to: range.length)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? CodeTextView, let selected = Range(view.selectedRange()) else { return }
            view.added.selectionChanged(to: selected)
        }

        func typed(in view: CodeTextView) {
            view.readAgain()
            let text = view.contents
            guard !silent, !parent.text.sameBytes(as: text) else { return }
            parent.text = text
        }

        func show(_ text: String, in view: CodeTextView) {
            silent = true
            defer { silent = false }
            view.finishComposing()
            view.string = text
            // The steps are about the text that was there.
            undo.removeAllActions()
            view.readAgain()
        }

        func leave() {
            silent = true
            keys(false)
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                (textView as? CodeTextView)?.breakLine()
                return true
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

        /// The colours, given as the text is drawn. They are never put in the
        /// text, so typing, composing, undo and the caret know nothing of them.
        func layoutManager(_ manager: NSLayoutManager, shouldUseTemporaryAttributes attributes: [NSAttributedString.Key: Any] = [:],
                           forDrawingToScreen toScreen: Bool, atCharacterIndex index: Int,
                           effectiveRange: NSRangePointer?) -> [NSAttributedString.Key: Any]? {
            guard let view = manager.firstTextView as? CodeTextView else { return attributes }
            let (kind, run) = view.span(at: index)
            if let effectiveRange { effectiveRange.pointee = NSIntersectionRange(effectiveRange.pointee, run) }
            guard let kind, let color = SyntaxColors.colors[kind] else { return attributes }
            return attributes.merging([.foregroundColor: color]) { given, _ in given }
        }

        func keys(_ has: Bool) { parent.keysChanged(ObjectIdentifier(self), has) }
    }
}

/// Hands the wheel on while everything shows, so the form under the pointer scrolls.
private final class CodeScrollView: NSScrollView {
    /// Over the text, whatever the system prefers. AppKit sets this on every
    /// open scroll view when that changes, as when a mouse comes or goes. A
    /// scroller with room of its own takes it from the text as the text grows
    /// past the area. The text is then laid out anew at the other width, and
    /// for a moment is short enough for the scroller to hide: with layout that
    /// is not contiguous, NSLayoutManager goes round so without end.
    override var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set { super.scrollerStyle = .overlay }
    }

    override func scrollWheel(with event: NSEvent) {
        if let documentView, documentView.frame.height <= contentView.bounds.height + 0.5 {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// The text view: draws the line numbers beside the text, and reports the
/// keys and what is being composed, which NSTextViewDelegate does not.
final class CodeTextView: NSTextView {
    fileprivate weak var coordinator: CodeEditor.Coordinator?
    /// The text as last read, in Swift's own storage: `string` is AppKit's,
    /// and each walk over its bytes costs milliseconds in a long body.
    private(set) var contents = ""
    fileprivate private(set) var code = CodeText("", .text)
    fileprivate private(set) var isAutomatic = false
    fileprivate var added = AddedPairs()
    private var gutter: CGFloat = 0

    private static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    private static let problemFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold)
    private static let digitWidth = ("0" as NSString).size(withAttributes: [.font: problemFont]).width
    /// The warning sign's room, left of the numbers.
    private static let signWidth: CGFloat = 12
    private static let gutterGap: CGFloat = 5
    private static let rightInset: CGFloat = 3
    private static let topInset: CGFloat = 5

    var problemLine: Int? {
        didSet { if problemLine != oldValue { needsDisplay = true } }
    }

    static func make(storage: NSTextStorage) -> CodeTextView {
        // TextKit 1: its layout manager asks for colours while drawing.
        let manager = NSLayoutManager()
        manager.allowsNonContiguousLayout = true
        storage.addLayoutManager(manager)
        let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        manager.addTextContainer(container)
        let view = CodeTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 80), textContainer: container)
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.textColor = .labelColor
        view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .regular)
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
        view.setGutter()
        return view
    }

    // MARK: The text as read

    /// Finds the lines and colours of the text as it stands.
    fileprivate func read(_ syntax: BodyFormat, isAutomatic: Bool) {
        contents = string
        contents.makeContiguousUTF8()
        let read = CodeText(contents, syntax, isAutomatic: isAutomatic)
        // What was put in for one format is only text in the next.
        if read.syntax != code.syntax || isAutomatic != self.isAutomatic { added = AddedPairs() }
        code = read
        self.isAutomatic = isAutomatic
        setGutter()
        // An edit can recolour what follows it, a quote opened for one, and
        // renumber every line below. Only what shows is drawn again.
        setNeedsDisplay(visibleRect)
    }

    fileprivate func readAgain() { read(code.syntax, isAutomatic: isAutomatic) }

    /// The colour at `index` and how far it reaches.
    fileprivate func span(at index: Int) -> (SyntaxSpan.Kind?, NSRange) {
        let spans = code.spans
        var (low, high) = (0, spans.count)
        while low < high {
            let middle = (low + high) / 2
            if spans[middle].range.upperBound <= index { low = middle + 1 } else { high = middle }
        }
        if low < spans.count, spans[low].range.contains(index) {
            return (spans[low].kind, NSRange(spans[low].range))
        }
        let start = low > 0 ? spans[low - 1].range.upperBound : 0
        let end = low < spans.count ? spans[low].range.lowerBound : max(code.units.count, index + 1)
        return (nil, NSRange(start..<end))
    }

    // MARK: Layout

    private func setGutter() {
        let digits = max(2, String(code.lines.count).count)
        let width = (Self.signWidth + CGFloat(digits) * Self.digitWidth + Self.gutterGap).rounded(.up)
        guard width != gutter else { return }
        gutter = width
        // The inset counts on both sides; `textContainerOrigin` moves all of it left of the text.
        textContainerInset = NSSize(width: (gutter + Self.rightInset) / 2, height: Self.topInset)
        invalidateTextContainerOrigin()
    }

    override var textContainerOrigin: NSPoint { NSPoint(x: gutter, y: Self.topInset) }

    /// The height that shows the text at `width`, within `heights`. Lays out
    /// no further than the tallest, so a long text costs no more.
    func fittingHeight(width: CGFloat, in heights: ClosedRange<CGFloat>) -> CGFloat {
        guard let layoutManager, let textContainer else { return heights.lowerBound }
        if abs(frame.width - width) > 0.5 { setFrameSize(NSSize(width: width, height: frame.height)) }
        layoutManager.ensureLayout(forBoundingRect: NSRect(x: 0, y: 0, width: width, height: heights.upperBound), in: textContainer)
        let used = layoutManager.usedRect(for: textContainer).maxY + 2 * Self.topInset
        return min(max(used.rounded(.up), heights.lowerBound), heights.upperBound)
    }

    // MARK: Line numbers

    override func draw(_ dirtyRect: NSRect) {
        // First: the text view leaves its drawing clipped to the text's own column.
        drawNumbers()
        super.draw(dirtyRect)
    }

    private func drawNumbers() {
        guard let layoutManager, let textContainer else { return }
        let origin = textContainerOrigin
        let shown = visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRect: shown, in: textContainer)
        let lines = code.lines
        let first = TextLines.line(at: layoutManager.characterIndexForGlyph(at: glyphs.location), starts: lines)
        for line in first..<lines.count {
            // The last line has no glyph of its own when it is empty.
            let fragment = lines[line] < code.units.count
                ? layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: lines[line]), effectiveRange: nil)
                : layoutManager.extraLineFragmentRect
            if fragment.minY > shown.maxY { break }
            drawNumber(line + 1, beside: fragment.offsetBy(dx: 0, dy: origin.y))
        }
    }

    private func drawNumber(_ number: Int, beside fragment: NSRect) {
        let isProblem = number == problemLine
        let color = isProblem ? SyntaxColors.problemLineColor : SyntaxColors.lineNumberColor
        let text = NSAttributedString(string: String(number), attributes: [.font: isProblem ? Self.problemFont : Self.numberFont, .foregroundColor: color])
        let size = text.size()
        // An empty text has no line fragment yet; a line's height stands in.
        let height = fragment.height > 0 ? fragment.height : font.map { layoutManager?.defaultLineHeight(for: $0) ?? size.height } ?? size.height
        let top = fragment.height > 0 ? fragment.minY : Self.topInset
        text.draw(at: NSPoint(x: gutter - Self.gutterGap - size.width, y: top + (height - size.height) / 2))
        guard isProblem, let sign = Self.sign else { return }
        let side = sign.size
        let box = NSRect(x: 2, y: top + (height - side.height) / 2, width: side.width, height: side.height)
        sign.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// A shape beside the number, so the line does not stand out by colour alone.
    private static let sign = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 8, weight: .bold).applying(.init(paletteColors: [.textBackgroundColor, SyntaxColors.problemLineColor])))

    // MARK: Typing

    /// Puts `text` in place of `range` as one step to undo, apart from what is
    /// typed around it. Undone or redone, it brings back what was selected too.
    fileprivate func replace(_ range: NSRange, with text: String, selecting selection: NSRange) {
        breakUndoCoalescing()
        // On either side of the edit, as a step runs backwards: each is the last to run in its direction.
        selectAgain(selectedRange(), whenUndone: true)
        super.insertText(text, replacementRange: range)
        selectAgain(selection, whenUndone: false)
        breakUndoCoalescing()
        setSelectedRange(selection)
        scrollRangeToVisible(selection)
    }

    /// AppKit leaves what an undone or redone step put back selected, for the next key to replace.
    private func selectAgain(_ selection: NSRange, whenUndone: Bool) {
        undoManager?.registerUndo(withTarget: self) { view in
            view.selectAgain(selection, whenUndone: whenUndone)
            guard let undo = view.undoManager, whenUndone ? undo.isUndoing : undo.isRedoing,
                  selection.upperBound <= view.textStorage?.length ?? 0 else { return }
            view.setSelectedRange(selection)
            view.scrollRangeToVisible(selection)
        }
    }

    private func apply(_ edit: TypingEdit) {
        let known = added.after(edit)
        if edit.range.isEmpty, edit.text.isEmpty {
            setSelectedRange(NSRange(edit.selection))
        } else {
            replace(NSRange(edit.range), with: edit.text, selecting: NSRange(edit.selection))
        }
        // Last: AppKit reports the edit as one stretch, and a first bracket can change the format.
        added = known
    }

    /// The one stretch chosen; nil while an input method is composing.
    private var helpedSelection: Range<Int>? {
        guard !hasMarkedText(), selectedRanges.count == 1, isReadUpToDate else { return nil }
        return Range(selectedRange())
    }

    /// `code` is the text there is now, so its offsets hold.
    private var isReadUpToDate: Bool { textStorage?.length == code.units.count }

    /// Keys and input methods type through here; pasted and dropped text does
    /// not. One character over the selection is a key's, unless it finishes
    /// what was being composed.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        let units = Array(((string as? NSAttributedString)?.string ?? string as? String ?? "").utf16.prefix(2))
        if units.count == 1, replacementRange.location == NSNotFound || replacementRange == selectedRange(),
           let selection = helpedSelection, let edit = code.typing(units[0], over: selection, added) {
            apply(edit)
        } else {
            super.insertText(string, replacementRange: replacementRange)
        }
    }

    override func deleteBackward(_ sender: Any?) {
        if let selection = helpedSelection, let edit = code.deletingBackward(over: selection, added) {
            apply(edit)
        } else {
            super.deleteBackward(sender)
        }
    }

    fileprivate func breakLine() {
        let isComposing = hasMarkedText()
        finishComposing()
        if !isReadUpToDate { readAgain() }
        guard let selection = Range(selectedRange()) else { return }
        apply(code.breakingLine(over: selection, isPlain: isComposing))
    }

    /// Command-] and Command-[, for the lines chosen.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let shifts: [String: CodeText.LineShift] = ["]": .inward, "[": .outward]
        guard window?.firstResponder === self, event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              let shift = event.charactersIgnoringModifiers.flatMap({ shifts[$0] }), let selection = helpedSelection else {
            return super.performKeyEquivalent(with: event)
        }
        if let edit = code.shiftingLines(over: selection, shift) { apply(edit) }
        return true
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { coordinator?.keys(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            finishComposing()
            coordinator?.keys(false)
        }
        return resigned
    }

    override func setMarkedText(_ text: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(text, selectedRange: selectedRange, replacementRange: replacementRange)
        coordinator?.typed(in: self)
    }
}
