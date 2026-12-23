import AppKit
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
@testable import ProxySwitchUI
import SwiftUI
import Testing

/// Whatever a rule holds, its row gives up words before width: a row wider
/// than the panel pushes every switch and the foot's buttons past its edge.
@MainActor @Suite(.serialized) struct RuleRowFitTests {
    static let readAt = Date(timeIntervalSince1970: 1_000_000)

    /// What the counts at the end of a row say.
    enum Counts: CaseIterable { case unread, none, many }

    /// Every note, method, target, answer and group a row may have together.
    static let rules: [Rule] = {
        let answers: [(delay: Int?, status: Int?, body: String?)] = [
            (nil, nil, nil), (60_000, nil, nil), (nil, 503, nil), (59_999, 503, nil), (nil, nil, "{}"), (59_999, nil, "{}"),
        ]
        var rules: [Rule] = []
        for note in [nil, "결제 실패 화면 확인 Check the failed payment"] {
            for methods in [nil, [.POST, .PATCH], [.OPTIONS, .DELETE, .PATCH]] as [Set<RuleMethod>?] {
                for target in [.local(port: 65_535), .remote("https://orders-staging.acme.test:8443"), .passthrough] as [RuleTarget] {
                    for answer in answers {
                        for group in [nil, "checkout-redesign-staging-verification"] {
                            rules.append(Rule(id: "r-\(rules.count)", note: note, match: .pattern("api.example.com/orders", stripPath: false), target: target,
                                              delayMilliseconds: answer.delay, forcedStatus: answer.status, group: group, methods: methods,
                                              replaceResponseBody: answer.body))
                        }
                    }
                }
            }
        }
        return rules
    }()

    static func store(_ rules: [Rule], _ counts: Counts, saving: Rule? = nil) -> PanelStore {
        let store = PanelStore(situation: AppSituation(status: ControllerStatus(power: .on, rules: rules), certificate: .ready), surface: .standIn)
        let hit = RuleHit(count: 9_999, lastAt: readAt.addingTimeInterval(-23 * 3600))
        store.ruleHits = switch counts {
        case .unread: nil
        case .none: RuleHitsSeen(hits: [:], readAt: readAt)
        case .many: RuleHitsSeen(hits: Dictionary(uniqueKeysWithValues: rules.map { ($0.id, hit) }), readAt: readAt)
        }
        store.savingRule = saving
        return store
    }

    /// The right edges of the switches, the panel's own and each rule's.
    static func edges(_ store: PanelStore) -> Set<CGFloat> { Set(switchEdges(store)) }

    static func switchEdges(_ store: PanelStore) -> [CGFloat] {
        let host = NSHostingView(rootView: PanelRootView(store: store, reduceMotion: true, animatesHeight: { false }))
        host.frame = NSRect(x: 0, y: 0, width: PanelLook.width, height: PanelLook.maxHeight)
        host.layoutSubtreeIfNeeded()
        func switches(_ view: NSView) -> [NSView] { (view is NSSwitch ? [view] : []) + view.subviews.flatMap(switches) }
        return switches(host).map { $0.convert($0.bounds, to: host).maxX }
    }

    static let plain = Rule(id: "plain", match: .pattern("a.test", stripPath: false), target: .local(port: 1))

    /// The rules that move a switch from where a short row has it.
    static func pushing(_ rules: [Rule], _ counts: Counts) -> [String] {
        let inside = edges(store([plain], .unread))
        #expect(inside.count == 1 && inside.allSatisfy { $0 < PanelLook.width })
        let together = switchEdges(store(rules, counts))
        // The panel's own switch and every rule's, so none went unmeasured.
        #expect(together.count == rules.count + 1)
        guard Set(together) != inside else { return [] }
        return rules.filter { edges(store([$0], counts)) != inside }.map { rule in
            let row = RuleRows.rows([rule], answers: [:])[0]
            return [rule.note.map { _ in "note" }, row.spokenPattern, row.targetLine, rule.group].compactMap(\.self).joined(separator: " | ")
        }
    }

    @Test(arguments: [Language.korean, .english], Counts.allCases)
    func noRuleMovesASwitch(_ language: Language, _ counts: Counts) {
        Language.$bound.withValue(language) {
            let pushing = Self.pushing(Self.rules, counts)
            #expect(pushing.isEmpty, "\(pushing.count) of \(Self.rules.count): \(pushing.prefix(6))")
        }
    }

