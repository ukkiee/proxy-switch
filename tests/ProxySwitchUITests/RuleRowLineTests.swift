import AppKit
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
@testable import ProxySwitchUI
import SwiftUI
import Testing

/// Which form a rule row's two lines take as they run short. A form is told
/// apart by its picture: the lines are drawn at a width and compared with one
/// built here by hand, text by text.
@MainActor @Suite(.serialized) struct RuleRowLineTests {
    private func width(_ view: some View) -> CGFloat {
        NSHostingView(rootView: view.fixedSize()).fittingSize.width.rounded(.up)
    }

    private func picture(_ view: some View, width: CGFloat) throws -> Data {
        let renderer = ImageRenderer(content: view.frame(width: width, height: 20, alignment: .leading))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        // Encoded, so the pixels are copied out: the image's own buffer does not outlive the renderer.
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    private func row(_ rule: Rule, hits: Bool = true) throws -> RuleRow {
        let readAt = Date(timeIntervalSince1970: 1_000_000)
        let seen = RuleHitsSeen(hits: [rule.id: RuleHit(count: 12, lastAt: readAt.addingTimeInterval(-3 * 60))], readAt: readAt)
        return try #require(RuleRows.rows([rule], answers: [:], hits: hits ? seen : nil).first)
    }

    /// A second line as its texts, the counts dimmed.
    private func line(_ texts: [String], counts: String? = nil) -> some View {
        HStack(spacing: 4) {
            ForEach(texts, id: \.self) { Text($0).fixedSize() }
            if let counts { Text(counts).fixedSize().foregroundStyle(.tertiary) }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }

    private func expect<Line: View>(_ row: RuleRow, shows forms: [Line], sourceLocation: SourceLocation = #_sourceLocation) throws {
        for (step, form) in forms.enumerated() {
            let room = width(form)
            // A picture of nothing would match any other.
            #expect(try picture(form, width: room) != picture(Color.clear, width: room), sourceLocation: sourceLocation)
            #expect(try picture(RuleDetailLines(row: row), width: room) == picture(form, width: room), "step \(step)",
                    sourceLocation: sourceLocation)
        }
    }

    private static let made = Rule(id: "m", match: .pattern("api.example.com/orders", stripPath: false), target: .passthrough,
                                   delayMilliseconds: 59_999, forcedStatus: 503, methods: [.POST, .PATCH])

    /// The pattern goes first, then the count, the time, the methods, the delay
    /// and the words; the status stays. No arrow, target or stray dot anywhere.
    @Test(arguments: [
        (Language.korean, "503 응답 생성", "60초 지연", "3분 전", "12회", "POST 외 1"),
        (.english, "503 (rule)", "60s delay", "3m ago", "12×", "POST +1"),
    ])
    func aMadeAnswerUnderANoteGivesWayInOrder(_ language: Language, _ words: String, _ delay: String, _ time: String, _ count: String,
                                              _ short: String) throws {
        try Language.$bound.withValue(language) {
            var rule = Self.made
            rule.note = "note"
            let all = "· \(words) · \(delay)"
            try expect(row(rule), shows: [
                line(["POST, PATCH", "api.example.com/orders", all], counts: "· \(time) · \(count)"),
                line(["POST, PATCH", all], counts: "· \(time) · \(count)"),
                line(["POST, PATCH", all], counts: "· \(time)"),
                line(["POST, PATCH", all]),
                line([short, all]),
                line([short, "· \(words)"]),
                line([short, "· 503"]),
            ])
        }
    }

    @Test(arguments: [(Language.korean, "503 응답 생성 · 60초 지연"), (.english, "503 (rule) · 60s delay")])
    func aMadeAnswerWithNothingBeforeItStartsWithTheStatus(_ language: Language, _ words: String) throws {
        try Language.$bound.withValue(language) {
            var rule = Self.made
            rule.methods = nil
            try expect(row(rule, hits: false), shows: [line([words])])
            // The pattern gone, the dot that followed it goes too.
            rule.note = "note"
            try expect(row(rule, hits: false), shows: [line(["api.example.com/orders", "· " + words]), line([words])])
        }
    }

    @Test(arguments: [(Language.korean, "503 응답 생성", "60초 지연", "외 1"), (.english, "503 (rule)", "60s delay", "+1")])
    func aMadeAnswersNamesAreCutBeforeItsDelay(_ language: Language, _ words: String, _ delay: String, _ more: String) throws {
        try Language.$bound.withValue(language) {
            var rule = Self.made
            rule.methods = nil
            rule.graphQLOperations = ["CancelOrder", "SaveOrder"]
            let names = "CancelOrder \(more) ·", short = "Cancel… \(more) ·"
            try expect(row(rule, hits: false), shows: [
                line([names, "\(words) · \(delay)"]), line([short, "\(words) · \(delay)"]), line([short, words]), line([short, "503"]),
            ])
        }
    }

    /// The first line: the pattern, then the group label with its name or the word alone.
    private func title(_ pattern: String, group: String?) -> some View {
        HStack(spacing: 6) {
            Text(pattern).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 3) {
                Text(Copy.groupWord).foregroundStyle(.secondary).fixedSize()
                if let group { Text(group) }
            }
            .padding(.horizontal, 4)
            .font(.system(size: 9, weight: .semibold))
            .padding(.vertical, 1)
            .background(BrandColor.color.opacity(0.16), in: Capsule())
            .layoutPriority(1)
        }
    }

