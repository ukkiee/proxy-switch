import Foundation

/// The screens inside the one panel.
public enum PanelScreen: Hashable, Sendable {
    case main
    case add
    case edit(ruleID: String)
    /// Over the add or edit screen: its request and response editor. Going
    /// back keeps what was typed; the form below saves it.
    case rewrites
    case settings
    case importPreview
    case log
    /// Inside settings: the phone connection's switch, QR code and devices.
    case phone
}

/// A stack of screens. Deeper screens slide in from the right.
public struct PanelNavigation: Equatable, Sendable {
    public private(set) var stack: [PanelScreen] = [.main]
    public private(set) var isForward = true

    public init() {}

    public var screen: PanelScreen { stack.last ?? .main }

    /// The add or edit screen in the stack: the top one, or the one under
    /// the editor's own screen. nil when no rule form is open.
    public var formScreen: PanelScreen? {
        stack.last { screen in
            switch screen {
            case .add, .edit: true
            case .main, .rewrites, .settings, .importPreview, .log, .phone: false
            }
        }
    }

    public mutating func push(_ screen: PanelScreen) {
        guard screen != self.screen else { return }
        isForward = true
        stack.append(screen)
    }

    public mutating func pop() {
        guard stack.count > 1 else { return }
        isForward = false
        stack.removeLast()
    }

    /// The top screen gives way to `screen`, as a step forward: going back
    /// lands where the top one would have.
    public mutating func replaceTop(with screen: PanelScreen) {
        guard stack.count > 1 else { return push(screen) }
        isForward = true
        stack[stack.count - 1] = screen
    }

    /// The panel closed: a rule form stays, so the next opening carries on
    /// with what was typed; any other screen goes back to the main one.
    public mutating func panelClosed() {
        switch screen {
        case .add, .edit, .rewrites: break
        case .main, .settings, .importPreview, .log, .phone: reset()
        }
    }

    /// Straight to one screen with only the main screen under it.
    public mutating func reset(to screen: PanelScreen = .main) {
        isForward = screen != .main
        stack = screen == .main ? [.main] : [.main, screen]
    }
}
