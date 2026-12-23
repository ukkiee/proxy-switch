import Foundation
import ProxySwitchCore

/// Why a body's text is not edited as a query and its variables.
public enum GraphQLRefusal: Error, Equatable, Sendable, CaseIterable {
    /// Neither JSON nor a GraphQL document.
    case unreadable
    /// JSON, but no object with a text for its query.
    case noQuery
    /// A key given twice: servers differ in which one they take. Also a key with
    /// half a surrogate pair, which cannot be told from another such key.
    case repeatedKey
    /// Half a surrogate pair in the query, which writing it back would lose.
    case halfCharacter
    /// Past `BodyReading.limit`.
    case tooLong
}

/// A request body that is a JSON object with a GraphQL query, as the two
/// fields it is edited in. The bytes it was read from stay as they are: an edit
/// takes the place of its own value alone, and a value typed back to what it
/// was gets its first spelling back.
public struct GraphQLBody: Equatable, Sendable {
    @ByteText public private(set) var query: String
    /// The value's own text, whatever is typed for it; blank leaves the key out.
    @ByteText public private(set) var variables: String
    /// operationName's text; nil when there is none, or it is no text.
    public private(set) var operationName: String?
    /// operationName goes with the query's one operation as that is renamed:
    /// it named that one when the body was read.
    private let namesTheOperation: Bool
    private let base: Base

    private struct Base: Equatable, Sendable {
        let bytes: [UInt8]
        let members: [JSONText.Member]
        /// Places in `members`.
        let query: Int
        let variables: Int?
        let operationName: Int?
        @ByteText var readQuery: String
        let readName: String?
        /// The text while both fields are blank, for a body that had neither; nil for one that had.
        var blank: String?
        /// The GraphQL document a query was made of; nil when the text was JSON already.
        var document: ByteText?
    }

    // MARK: Reading

    /// `text` as a request that has a query, of whatever text.
    static func read(_ text: String) -> Result<GraphQLBody, GraphQLRefusal> {
        guard text.utf8.count <= BodyReading.limit else { return .failure(.tooLong) }
        guard case .success(let json) = JSONText.read(text) else { return .failure(.unreadable) }
        guard let members = json.members else { return .failure(.noQuery) }
        var places: [[UInt8]: Int] = [:]
        for (place, member) in members.enumerated() {
            guard let key = json.string(member.key), places.updateValue(place, forKey: Array(key.utf8)) == nil else { return .failure(.repeatedKey) }
        }
        func place(_ key: String) -> Int? { places[Array(key.utf8)] }
        guard let query = place("query"), json.bytes[members[query].value.lowerBound] == UInt8(ascii: "\"") else { return .failure(.noQuery) }
        guard let readQuery = json.string(members[query].value) else { return .failure(.halfCharacter) }
        let name = place("operationName")
        return .success(GraphQLBody(Base(bytes: json.bytes, members: members, query: query, variables: place("variables"), operationName: name,
                                         readQuery: readQuery, readName: name.flatMap { json.string(members[$0].value) })))
    }

    /// `text` for the menu's GraphQL: a body with a query, a GraphQL document
    /// put into one, or nothing yet.
    static func open(_ text: String) -> Result<GraphQLBody, GraphQLRefusal> {
        guard text.utf8.count <= BodyReading.limit else { return .failure(.tooLong) }
        if text.utf8.allSatisfy(JSONText.isSpace) { return made(of: "").map { $0.standing(for: text) } }
        let found = read(text)
        guard case .failure(.unreadable) = found, GraphQLOperation.operations(inQuery: text) != nil else { return found }
        return made(of: text)
    }

    private static func made(of document: String) -> Result<GraphQLBody, GraphQLRefusal> {
        read(#"{"query":"# + String(decoding: JSONText.quoted(document), as: UTF8.self) + "}").map { body in
            var base = body.base
            base.document = ByteText(wrappedValue: document)
            return GraphQLBody(base)
        }
    }

    private func standing(for blank: String) -> GraphQLBody {
        var base = base
        (base.blank, base.document) = (blank, nil)
        return GraphQLBody(base)
    }

