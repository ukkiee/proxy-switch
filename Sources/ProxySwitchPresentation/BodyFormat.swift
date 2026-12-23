import Foundation
import ProxySwitchCore

/// What a replaced body is written in, as the format menu offers it.
public enum BodyFormat: CaseIterable, Hashable, Sendable {
    case json
    /// A JSON object with a query and its variables, edited as those two; requests only.
    case graphQL
    case text, html, xml, javaScript
    /// application/x-www-form-urlencoded; requests only.
    case form

    /// The menu's choices on `side`, top to bottom.
    public static func choices(_ side: MessageSide) -> [BodyFormat] {
        side == .request ? allCases : allCases.filter { $0 != .form && $0 != .graphQL }
    }

    /// The Content-Type the menu writes for it.
    public var contentType: String {
        switch self {
        // No charset parameter: RFC 8259 11 and the urlencoded type define none.
        case .json, .graphQL: "application/json"
        case .text: "text/plain; charset=utf-8"
        case .html: "text/html; charset=utf-8"
        case .xml: "application/xml"
        case .javaScript: "text/javascript; charset=utf-8"
        case .form: "application/x-www-form-urlencoded"
        }
    }

    /// What a body with no type of its own is edited as. It goes by the first
    /// character alone, so it holds still while the rest is being typed.
    static func automatic(_ text: String) -> BodyFormat { JSONText.looksLikeOne(text) ? .json : .text }

    /// The format a Content-Type value reads as, parameters aside; nil for a
    /// type the menu does not know. Never `.graphQL`, whose type is JSON's.
    public init?(contentType: String) {
        let essence = contentType.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces).lowercased()
        switch essence {
        case "application/json", "text/json": self = .json
        case "text/plain": self = .text
        case "text/html": self = .html
        case "application/xml", "text/xml": self = .xml
        case "text/javascript", "application/javascript", "application/x-javascript": self = .javaScript
        case "application/x-www-form-urlencoded": self = .form
        case _ where essence.contains("/") && essence.hasSuffix("+json"): self = .json
        case _ where essence.contains("/") && essence.hasSuffix("+xml"): self = .xml
        default: return nil
        }
    }
}

/// What the header rows say about a side's body: the format menu's state,
/// read from the rows each time and kept nowhere else.
public enum BodyType: Equatable, Sendable {
    /// No row sets Content-Type: the engine picks it (`RuleBook.defaultContentType`).
    case automatic
    case format(BodyFormat)
    /// A type the menu does not know, as written. Edited as plain text.
    case other(String)
}

/// The Content-Type row the menu wrote, set aside while the body is kept:
/// left in the list it would describe the original body falsely.
struct SetAsideType: Equatable, Sendable {
    let row: RewriteRow
    /// The rows above it, top to bottom, which may go or be added to meanwhile.
    let above: [UUID]
    /// The other Content-Type rows there were. Any besides them was made since.
    let others: Set<UUID>
}

extension RewriteRow {
    var isContentType: Bool { trimmedName.lowercased() == "content-type" }
}

extension MessageRewrite {
    /// The row that sets Content-Type, the last one as the engine reads them.
    private var typeRow: Int? { headers.lastIndex { $0.isContentType && $0.action == .set } }

    /// The Content-Type the rows set, as written; nil when none does.
    var declaredType: String? { typeRow.map { headers[$0].value } }

    func bodyType(_ side: MessageSide) -> BodyType {
        guard let value = declaredType else { return .automatic }
        guard let format = BodyFormat(contentType: value), BodyFormat.choices(side).contains(format) else { return .other(value) }
        return .format(format)
    }

    /// The body replaced with a form's (application/x-www-form-urlencoded).
    var hasFormBody: Bool { body.replaces && bodyType(.request) == .format(.form) }

    /// Rows for a form body short enough for them, a query and its variables
    /// for a GraphQL one, else text. Settled as the editor comes on screen and
    /// when a format is chosen, never by a key: the other editor would take
    /// the place of the one being typed in.
    mutating func settleBodyEditor(_ side: MessageSide) {
        body.editsAsFields = body.fitsFields
        body.settleGraphQL(isJSON: side == .request && bodySyntax(side) == .json, mayStay: side == .request && mayHoldGraphQL)
    }

    /// The type goes out as JSON, or is left to the engine: what a query and its variables can go under.
    private var mayHoldGraphQL: Bool {
        let type = bodyType(.request)
        return type == .automatic || type == .format(.json)
    }

    /// The body is edited as a query and its variables.
    var editsAsGraphQL: Bool { body.graphQL != nil && mayHoldGraphQL }

    /// The menu's choice, written into the header rows; nil is automatic. A
    /// value that already reads as `format` stays, its charset or +json type
    /// included. GraphQL is not chosen over a text it cannot be read from.
    mutating func chooseFormat(_ format: BodyFormat?, _ side: MessageSide) {
        if format == .graphQL {
            guard body.openGraphQL() else { return }
        } else {
            body.leaveGraphQL(for: format)
        }
        guard let format = format == .graphQL ? .json : format else {
            headers.removeAll { $0.isContentType && $0.action == .set }
            return
        }
        guard bodyType(side) != .format(format) else { return }
        if let index = typeRow ?? headers.lastIndex(where: \.isContentType) {
            headers[index].action = .set
            headers[index].value = format.contentType
        } else {
            headers.append(RewriteRow(name: "Content-Type", value: format.contentType))
        }
    }

