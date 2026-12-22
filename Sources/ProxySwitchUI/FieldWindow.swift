import AppKit
import SwiftUI

/// Tells the store which window the panel's fields are in, so it can reach
/// the field that has the keys (`PanelStore.finishComposing`). Draws nothing.
struct FieldWindow: NSViewRepresentable {
    let store: PanelStore

    func makeNSView(context: Context) -> NSView { Reader(store) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Reader: NSView {
        private weak var store: PanelStore?

        init(_ store: PanelStore) {
            self.store = store
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not from a nib") }

        override func viewDidMoveToWindow() {
            if let window { store?.fieldWindow = window }
        }

        // Clicks are the panel's.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension NSTextView {
    /// Takes what an input method is still composing as typed, tells the
    /// field's owner, and has the input method start over.
    func finishComposing() {
        guard hasMarkedText() else { return }
        unmarkText()
        inputContext?.discardMarkedText()
        didChangeText()
    }
}