    private init(_ base: Base) {
        self.base = base
        query = base.readQuery
        variables = base.variables.map { String(decoding: base.bytes[base.members[$0].value], as: UTF8.self) } ?? ""
        operationName = base.readName
        let operations = GraphQLOperation.operations(inQuery: base.readQuery)
        namesTheOperation = operations?.count == 1 && Self.has(operations, base.readName)
    }

    /// The query reads as a GraphQL document. One of any other text, as a
    /// search has, is plain JSON until GraphQL is chosen for it.
    var hasDocument: Bool { GraphQLOperation.operations(inQuery: query) != nil }

    /// By bytes: "==" takes other letters as equal to a name's.
    fileprivate static func has(_ operations: [String?]?, _ name: String?) -> Bool {
        guard let operations, let name else { return false }
        return operations.contains { $0?.sameBytes(as: name) == true }
    }

    // MARK: Editing

    mutating func setQuery(_ text: String) {
        query = text
        // Past this it cannot be saved, and reading it at every key would hold typing up.
        guard namesTheOperation, text.utf8.count <= BodyReading.limit,
              let operations = GraphQLOperation.operations(inQuery: text), operations.count == 1, let name = operations[0] else { return }
        operationName = name
    }

    mutating func setVariables(_ text: String) { variables = text }

    /// operationName while it goes with the query. The query's undo steps set
    /// it back: by the query alone, one of two operations or of none, it
    /// cannot be told.
    var followingName: String? {
        get { namesTheOperation ? operationName : nil }
        set { if namesTheOperation, let newValue { operationName = newValue } }
    }

    private var hasVariables: Bool { !variables.utf8.allSatisfy(JSONText.isSpace) }

    /// The document the text was made of, while nothing was typed since.
    var untouchedDocument: String? {
        guard let document = base.document, query.sameBytes(as: base.readQuery), !hasVariables else { return nil }
        return document.wrappedValue
    }

