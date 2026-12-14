import Foundation

/// The screens inside the one panel.
public enum PanelScreen: Hashable, Sendable {
    case main
    case add
    case edit(ruleID: String)
    case settings
    case importPreview
    case log
}

/// A stack of screens. Deeper screens slide in from the right.
public struct PanelNavigation: Equatable, Sendable {
    public private(set) var stack: [PanelScreen] = [.main]
    public private(set) var isForward = true

    public init() {}

    public var screen: PanelScreen { stack.last ?? .main }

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

    /// Straight to one screen with only the main screen under it.
    public mutating func reset(to screen: PanelScreen = .main) {
        isForward = screen != .main
        stack = screen == .main ? [.main] : [.main, screen]
    }
}
