import Foundation
import ProxySwitchCore

/// The main screen's group menu. Empty when no rule is in a group, and then
/// the panel shows no menu at all.
public struct GroupMenuItem: Identifiable, Equatable, Sendable {
    public enum Choice: Equatable, Sendable {
        /// `Controller.useGroup`: this group on, the others off.
        case use
        /// `Controller.groupOff`: an active group chosen again turns off,
        /// as a checked menu item unchecks.
        case off
    }

    public var id: String { group.name }
    public let group: RuleGroups.Group
    public let title: String
    /// Every rule in the group is on: the item shows a check.
    public let checked: Bool
    public let choice: Choice
}

public enum GroupMenu {
    public static func items(_ rules: [Rule]) -> [GroupMenuItem] {
        RuleGroups.groups(rules).map { group in
            GroupMenuItem(group: group, title: Copy.groupMenuItem(group), checked: group.state == .on,
                          choice: group.state == .on ? .off : .use)
        }
    }
}