    /// The body's text: the bytes read, with only what was edited put in place.
    var text: String {
        if let blank = base.blank, query.isEmpty, !hasVariables { return blank }
        let (bytes, members) = (base.bytes, base.members)
        let queryMember = members[base.query]
        var edits: [(place: Range<Int>, bytes: [UInt8])] = []
        if !query.sameBytes(as: base.readQuery) { edits.append((queryMember.value, JSONText.quoted(query))) }
        if let place = base.operationName, let operationName, let read = base.readName, !operationName.sameBytes(as: read) {
            edits.append((members[place].value, JSONText.quoted(operationName)))
        }
        switch base.variables {
        case let place? where hasVariables:
            edits.append((members[place].value, Array(variables.utf8)))
        case 0?:
            // Up to the next member, the comma between them included.
            edits.append((members[0].key.lowerBound..<members[1].key.lowerBound, []))
        case let place?:
            edits.append((members[place].separator..<members[place].value.upperBound, []))
        case nil where hasVariables:
            // Right after the query, spaced as the query is.
            let end = queryMember.value.upperBound
            let before = bytes[(queryMember.separator + 1)..<queryMember.key.lowerBound]
            let colon = bytes[queryMember.key.upperBound..<queryMember.value.lowerBound]
            edits.append((end..<end, [UInt8(ascii: ",")] + before + Array(#""variables""#.utf8) + colon + Array(variables.utf8)))
        case nil: break
        }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count + query.utf8.count + variables.utf8.count)
        var at = 0
        for edit in edits.sorted(by: { $0.place.lowerBound < $1.place.lowerBound }) {
            out += bytes[at..<edit.place.lowerBound]
            out += edit.bytes
            at = edit.place.upperBound
        }
        out += bytes[at...]
        return String(decoding: out, as: UTF8.self)
    }
}

extension RewriteBody {
    /// The query and variables as typed. An area on its way out may still
    /// report its text; with no GraphQL body left there is nowhere to put it.
    public var typedQuery: String {
        get { graphQL?.query ?? "" }
        set { editGraphQL { $0.setQuery(newValue) } }
    }
    public var typedVariables: String {
        get { graphQL?.variables ?? "" }
        set { editGraphQL { $0.setVariables(newValue) } }
    }
    /// `GraphQLBody.followingName`.
    public var followingOperationName: String? {
        get { graphQL?.followingName }
        set { editGraphQL { $0.followingName = newValue } }
    }

    private mutating func editGraphQL(_ edit: (inout GraphQLBody) -> Void) {
        guard var body = graphQL else { return }
        edit(&body)
        let written = body.text
        if !written.sameBytes(as: text) { text = written }
        // After the text, which forgets the fields of the one before it.
        graphQL = body
    }

    /// The menu's GraphQL; false, with the reason kept, when the text cannot be edited so.
    mutating func openGraphQL() -> Bool {
        graphQLRefusal = nil
        guard graphQL == nil else { return true }
        switch GraphQLBody.open(text) {
        case .failure(let refusal):
            graphQLRefusal = refusal
            return false
        case .success(let body):
            keepsJSONWhole = false
            let written = body.text
            if !written.sameBytes(as: text) { text = written }
            graphQL = body
            return true
        }
    }

    /// Another choice of the menu, nil for automatic. A document only looked
    /// at as GraphQL is that document again under a type that is not JSON.
    /// Automatic keeps the fields while there is a document in them.
    mutating func leaveGraphQL(for format: BodyFormat?) {
        graphQLRefusal = nil
        keepsJSONWhole = format == .json
        if let format, format != .json, let document = graphQL?.untouchedDocument { text = document }
        if format != nil || graphQL?.hasDocument == false { graphQL = nil }
    }

    /// `MessageRewrite.settleBodyEditor`: fields already there stay, broken
    /// variables included; else a JSON text is read for them.
    mutating func settleGraphQL(isJSON: Bool, mayStay: Bool) {
        if graphQL != nil, mayStay { return }
        graphQL = nil
        guard isJSON, !keepsJSONWhole, case .success(let body) = GraphQLBody.read(text), body.hasDocument else { return }
        graphQL = body
    }
}

/// What the editor says about a GraphQL body as it stands.
public struct GraphQLReading: Equatable, Sendable {
    /// The Content-Type sent with it.
    public let sentType: String
    /// What keeps the body from being read as JSON, its line counted in the variables.
    public let problem: JSONProblem?
    /// The variables are JSON, and no object.
    public let variablesAreNoObject: Bool
    /// What is typed as the variables is no JSON of its own, yet the body is:
    /// the variables end inside it, and the rest is keys of the body.
    public let variablesBecomeKeys: Bool
    /// The operationName the query has no operation of.
    public let strayName: String?
    /// `JSONLayout` has something to lay out in the variables.
    public let canIndent: Bool

    /// `text` is the whole body; `declared` as `BodyReading` takes it.
    public init(_ body: GraphQLBody, text: String, declared: String?) {
        let whole = BodyReading(text: text, declared: declared, syntax: .json)
        sentType = whole.sentType
        guard text.utf8.count <= BodyReading.limit else {
            (problem, variablesAreNoObject, variablesBecomeKeys, strayName, canIndent) = (nil, false, false, nil, false)
            return
        }
        let operations = GraphQLOperation.operations(inQuery: body.query)
        strayName = body.operationName.flatMap { $0.isEmpty || operations == nil || GraphQLBody.has(operations, $0) ? nil : $0 }
        guard !body.variables.utf8.allSatisfy(JSONText.isSpace) else {
            (problem, variablesAreNoObject, variablesBecomeKeys, canIndent) = (whole.problem, false, false, false)
            return
        }
        switch JSONText.read(body.variables) {
        case .failure(let found):
            variablesBecomeKeys = whole.problem == nil || whole.problem == .sentAsText
            problem = variablesBecomeKeys ? whole.problem : found
            (variablesAreNoObject, canIndent) = (false, false)
        case .success(let json):
            // A byte order mark may start a text, not a value inside one.
            problem = whole.problem.map { $0 == .sentAsText ? $0 : .line(1) }
            // null says the same as no variables at all.
            variablesAreNoObject = json.members == nil && !json.isNull
            variablesBecomeKeys = false
            canIndent = problem == nil || problem == .sentAsText
        }
    }
}