    /// The row's tooltip holds the note only while the note is cut, so the two
    /// widths must be those of the form on screen, not of the one passed over.
    @Test func theNotesWidthsAreThoseOfTheFormShown() async throws {
        var rule = Self.made
        (rule.note, rule.group) = ("a note about this rule", "staging")
        let row = try row(rule)
        func widths(in room: CGFloat) async -> (shown: CGFloat, full: CGFloat) {
            var shown: CGFloat = 0, full: CGFloat = 0
            let host = NSHostingView(rootView: RuleTitleLine(row: row, noteShownWidth: Binding(get: { shown }, set: { shown = $0 }),
                                                             noteFullWidth: Binding(get: { full }, set: { full = $0 }))
                .frame(width: room, alignment: .leading))
            host.frame = NSRect(x: 0, y: 0, width: room, height: 20)
            for _ in 0..<6 {
                host.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(20))
            }
            return (shown, full)
        }
        let named = width(RuleTitle(row: row, groupWordOnly: false, noteShownWidth: .constant(0), noteFullWidth: .constant(0)))
        let short = width(RuleTitle(row: row, groupWordOnly: true, noteShownWidth: .constant(0), noteFullWidth: .constant(0)))
        let whole = await widths(in: named - 1)
        #expect(whole.full > 0 && whole.full <= whole.shown + 0.5, "\(whole)")
        let cut = await widths(in: short - 40)
        #expect(cut.shown > 0 && cut.full > cut.shown + 0.5, "\(cut)")
    }

    @Test(arguments: [Language.korean, .english])
    func theGroupLabelKeepsOnlyItsWordWhenTheAddressWouldBeCut(_ language: Language) throws {
        try Language.$bound.withValue(language) {
            var rule = Self.made
            rule.group = "staging"
            let row = try row(rule)
            let shown = RuleTitleLine(row: row, noteShownWidth: .constant(0), noteFullWidth: .constant(0))
            let named = title(row.pattern, group: "staging"), short = title(row.pattern, group: nil)
            let room = width(named)
            #expect(try picture(shown, width: room) == picture(named, width: room))
            // One point short of the name, the address is still whole beside the word.
            #expect(width(short) < room - 1)
            #expect(try picture(shown, width: room - 1) == picture(short.fixedSize(), width: room - 1))
            // With the word still too wide, the address is what is cut.
            let narrow = width(short) - 40
            #expect(try picture(shown, width: narrow) == picture(short, width: narrow))
            #expect(try picture(shown, width: narrow) != picture(short.fixedSize(), width: narrow))
        }
    }

    /// The whole label, the word included, stops at its cap however long the name.
    @Test(arguments: [Language.korean, .english])
    func aLongGroupNameIsCutInsideTheLabelsCap(_ language: Language) throws {
        try Language.$bound.withValue(language) {
            @MainActor func title(_ group: String?) throws -> CGFloat {
                var rule = Self.made
                rule.group = group
                return width(RuleTitle(row: try row(rule), groupWordOnly: false, noteShownWidth: .constant(0), noteFullWidth: .constant(0)))
            }
            let label = try title("checkout-redesign-staging-verification") - title(nil) - 6
            #expect(label > PanelLook.groupBadgeMaxWidth - 10 && label <= PanelLook.groupBadgeMaxWidth + 1, "\(label)")
            #expect(PanelLook.groupBadgeMaxWidth == 110)
        }
    }
}
