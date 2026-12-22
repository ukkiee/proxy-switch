import AppKit
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import SwiftUI

/// The panel's screens in a window that is never shown, for what only AppKit
/// decides: who has the keys and text still being composed.
@MainActor
final class EditorWindow {
    let store: PanelStore
    let actions = CountedActions()
    private let window: KeyWindow
    private let hosting: NSHostingView<PanelRootView>

    init(rules: [Rule] = []) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        store = PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: rules), certificate: nil), surface: .standIn)
        store.actions = actions
        let frame = NSRect(x: 0, y: 0, width: PanelLook.width, height: PanelLook.maxHeight)
        window = KeyWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        hosting = NSHostingView(rootView: PanelRootView(store: store, reduceMotion: true, animatesHeight: { false }))
        hosting.sizingOptions = []
        hosting.frame = frame
        window.contentView = hosting
    }

    /// Lets SwiftUI and the main queue catch up with what the store says.
    func settle() async {
        for _ in 0..<12 {
            hosting.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(30))
        }
        hosting.layoutSubtreeIfNeeded()
    }

    func layout() { hosting.layoutSubtreeIfNeeded() }

    private func all<View: NSView>(_ kind: View.Type, in view: NSView? = nil) -> [View] {
        let view = view ?? hosting
        return (view as? View).map { [$0] } ?? [] + view.subviews.flatMap { all(kind, in: $0) }
    }

    /// The body area on the shown screen: the one text view that is no field's editor.
    var body: NSTextView? { bodies.first }
    /// More than one only while a leaving screen fades out.
    var bodies: [NSTextView] { all(NSTextView.self).filter { !$0.isFieldEditor } }
    /// The one-line fields, top to bottom.
    var fields: [NSTextField] {
        all(NSTextField.self).filter(\.isEditable).sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }
    func field(holding text: String) -> NSTextField? { fields.first { $0.stringValue == text } }

    /// The accessibility names of the buttons on screen.
    var buttonNames: Set<String> {
        // SwiftUI builds its accessibility tree only once a client has asked
        // the app for it, as VoiceOver does with this attribute.
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        hosting.layoutSubtreeIfNeeded()
        // SwiftUI's elements answer the accessibility methods without
        // declaring NSAccessibilityProtocol, so they are read by key.
        func names(_ element: NSObject) -> [String] {
            let role = element.value(forKey: "accessibilityRole") as? String
            let own = role == NSAccessibility.Role.button.rawValue ? element.value(forKey: "accessibilityLabel") as? String : nil
            let children = element.value(forKey: "accessibilityChildren") as? [NSObject] ?? []
            return (own.map { [$0] } ?? []) + children.flatMap(names)
        }
        return Set(names(hosting))
    }

    @discardableResult
    func focus(_ view: NSView?) -> Bool { window.makeFirstResponder(view) }
    var firstResponder: NSResponder? { window.firstResponder }

    /// Return as the window hands it out before the first responder sees it:
    /// true when the default button took it.
    @discardableResult
    func pressReturn() -> Bool {
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                   context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        return window.performKeyEquivalent(with: key)
    }
}

private final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

extension NSTextView {
    /// What an input method does while a syllable is not finished.
    func compose(_ text: String) {
        setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func moveToEnd() { setSelectedRange(NSRange(location: string.utf16.count, length: 0)) }
}

/// Counts saves; everything else the panel can ask for does nothing.
@MainActor
final class CountedActions: PanelActions {
    var saves = 0
    func saveForm() { saves += 1 }

    func setPower(_ on: Bool) {}
    func setRuleEnabled(_ id: String, _ enabled: Bool) {}
    func useGroup(_ name: String) {}
    func turnGroupOff(_ name: String) {}
    func moveRule(_ id: String, toPosition position: Int) {}
    func suggestPorts() {}
    func deleteRule(_ id: String) {}
    func refreshLog() {}
    func followLog() async {}
    func clearLog() {}
    func setLaunchAtLogin(_ on: Bool) {}
    func setShowRuleCount(_ on: Bool) {}
    func setLanguage(_ choice: LanguageChoice) {}
    func chooseImportFile() {}
    func confirmImport() {}
    func export(omitHeaderValues: Bool) {}
    func removeCertificate() {}
    func renewCertificate() {}
    func openOnboarding() {}
    func installCLI() {}
    func uninstallCLI() {}
    func copy(_ text: String) {}
    func quit() {}
    func setPhone(_ on: Bool) {}
    func newPhonePairing() {}
    func disconnectPhone(_ device: String) {}
    func refreshPhone() {}
    func openReleasePage() {}
    func installUpdate() {}
    func cancelUpdate() {}
    func skipNewVersion() {}
    func checkForUpdateNow() {}
}
