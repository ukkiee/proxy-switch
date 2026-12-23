import Foundation
import ProxySwitchCore

/// The main screen's group menu. Empty when no rule is in a group, and then
/// the panel shows no menu at all.
public struct GroupMenuItem: Identifiable, Equatable, Sendable {
    public enum Choice: Equatable, Sendable {
        /// `Controller.groupOn`: this group's rules on, the rest as they are.
        case on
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

/// An item of the form's group menu.
public struct FormGroupChoice: Identifiable, Equatable, Sendable {
    public var id: String { name }
    /// What choosing it puts in the field; empty is no group.
    public let name: String
    public let title: String
    /// The group the form has now: the item shows a check.
    public let checked: Bool
}

public enum GroupMenu {
    /// The form's group menu, a line between the lists: out of any group, then
    /// the `saved` ones. Apart, since a group may have any name, the first item's too.
    public static func formChoices(saved: [String], typed: String) -> [[FormGroupChoice]] {
        let chosen = RuleGroups.normalizedName(typed)
        return [[FormGroupChoice(name: "", title: Copy.groupLeave, checked: chosen.isEmpty)],
                saved.map { FormGroupChoice(name: $0, title: $0, checked: $0 == chosen) }]
    }

    public static func items(_ rules: [Rule]) -> [GroupMenuItem] {
        RuleGroups.groups(rules).map { group in
            GroupMenuItem(group: group, title: Copy.groupMenuItem(group), checked: group.state == .on,
                          choice: group.state == .on ? .off : .on)
        }
    }
}
