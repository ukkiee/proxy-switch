import AppKit
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import SwiftUI
import Testing

/// What a rule row says under the pointer, place by place. SwiftUI keeps no
/// tooltip on its views: it looks one up when the pointer rests, through the
/// object asked here, so the panel stays off screen and the pointer still.
@MainActor @Suite(.serialized) struct RuleRowTooltipTests {
    private struct Tip {
        let point: NSPoint
        let text: String?
        /// Where this text holds, as AppKit is told.
        let area: NSRect
    }

    /// The tooltips over the panel with `rule` alone in it, every 2 points.
    private func tips(_ rule: Rule) async throws -> [Tip] {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let store = PanelStore(situation: AppSituation(status: ControllerStatus(power: .on, rules: [rule]), certificate: .ready), surface: .standIn)
        let frame = NSRect(x: 0, y: 0, width: PanelLook.width, height: PanelLook.maxHeight)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: PanelRootView(store: store, reduceMotion: true, animatesHeight: { false }))
        host.sizingOptions = []
        host.frame = frame
        window.contentView = host
        for _ in 0..<12 {
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(30))
        }
        let keeper = try #require(host.perform(NSSelectorFromString("_dynamicToolTipManager"))?.takeUnretainedValue() as? NSObject)
        let selector = NSSelectorFromString("dynamicToolTipStringAtPoint:trackingRect:")
        try #require(keeper.responds(to: selector))
        typealias Ask = @convention(c) (NSObject, Selector, NSPoint, UnsafeMutablePointer<NSRect>) -> NSString?
        let ask = unsafeBitCast(keeper.method(for: selector), to: Ask.self)
        var tips: [Tip] = []
        for y in stride(from: frame.minY + 1, to: frame.maxY, by: 2) {
            for x in stride(from: frame.minX + 1, to: frame.maxX, by: 2) {
                let point = NSPoint(x: x, y: y)
                var area = NSRect.zero
                let text = ask(keeper, selector, point, &area) as String?
                tips.append(Tip(point: point, text: text, area: area))
            }
        }
        return tips
    }

    private static func rule(note: String? = nil) -> Rule {
        Rule(id: "r", note: note, source: .cli, match: .pattern("a.test", stripPath: false), target: .local(port: 3000), group: "demo")
    }

    /// `text` holds over a whole label: a capsule, so its ends are round.
    private func expectWholeLabel(_ tips: [Tip], _ text: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> NSRect {
        let area = try #require(tips.first { $0.text == text }, "\(text)", sourceLocation: sourceLocation).area
        let inside = tips.filter { area.insetBy(dx: area.height / 2, dy: 0.5).contains($0.point) }
        #expect(!inside.isEmpty && inside.allSatisfy { $0.text == text }, sourceLocation: sourceLocation)
        return area
    }

    @Test func everyPartOfARowSaysItsOwn() async throws {
        let tips = try await tips(Self.rule())
        _ = try expectWholeLabel(tips, Copy.groupBadgeTooltip("demo"))
        _ = try expectWholeLabel(tips, Copy.cliBadgeHelp)
        let dot = try #require(tips.first { $0.text == Copy.reachUnknown }).area
        #expect(tips.contains { $0.text == Copy.reachUnknown && hypot($0.point.x - dot.midX, $0.point.y - dot.midY) < 1.5 })
        let handle = try #require(tips.first { $0.text == Copy.dragToReorder }).area
        #expect(tips.filter { handle.contains($0.point) }.allSatisfy { $0.text == Copy.dragToReorder })
    }

    @Test func aNoteThatFitsHasNoTooltip() async throws {
        let tips = try await tips(Self.rule(note: "short"))
        #expect(!tips.contains { $0.text == "short" })
        _ = try expectWholeLabel(tips, Copy.groupBadgeTooltip("demo"))
    }

    /// The label is its word alone here, and the note is under the pointer wherever nothing else is.
    @Test func aCutNoteIsWholeEverywhereButOnTheParts() async throws {
        let note = String(repeating: "결제 실패 화면 확인 ", count: 6).trimmingCharacters(in: .whitespaces)
        let tips = try await tips(Self.rule(note: note))
        let label = try expectWholeLabel(tips, Copy.groupBadgeTooltip("demo"))
        // "그룹" or "Group" alone; with the name beside it the label is wider than this.
        #expect(label.width < 40)
        let handle = try #require(tips.first { $0.text == Copy.dragToReorder }).area
        let row = tips.filter { $0.point.x > handle.maxX && $0.point.x < PanelLook.width - PanelLook.horizontalPadding && $0.point.y > handle.minY + 1 && $0.point.y < handle.maxY - 1 }
        let parts = [Copy.groupBadgeTooltip("demo"), Copy.cliBadgeHelp, Copy.reachUnknown]
        let others = row.filter { !parts.contains($0.text ?? "") }
        #expect(others.count > row.count * 9 / 10)
        let silent = others.filter { $0.text != note }
        #expect(silent.isEmpty, "\(silent.count) of \(row.count), first at \(String(describing: silent.first?.point))")
    }
}