    /// Keep or replace. A Content-Type exactly as the menu writes it leaves
    /// with the replaced body and comes back with it, to its place, unless a
    /// row for that name was made meanwhile; one typed otherwise stays. Beside
    /// a row that was there all along it comes back too: which of the two is
    /// meant is for the person, whom the save's check asks.
    mutating func setReplacesBody(_ replaces: Bool, _ side: MessageSide) {
        guard replaces != body.replaces else { return }
        body.replaces = replaces
        if replaces {
            if let aside = body.typeAside, headers.allSatisfy({ !$0.isContentType || aside.others.contains($0.id) }) {
                let above = headers.lastIndex { aside.above.contains($0.id) }
                headers.insert(aside.row, at: above.map { $0 + 1 } ?? 0)
            }
            body.typeAside = nil
        } else if let typeRow, BodyFormat.choices(side).contains(where: { $0.contentType == headers[typeRow].value }) {
            let row = headers.remove(at: typeRow)
            body.typeAside = SetAsideType(row: row, above: headers[..<typeRow].map(\.id), others: Set(headers.filter(\.isContentType).map(\.id)))
        }
    }

    /// How the body is edited and coloured.
    func bodySyntax(_ side: MessageSide) -> BodyFormat {
        switch bodyType(side) {
        case .format(let format): format
        case .other: .text
        case .automatic: .automatic(body.text)
        }
    }
}

extension RuleForm {
    /// What the format menu shows as chosen.
    public func bodyType(_ side: MessageSide) -> BodyType {
        let type = rewrite(side).bodyType(side)
        return type == .format(.json) && editsBodyAsGraphQL(side) ? .format(.graphQL) : type
    }
    public func declaredBodyType(_ side: MessageSide) -> String? { rewrite(side).declaredType }
    public func bodySyntax(_ side: MessageSide) -> BodyFormat { rewrite(side).bodySyntax(side) }
    public mutating func chooseBodyFormat(_ format: BodyFormat?, _ side: MessageSide) {
        change(side) {
            $0.chooseFormat(format, side)
            $0.settleBodyEditor(side)
        }
    }
    public mutating func setReplacesBody(_ replaces: Bool, _ side: MessageSide) { change(side) { $0.setReplacesBody(replaces, side) } }

    /// The body is edited as rows of names and values rather than as text.
    public func editsBodyAsFields(_ side: MessageSide) -> Bool { isFormBody(side) && rewrite(side).body.editsAsFields }
    /// A form body edited as text all the same.
    public func editsFormBodyAsText(_ side: MessageSide) -> Bool { isFormBody(side) && !rewrite(side).body.editsAsFields }
    /// The body is edited as a query and its variables (`GraphQLBody`).
    public func editsBodyAsGraphQL(_ side: MessageSide) -> Bool { side == .request && request.editsAsGraphQL }
    /// Shown under a GraphQL body while no name narrows the rule: whatever
    /// operation was sent, each body the rule replaces becomes this one. A
    /// direct answer sends no body.
    public var graphQLBodyHint: String? {
        guard !answersDirectly, request.body.replaces, editsBodyAsGraphQL(.request), case .success(nil) = readGraphQLNames else { return nil }
        return Copy.graphQLBodyTakesEveryRequest
    }
    private func isFormBody(_ side: MessageSide) -> Bool { side == .request && request.hasFormBody }

    /// `MessageRewrite.settleBodyEditor` for the tab whose editor comes on screen.
    public mutating func settleBodyEditor() {
        let side = rewriteTab
        change(side) { $0.settleBodyEditor(side) }
    }

    mutating func change(_ side: MessageSide, _ change: (inout MessageRewrite) -> Void) {
        switch side {
        case .request: change(&request)
        case .response: change(&response)
        }
    }
}

/// What the editor says about a body as it stands: the type it goes out
/// with and, for JSON, what is wrong with it.
public struct BodyReading: Equatable, Sendable {
    /// Past this a body is neither read as JSON, laid out nor coloured: it cannot be
    /// saved, and reading one of several MB at every key would hold typing up.
    public static let limit = 2 * RuleBook.forcedBodyLimit

    /// The Content-Type sent with it.
    public let sentType: String
    /// Set while a JSON body would not be read as JSON. A warning only: the rule saves.
    public let problem: JSONProblem?
    /// `JSONLayout` has something to lay out.
    public let canIndent: Bool

    /// `declared`: the Content-Type the header rows set, nil for automatic.
    public init(text: String, declared: String?, syntax: BodyFormat) {
        sentType = declared ?? Self.automaticType(text)
        guard syntax == .json, !text.isEmpty, text.utf8.count <= Self.limit else {
            (problem, canIndent) = (nil, false)
            return
        }
        switch JSONText.read(text) {
        case .failure(let found): (problem, canIndent) = (found, false)
        // Under a type of its own the body goes out as that type whatever the engine makes of it.
        case .success: (problem, canIndent) = (declared == nil && BodyFormat(contentType: sentType) != .json ? .sentAsText : nil, true)
        }
    }

    /// The type a body goes out with when no row sets one. Past `limit` a
    /// guess by the first character, for a body that cannot be saved.
    public static func automaticType(_ text: String) -> String {
        guard text.utf8.count > limit else { return RuleBook.defaultContentType(forBody: text) }
        return (JSONText.looksLikeOne(text) ? BodyFormat.json : .text).contentType
    }
}

/// What the format button makes of a JSON body when it is pressed.
public enum JSONLayout: Equatable, Sendable {
    case text(String)
    /// Laid out, it would be this many bytes, more than a body may have.
    case overLimit(bytes: Int)
    case broken(JSONProblem)

    /// `besides`: how many bytes the body has around `text`.
    public init(_ text: String, besides: Int = 0) {
        switch JSONText.read(text) {
        case .failure(let problem): self = .broken(problem)
        case .success(let json):
            let bytes = json.indentedBytes + besides
            self = bytes > RuleBook.forcedBodyLimit ? .overLimit(bytes: bytes) : .text(json.indented)
        }
    }
}