    /// Rules that answer here, with all their row may hold: the widest delay
    /// it shows, methods, GraphQL names, the CLI and group labels.
    static let madeRules: [Rule] = {
        var rules: [Rule] = []
        for note in [nil, "결제 실패 화면 확인 Check the failed payment"] {
            for delay in [nil, 59_949] as [Int?] {
                for methods in [nil, [.OPTIONS, .DELETE, .PATCH]] as [Set<RuleMethod>?] {
                    for names in [nil, ["WWWWWWWWWWWWWWWWWWWWWWWW", "CheckoutTotals"]] as [Set<String>?] {
                        for group in [nil, "checkout-redesign-staging-verification"] {
                            rules.append(Rule(id: "a-\(rules.count)", note: note, source: .cli,
                                              match: .pattern("api.example.com/orders/search/history", stripPath: false), target: .local(port: 3000),
                                              delayMilliseconds: delay, forcedStatus: 503, group: group, methods: methods, graphQLOperations: names))
                        }
                    }
                }
            }
        }
        return rules
    }()

    @Test(arguments: [Language.korean, .english], Counts.allCases)
    func noMadeAnswerMovesASwitch(_ language: Language, _ counts: Counts) {
        Language.$bound.withValue(language) { #expect(Self.pushing(Self.madeRules, counts) == []) }
    }

    /// A save on its way shows a spinner in the dot's place.
    @Test(arguments: [Language.korean, .english])
    func aRuleBeingSavedMovesNoSwitch(_ language: Language) {
        Language.$bound.withValue(language) {
            let inside = Self.edges(Self.store([Self.plain], .unread))
            for rule in Self.rules where rule.delayMilliseconds != nil && rule.forcedStatus != nil && rule.group != nil {
                #expect(Self.edges(Self.store([rule], .many, saving: rule)) == inside, "\(rule.id)")
            }
        }
    }

    /// The end of a host is kept only while it leaves room for the rest. A
    /// rule that answers here shows no host, so both kinds are measured.
    @Test(arguments: [Language.korean, .english], [nil, 503] as [Int?])
    func aHostWithLongLabelsMovesNoSwitch(_ language: Language, _ status: Int?) throws {
        func rules(port: Int) -> [Rule] {
            let labels = String(repeating: "a", count: 63) + "." + String(repeating: "b", count: 63) + ":\(port)"
            var rules: [Rule] = []
            for host in [labels, "api." + labels] {
                for note in [nil, "note"] {
                    for names in [nil, ["CheckoutSummaryWithShippingOptions", "CheckoutTotals"]] as [Set<String>?] {
                        rules.append(Rule(id: "l-\(rules.count)", note: note, match: .pattern("api.example.com/graphql", stripPath: false),
                                          target: .remote("https://" + host), delayMilliseconds: 59_999, forcedStatus: status, methods: [.POST, .PATCH],
                                          graphQLOperations: names))
                    }
                }
            }
            return rules
        }
        try Language.$bound.withValue(language) {
            #expect(Self.pushing(rules(port: 8443), .many) == [])
            // Another port changes the line only where the target is on it.
            for (rule, other) in zip(rules(port: 8443), rules(port: 9551)) {
                let (one, another) = try (Self.linePicture(rule), Self.linePicture(other))
                #expect((one != another) == (status == nil), "\(rule.id)")
            }
        }
    }

    /// The row's second line, drawn about as wide as the panel leaves it.
    static func linePicture(_ rule: Rule) throws -> Data {
        let row = try #require(RuleRows.rows([rule], answers: [:]).first)
        let renderer = ImageRenderer(content: RuleDetailLines(row: row).frame(width: 260, height: 20, alignment: .leading))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    /// Under the system's "always show scroll bars", or with a mouse connected,
    /// a scroller with room of its own would take it from a list past its rows.
    @Test func aLongListKeepsItsSwitchesWhereAShortOneHasThem() async {
        await #expect(processExitsWith: .success) {
            alarm(60)
            try await RuleRowFitTests.keepSwitchesInALongList()
        }
    }

    static func keepSwitchesInALongList() throws {
        try preferLegacyScrollers()
        func rules(_ count: Int) -> [Rule] {
            (0..<count).map { Rule(id: "s-\($0)", match: .pattern("s\($0).test", stripPath: false), target: .local(port: 3000)) }
        }
        let fits = Set(laidOut(store(rules(PanelLook.ruleListMaxRows), .unread)).switches)
        try #require(fits.count == 1)
        let long = Set(laidOut(store(rules(PanelLook.ruleListMaxRows + 1), .unread)).switches)
        try #require(long == fits)
    }

    /// Notices past their height and a list past its rows: no scrolling area gives a scroller room.
    @Test func noScrollingAreaGivesAScrollerRoom() async {
        await #expect(processExitsWith: .success) {
            alarm(60)
            try await RuleRowFitTests.giveNoScrollerRoom()
        }
    }

