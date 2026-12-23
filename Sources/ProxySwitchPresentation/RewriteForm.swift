import Foundation
import ProxySwitchCore

/// What a header or cookie row does with its name: a header is set in place
/// of one of the same name, a cookie is put in; either can be taken out.
public enum RewriteAction: Equatable, Sendable, CaseIterable {
    case set, drop
}

/// The parts of one side of the request and response editor.
public enum RewriteSection: Hashable, Sendable, CaseIterable {
    case headers, cookies, body
}

/// One header or cookie row as typed. Blank rows are left out of the rule;
/// a row with a value or an action but no name is an error (`RuleFormCheck`).
public struct RewriteRow: Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var action: RewriteAction
    /// Kept while `.drop` is chosen, so choosing `.set` again brings it back.
    /// On a response cookie it holds the Set-Cookie line after the name's "=",
    /// attributes included.
    public var value: String
    /// An export left the value out (request headers and cookies only). It is
    /// saved as left out while nothing is typed, so opening and saving such a
    /// rule changes nothing.
    public var valueMissing: Bool

    public init(id: UUID = UUID(), name: String = "", action: RewriteAction = .set, value: String = "", valueMissing: Bool = false) {
        self.id = id
        self.name = name
        self.action = action
        self.value = value
        self.valueMissing = valueMissing
    }

    public var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }

    /// Nothing typed that the rule would carry: no name, and no value the set action would send.
    public var isBlank: Bool {
        trimmedName.isEmpty && (action == .drop || (value.isEmpty && !valueMissing))
    }

    /// nil while an export's left-out value is still untyped.
    var savedValue: String? { valueMissing && value.isEmpty ? nil : value }
}

/// A replaced body as typed: the text is saved exactly, surrounding spaces
/// and line breaks included.
public struct RewriteBody: Equatable, Sendable {
    public var replaces = false
    /// Kept while "keep" is chosen.
    @ByteText public var text = "" {
        didSet {
            guard !oldValue.sameBytes(as: text) else { return }
            fieldPieces = nil
            reading += 1
            graphQL = nil
            graphQLRefusal = nil
        }
    }
    /// An export left the request body's text out. Saved as left out while nothing is typed.
    public var textMissing = false
    /// Whether a form body is edited as rows (`MessageRewrite.settleBodyEditor`).
    var editsAsFields = false
    /// The query and variables this very text is edited as; nil while it is
    /// edited otherwise (`MessageRewrite.settleBodyEditor`). Kept rather than
    /// read again, so what is typed in one of them never moves into the other.
    public internal(set) var graphQL: GraphQLBody?
    /// Why the menu's GraphQL was not chosen; until the text or the format changes.
    public internal(set) var graphQLRefusal: GraphQLRefusal?
    /// JSON was chosen in the menu, so the text stays whole though it reads as GraphQL.
    var keepsJSONWhole = false
    /// See `MessageRewrite.setReplacesBody`.
    var typeAside: SetAsideType?
    /// The rows as edited, for this very text; nil until one is (`fields`).
    var fieldPieces: [FieldPiece]?
    /// Counts the texts read as rows and the rows added, for `BodyField.ID`.
    var reading = 0
    /// Counts the writes through a row.
    var edits = 0

    public init(replaces: Bool = false, text: String = "", textMissing: Bool = false) {
        self.replaces = replaces
        self.text = text
        self.textMissing = textMissing
    }

    public var bytes: Int { text.utf8.count }
}

/// How many settings one side changes, for the tab and the form's summary.
public struct RewriteCount: Equatable, Sendable {
    public var headers: Int
    public var cookies: Int
    public var body: Bool
    /// The response side's direct answer and delay (`RuleForm.count`).
    public var answersDirectly = false
    public var delays = false

    public var total: Int { headers + cookies + (body ? 1 : 0) + (answersDirectly ? 1 : 0) + (delays ? 1 : 0) }
}

/// One side of the editor: the request's or the response's headers, cookies and body.
public struct MessageRewrite: Equatable, Sendable {
    public var headers: [RewriteRow] = []
    public var cookies: [RewriteRow] = []
    public var body = RewriteBody()

    public init() {}

    /// The request side of `rule`: set rows first, then taken-out rows, each
    /// list in its own order, so saving gives both lists back as they were.
    public init(request rule: Rule) {
        headers = rule.headers.map { RewriteRow(name: $0.name, value: $0.value ?? "", valueMissing: $0.value == nil) }
            + rule.dropHeaders.map { RewriteRow(name: $0, action: .drop) }
        cookies = rule.cookies.map { RewriteRow(name: $0.name, value: $0.value ?? "", valueMissing: $0.value == nil) }
            + rule.dropCookies.map { RewriteRow(name: $0, action: .drop) }
        if let setting = rule.replaceRequestBody {
            body = RewriteBody(replaces: true, text: setting.text ?? "", textMissing: setting.text == nil)
        }
    }

    public init(response rule: Rule) {
        headers = rule.responseHeaders.map { RewriteRow(name: $0.name, value: $0.value) }
            + rule.dropResponseHeaders.map { RewriteRow(name: $0, action: .drop) }
        // Split at the first "=" untouched, so name + "=" + value is the line
        // byte for byte. Core reads every saved line's name before that "=".
        cookies = rule.responseCookies.map { line in
            guard let equals = line.firstIndex(of: "=") else { return RewriteRow(name: line) }
            return RewriteRow(name: String(line[..<equals]), value: String(line[line.index(after: equals)...]))
        } + rule.dropResponseCookies.map { RewriteRow(name: $0, action: .drop) }
        // One editor for both bodies: a rule holds only one of them.
        if let text = rule.replaceResponseBody ?? rule.forcedBody { body = RewriteBody(replaces: true, text: text) }
    }

    public var count: RewriteCount {
        RewriteCount(headers: headers.filter { !$0.isBlank }.count, cookies: cookies.filter { !$0.isBlank }.count, body: body.replaces)
    }

    /// A header or cookie value, or the body's text, an export left out and nothing typed since.
    public var lacksValues: Bool {
        (headers + cookies).contains { $0.action == .set && $0.valueMissing && $0.value.isEmpty }
    }

    public var lacksBody: Bool { body.replaces && body.textMissing && body.text.isEmpty }

    func rows(_ section: RewriteSection) -> [RewriteRow] {
        switch section {
        case .headers: headers
        case .cookies: cookies
        case .body: []
        }
    }
}