    static func giveNoScrollerRoom() throws {
        try preferLegacyScrollers()
        let rules = (0...PanelLook.ruleListMaxRows).map { Rule(id: "s-\($0)", match: .pattern("s\($0).test", stripPath: false), target: .local(port: 3000)) }
        let store = store(rules, .unread)
        store.actionFailure = String(repeating: "a long failure to say ", count: 120)
        let areas = laidOut(store).areas
        try #require(areas.count == 2)
        try #require(areas.allSatisfy { $0.content == $0.whole }, "\(areas)")
    }

    /// As under the system's "always show scroll bars". AppKit reads the
    /// setting once per process, so only a process that has shown no scroller
    /// yet can take it: each caller runs in one of its own.
    static func preferLegacyScrollers() throws {
        UserDefaults.standard.setVolatileDomain(["AppleShowScrollBars": "Always"], forName: UserDefaults.argumentDomain)
        try #require(NSScroller.preferredScrollerStyle == .legacy)
    }

    /// The panel in a window never shown, which is what makes a scroll view
    /// lay its scrollers out: the switches' right edges, and each scrolling
    /// area's width beside the width its content gets.
    static func laidOut(_ store: PanelStore) -> (switches: [CGFloat], areas: [(whole: CGFloat, content: CGFloat)]) {
        let frame = NSRect(x: 0, y: 0, width: PanelLook.width, height: PanelLook.maxHeight)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: PanelRootView(store: store, reduceMotion: true, animatesHeight: { false }))
        host.sizingOptions = []
        host.frame = frame
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.needsLayout = true
        host.layoutSubtreeIfNeeded()
        func all<View: NSView>(_ kind: View.Type, in view: NSView) -> [View] {
            (view as? View).map { [$0] } ?? [] + view.subviews.flatMap { all(kind, in: $0) }
        }
        return (all(NSSwitch.self, in: host).map { $0.convert($0.bounds, to: host).maxX },
                all(NSScrollView.self, in: host).map { ($0.frame.width, $0.contentView.frame.width) })
    }

    /// The buttons at the foot are on screen whole beside the rule that needs the most width.
    @Test(arguments: [Set<RuleMethod>?.none, [.POST, .PATCH]], [[], [String(repeating: "g", count: RuleGroups.nameLimit), "staging"]])
    func theFootsButtonsStayInside(_ methods: Set<RuleMethod>?, groups: [String]) async {
        var rules = [Rule(id: "r", match: .pattern("api.example.com/orders", stripPath: false), target: .passthrough,
                          delayMilliseconds: 2000, forcedStatus: 500, methods: methods)]
        // Each name is a group with a rule on, so the menu's title names them all.
        for (index, group) in groups.enumerated() {
            var rule = Rule(id: "g\(index)", match: .pattern("g\(index).test", stripPath: false), target: .local(port: 3000))
            rule.group = group
            rules.append(rule)
        }
        let window = EditorWindow()
        window.store.situation = AppSituation(status: ControllerStatus(power: .on, rules: rules), certificate: .ready)
        window.store.ruleHits = RuleHitsSeen(hits: [:], readAt: Self.readAt)
        await window.settle()
        let frames = window.buttonFrames
        for name in [Copy.recentRequests, Copy.settings, Copy.quitApp] {
            guard let frame = frames[name] else {
                Issue.record("no \(name)")
                continue
            }
            #expect(frame.width > 0 && frame.minX >= 0 && frame.maxX <= PanelLook.width, "\(name) \(frame)")
        }
    }
}
