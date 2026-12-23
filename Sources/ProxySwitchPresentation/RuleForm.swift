import Foundation
import ProxySwitchApplication
import ProxySwitchCore

/// Where a rule sends what it matches: another server, written in the target
/// field, or the real server the request was going to.
public enum TargetMode: Equatable, Sendable {
    case server, passthrough

    public init(_ target: RuleTarget) {
        self = target == .passthrough ? .passthrough : .server
    }

    /// Whether a rule with this kind of target acts on `option`, as
    /// `RuleBook.decide` reads the rule. The form hides and saves without what
    /// it does not act on. `answersDirectly`: the rule has a forced status.
    public func uses(_ option: RuleOption, answersDirectly: Bool = false) -> Bool {
        switch (self, option) {
        case (.server, _): true
        case (.passthrough, .headers), (.passthrough, .responseHeaders),
             (.passthrough, .delay), (.passthrough, .forcedStatus), (.passthrough, .forcedBody): true
        // A passthrough's plan keeps Host, Origin, Referer and the path as sent.
        case (.passthrough, .keepHost), (.passthrough, .rewriteOrigin), (.passthrough, .stripPath): false
        // Core takes CORS on a passthrough rule only with a forced status: a
        // real server's answer is never opened to another origin.
        case (.passthrough, .cors): answersDirectly
        // Core refuses these on a passthrough rule.
        case (.passthrough, .cacheOff), (.passthrough, .keepResponseAddresses): false
        }
    }
}

/// The settings a rule carries beside its match and target.
public enum RuleOption: CaseIterable, Sendable {
    case keepHost, rewriteOrigin
    /// In the request and response editor, like `responseHeaders`.
    case headers
    /// Set with pxs: `stripPath` or `stripPrefix`.
    case stripPath
    case cors, cacheOff
    case responseHeaders
    /// Set with pxs only: `Rule.keepResponseAddresses`.
    case keepResponseAddresses
    /// The response tab's delay field: `Rule.delayMilliseconds`.
    case delay
    /// The response tab's direct answer: `Rule.forcedStatus`.
    case forcedStatus
    /// The direct answer's body: `Rule.forcedBody`.
    case forcedBody
}

/// One setting as the Advanced line (`Copy.setWithPxs`) and the address
/// test name it. The Advanced line holds only what pxs alone sets
/// (`RuleForm.setWithPxs`); the address test lists the rewrites too.
public enum PxsSetting: Equatable, Sendable {
    case droppedHeaders(Int)
    case requestCookies(Int)
    case droppedCookies(Int)
    /// UTF-8 bytes; nil when an export left the text out.
    case requestBody(bytes: Int?)
    case responseHeaders(Int)
    case droppedResponseHeaders(Int)
    case responseCookies(Int)
    case droppedResponseCookies(Int)
    case keptAddresses
    case responseBody(bytes: Int)
}

/// The add and edit screens' fields as typed. Nothing is checked here; `check` does.
public struct RuleForm: Equatable, Sendable {
    /// The pattern, or the regex source when `useRegex` is on.
    public var pattern = ""
    /// Read only in `.server` mode, and kept while `.passthrough` is chosen.
    public var target = ""
    public var targetMode = TargetMode.server
    public var note = ""
    public var showsAdvanced = false
    public var useRegex = false
    public var regexHosts = ""
    /// Path stripping is set with pxs; the panel has no field for it and
    /// keeps what the rule being edited has, as it is, while it still applies
    /// (`RuleFormCheck`).
    public var strip = false
    public var stripPrefix = ""
    public var keepHost = false
    public var rewriteOrigin = false
    public var cors = false
    public var cacheOff = false
    /// The request and response editor's two sides: headers, cookies and bodies.
    public var request = MessageRewrite() {
        // However the type came to be a form's, by the menu or in a header row.
        didSet { if request.hasFormBody, !oldValue.hasFormBody { request.settleBodyEditor(.request) } }
    }
    public var response = MessageRewrite()
    /// Where the editor sits, fixed when the form opens so it does not move while typing.
    public var rewriteLayout = RewriteLayout.separate
    /// The editor's tab.
    public var rewriteTab = MessageSide.request {
        didSet { if rewriteTab != oldValue { settleBodyEditor() } }
    }
    /// Set with pxs: the panel only says it is on and keeps it while the
    /// target kind applies it.
    public var keepResponseAddresses = false
    /// The response tab's choice between the server's answer and one set here
    /// (`Rule.forcedStatus` and `Rule.forcedBody`). The body typed is
    /// `response.body` under either, so it stays when the choice changes.
    public var answersDirectly = false
    /// The direct answer's status as typed; kept while the server answers.
    public var statusText = "200"
    /// `Rule.delayMilliseconds` as typed; blank is none.
    public var delayText = ""
    /// `Rule.methods`: nil takes every method. `toggle(_:)` never leaves an
    /// empty set, which Core refuses (`methodsEmpty`).
    public var methods: Set<RuleMethod>?
    /// The GraphQL names as typed, split at commas and spaces; blank takes every request.
    public var graphQLNames = ""
    /// Whether the names have their field: from the start on a rule that has
    /// some, else once the methods menu asks for it, so the form of a person
    /// who uses none stays as tall as it was.
    public var showsGraphQL = false
    /// Kept from the rule being edited; the panel has no name field.
    public var name: String?
    /// The group as typed; blank is none.
    public var group = ""
    public var enabled = true
    /// The rule the form was filled from. The saved rule starts as a copy of
    /// it, so what the form has no field for is kept as it is.
    public var base: Rule?
    /// Set only while what a save already said is judged again: the saved rule
    /// as the person was last told of it, `base` when they were not. The clash
    /// is then judged as the Controller's next save judges it. At a save this
    /// stays nil: a change elsewhere is the Controller's to tell first.
    package var known: Rule?
    /// The rule this form duplicates. Saving on its pattern is refused: the
    /// copy would sit behind it on the same requests.
    public var duplicating: Rule?

    public init() {}

    /// The add screen the "modify request and response" choice opens: the
    /// real server chosen and the editor under the target.
    public static func rewriting() -> RuleForm {
        var form = RuleForm()
        form.targetMode = .passthrough
        form.rewriteLayout = .inline
        return form
    }

    /// The add screen filled with every setting of `rule`, for a new rule.
    /// The name is left out: names are unique and the panel has no field to
    /// change one in, so a kept name could never be saved.
    public init(duplicating rule: Rule) {
        self.init(rule: rule)
        name = nil
        duplicating = rule
    }

    public init(rule: Rule) {
        base = rule
        switch rule.match {
        case .pattern(let text, let stripPath):
            pattern = text
            strip = stripPath
        case .regex(let source, let hosts, let prefix):
            pattern = source
            useRegex = true
            regexHosts = Self.text(ofHosts: hosts)
            stripPrefix = prefix ?? ""
        }
        targetMode = TargetMode(rule.target)
        target = Self.text(of: rule.target)
        keepHost = rule.keepHost
        rewriteOrigin = rule.rewriteOrigin
        cors = rule.cors
        cacheOff = rule.cacheOff
        request = MessageRewrite(request: rule)
        response = MessageRewrite(response: rule)
        answersDirectly = rule.forcedStatus != nil
        if let status = rule.forcedStatus { statusText = String(status) }
        delayText = rule.delayMilliseconds.map(String.init) ?? ""
        // A real-server rule that rewrites is what the editor-first screen makes.
        rewriteLayout = rule.target == .passthrough && rule.rewrites ? .inline : .separate
        keepResponseAddresses = rule.keepResponseAddresses
        rewriteTab = request.count.total == 0 && count(.response).total > 0 ? .response : .request
        methods = rule.methods
        graphQLNames = rule.graphQLOperations.map(GraphQLOperation.text) ?? ""
        showsGraphQL = rule.graphQLOperations != nil
        name = rule.name
        group = rule.group ?? ""
        note = rule.note ?? ""
        enabled = rule.enabled
        showsAdvanced = RuleOption.allCases.contains { uses($0) && shows($0) }
        settleBodyEditor()
    }

    private static func text(of target: RuleTarget) -> String {
        switch target {
        case .local(let port): "localhost:\(port)"
        case .remote(let origin): origin
        case .passthrough: ""
        }
    }

    private static func text(ofHosts hosts: [String]) -> String { hosts.joined(separator: ", ") }

    /// The methods menu's choice: `method` in or out; none left is every method.
    public mutating func toggle(_ method: RuleMethod) {
        var chosen = methods ?? []
        if chosen.remove(method) == nil { chosen.insert(method) }
        methods = chosen.isEmpty ? nil : chosen
    }

    /// The names a save writes, nil for none: only a field left blank takes
    /// the condition off. A comma alone is a name not typed yet, and reading
    /// it as none would save a rule that takes every request.
    public var readGraphQLNames: Result<Set<String>?, GraphQLNameError> {
        let typed = graphQLNames.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? .success(nil) : GraphQLOperation.parse([typed]).map { $0 }
    }

    /// The kind of target a save writes, so "passthrough" typed in the field
    /// is the real server; the choice itself while the field does not read.
    var readMode: TargetMode { readTarget.map(TargetMode.init) ?? targetMode }

    /// `TargetMode.uses` for the target a save writes and this form's answer choice.
    public func uses(_ option: RuleOption) -> Bool { readMode.uses(option, answersDirectly: answersDirectly) }

    /// What only pxs sets and this target kind applies. The panel has no
    /// field for these; they are kept from the rule the form opened.
    public var setWithPxs: [PxsSetting] {
        uses(.keepResponseAddresses) && keepResponseAddresses ? [.keptAddresses] : []
    }

    /// The one line Advanced shows for `setWithPxs`, or nil when there is none.
    public var setWithPxsNote: String? { Copy.setWithPxs(setWithPxs) }

    /// Shown under the response cookies while the rule sets one: they
    /// outlive the rule, unlike everything else it changes.
    public var responseCookieWarning: String? {
        response.cookies.contains { $0.action == .set && !$0.isBlank } ? Copy.responseCookiesStay : nil
    }

    /// Shown under the real-server choice while the form replaces the request
    /// body with text: the real server gets that text from the signed-in
    /// person, which the target line alone does not say. Read from what is
    /// typed, so switching another rule to the real server shows it too.
    public var passthroughRequestBodyWarning: String? {
        // By the target the save reads, so "passthrough" typed with the other choice counts.
        // A body with no text, typed or left out by an export, has nothing to send.
        // A direct answer sends the server nothing.
        readTarget == .passthrough && !answersDirectly && request.body.replaces && !request.body.text.isEmpty ? Copy.passthroughSendsRequestBody : nil
    }

    /// Shown under the real-server choice: where the request goes.
    public var passthroughNote: String {
        if answersDirectly { return rewriteLayout == .inline ? Copy.directExplained : Copy.directExplainedWithRow }
        return rewriteLayout == .inline ? Copy.passthroughExplained : Copy.passthroughExplainedWithRow
    }

    /// On the response tab of a direct answer with lines that take headers or
    /// cookies out: the answer made here has no server's lines to lose.
    public var unusedDropsNote: String? {
        answersDirectly && (response.headers + response.cookies).contains { $0.action == .drop && !$0.isBlank } ? Copy.directDropsUnused : nil
    }

    /// On the request tab of a direct answer: no request leaves.
    public var unusedRequestNote: String? {
        answersDirectly && request.count.total > 0 ? Copy.directRequestUnused : nil
    }

    /// On the response tab of a direct answer with CORS off.
    public var directNeedsCORSNote: String? {
        answersDirectly && !cors ? Copy.directNeedsCORS : nil
    }

    /// What `side` changes: the editor's rows and body, and on the response
    /// side the direct answer and the delay.
    public func count(_ side: MessageSide) -> RewriteCount {
        var count = rewrite(side).count
        if side == .response {
            count.answersDirectly = answersDirectly
            count.delays = !delayText.trimmingCharacters(in: .whitespaces).isEmpty
        }
        return count
    }

    /// The editor's line on the form: what each side changes, or none.
    public var rewriteSummary: String { Copy.rewriteSummary(request: count(.request), response: count(.response)) }

    public func rewrite(_ side: MessageSide) -> MessageRewrite {
        side == .request ? request : response
    }

    /// The target a save writes: the real server for that choice, else the
    /// field read as `RuleEdits.target` reads it, nil when it does not read.
    /// A choice and a field left as opened are the opened rule's own target: a
    /// hand-written file may spell one that the same text reads as another.
    public var readTarget: RuleTarget? {
        if let base, targetMode == TargetMode(base.target), target.sameBytes(as: Self.text(of: base.target)) { return base.target }
        switch targetMode {
        case .passthrough: return .passthrough
        case .server: return try? RuleEdits.target(target.trimmingCharacters(in: .whitespaces))
        }
    }

    /// The note a save writes: the opened rule's own while its text was left as
    /// opened, since reading it takes off the spaces a hand-written file may give it.
    var readNote: String? {
        let opened = base?.note
        return note.sameBytes(as: opened ?? "") ? opened : RuleBook.normalizedNote(note)
    }

    /// The group a save writes, the opened rule's own as with `readNote`.
    public var readGroup: String? {
        let opened = base?.group
        if group.sameBytes(as: opened ?? "") { return opened }
        let name = RuleGroups.normalizedName(group)
        return name.isEmpty ? nil : name
    }

    /// The regex's hosts a save writes, the opened rule's own as with `readNote`.
    var readHosts: [String] {
        if case .regex(_, let opened, _)? = base?.match, regexHosts.sameBytes(as: Self.text(ofHosts: opened)) { return opened }
        return regexHosts.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
    }

    /// Whether a text field shown for `old` is gone for this form, by a tab,
    /// a choice or a row's action. What such a field was still composing has
    /// to reach the form before the field goes.
    public func hidesFields(shownFor old: RuleForm) -> Bool {
        func actions(_ form: RuleForm) -> [[RewriteAction]] {
            [form.request.headers, form.request.cookies, form.response.headers, form.response.cookies].map { $0.map(\.action) }
        }
        return rewriteTab != old.rewriteTab || targetMode != old.targetMode || useRegex != old.useRegex
            || answersDirectly != old.answersDirectly
            // Folding Advanced takes the group field down.
            || (old.showsAdvanced && !showsAdvanced)
            || request.body.replaces != old.request.body.replaces || response.body.replaces != old.response.body.replaces
            || MessageSide.allCases.contains { editsBodyAsFields($0) != old.editsBodyAsFields($0) || editsBodyAsGraphQL($0) != old.editsBodyAsGraphQL($0) }
            || actions(self) != actions(old)
    }

    /// Whether Advanced's field for `option` holds something set. Headers
    /// are in the editor; path stripping and what pxs alone sets have no field.
    func shows(_ option: RuleOption) -> Bool {
        switch option {
        case .keepHost: keepHost
        case .rewriteOrigin: rewriteOrigin
        case .cors: cors
        case .cacheOff: cacheOff
        case .headers, .stripPath, .responseHeaders, .keepResponseAddresses, .delay, .forcedStatus, .forcedBody: false
        }
    }
}

/// Where the request and response editor sits on the add and edit screens.
public enum RewriteLayout: Equatable, Sendable {
    /// Under the target, with its tabs: the screen for a rule that only changes messages.
    case inline
    /// On a screen of its own, reached from one row of the form.
    case separate
}

public enum FormField: Hashable, Sendable {
    case pattern, target, note, regexHosts, general
    /// The group name under Advanced.
    case group
    /// The GraphQL names under the pattern.
    case graphQL
    /// The pattern, methods and GraphQL names together take requests another rule takes.
    /// Shown under the pattern; kept apart from `.pattern` so a change of
    /// the other two can judge it again without touching the pattern's own errors.
    case match
    /// The request and response editor's sections. `headers` is the request's.
    case headers, cookies, requestBody
    case responseHeaders, responseCookies, responseBody
    /// The direct answer's status and the delay, at the top of the response tab.
    case status, delay

    /// The editor's field for `section` on `side`.
    public static func rewrite(_ section: RewriteSection, _ side: MessageSide) -> FormField {
        switch (section, side) {
        case (.headers, .request): .headers
        case (.cookies, .request): .cookies
        case (.body, .request): .requestBody
        case (.headers, .response): .responseHeaders
        case (.cookies, .response): .responseCookies
        case (.body, .response): .responseBody
        }
    }

    /// The editor tab the field sits on; nil for the form's own fields.
    public var side: MessageSide? {
        switch self {
        case .headers, .cookies, .requestBody: .request
        case .responseHeaders, .responseCookies, .responseBody, .status, .delay: .response
        case .pattern, .graphQL, .target, .note, .regexHosts, .general, .match, .group: nil
        }
    }

    /// The fields of the editor's `side` tab, top to bottom.
    public static func editorFields(_ side: MessageSide) -> [FormField] {
        (side == .response ? [.status, .delay] : []) + RewriteSection.allCases.map { rewrite($0, side) }
    }

    /// The editor's fields, request side first, each side top to bottom.
    public static let rewriteFields: [FormField] = MessageSide.allCases.flatMap { side in RewriteSection.allCases.map { rewrite($0, side) } }
}

public struct FormErrors: Error, Equatable, Sendable {
    public var messages: [FormField: [String]] = [:]
    /// Which kind of rule the `.match` message is about; nil when there is
    /// none, or when it is a duplicate left on its original's pattern.
    public var matchClash: MatchClash?

    public init() {}

    public mutating func add(_ field: FormField, _ message: String) {
        messages[field, default: []].append(message)
    }

    /// The field was edited: what was said about its old text no longer holds.
    public mutating func edited(_ field: FormField) {
        messages[field] = nil
        if field == .pattern {
            messages[.match] = nil
            matchClash = nil
        }
    }

    public var isEmpty: Bool { messages.isEmpty }
    public func of(_ field: FormField) -> [String] { messages[field] ?? [] }

    /// Whether a field on the editor's `side` holds an error.
    public func any(on side: MessageSide) -> Bool {
        messages.contains { $0.key.side == side && !$0.value.isEmpty }
    }

    /// Whether a field outside the editor holds an error.
    public var onForm: Bool {
        messages.contains { $0.key.side == nil && !$0.value.isEmpty }
    }
}

public enum RuleFormCheck {
    /// The rule the form describes, checked by Core together with `others`
    /// (the rest of the saved list), so a duplicate name is caught too.
    /// `project`: the project rules in force, which count toward the body
    /// total as the Controller's save counts them, and nothing else: a
    /// project rule is not in the saved list's match judgment.
    public static func check(_ form: RuleForm, id: String, source: RuleSource, others: [Rule], project: [Rule] = []) -> Result<Rule, FormErrors> {
        var errors = FormErrors()
        let target = form.readTarget
        if target == nil { errors.add(.target, Copy.targetInvalid) }
        let mode = form.readMode
        // Blank rows are left out; a row with something in it but no name is
        // said under its section and left out too, so the save is refused.
        func named(_ rows: [RewriteRow], _ field: FormField) -> (set: [RewriteRow], drop: [String]) {
            let typed = rows.filter { !$0.isBlank }
            if typed.contains(where: { $0.trimmedName.isEmpty }) { errors.add(field, Copy.rewriteNameMissing) }
            let kept = typed.filter { !$0.trimmedName.isEmpty }
            return (kept.filter { $0.action == .set }, kept.filter { $0.action == .drop }.map(\.trimmedName))
        }
        let requestHeaders = named(form.request.headers, .headers)
        let requestCookies = named(form.request.cookies, .cookies)
        let responseHeaders = named(form.response.headers, .responseHeaders)
        let responseCookies = named(form.response.cookies, .responseCookies)
        // One line holds the name and the value, so a name Core reads back as
        // another ("plan=pro" as "plan") would save a cookie nobody typed.
        // Such a row is left out as a nameless one is.
        let responseCookieLines = responseCookies.set.compactMap { row -> String? in
            // The name as typed: Core reads a Set-Cookie line's name without
            // surrounding spaces, and an opened line comes back byte for byte.
            let line = row.name + "=" + row.value
            guard ResponseCookieEdit(add: [line]).addedNames == [row.trimmedName] else {
                errors.add(.responseCookies, Copy.ruleProblem(.responseCookie(row.trimmedName, .nameInvalid)))
                return nil
            }
            return line
        }
        // The real server acts on none of these and the form hides them, so a
        // rule that was there already keeps them for a later change of target.
        let kept = mode == .passthrough && form.base?.target == .passthrough ? form.base : nil
        var operations: Set<String>?
        switch form.readGraphQLNames {
        case .success(let names): operations = names
        case .failure(let problem): errors.add(.graphQL, Copy.ruleProblem(.graphQLOperations(problem)))
        }
        // A placeholder lets the other checks run while the target is wrong. It
        // is another server's, as the target field is: under the real server
        // Core would also refuse options this rule may have.
        let written = target ?? .local(port: 80)
        let delayText = form.delayText.trimmingCharacters(in: .whitespaces)
        let delay = wholeNumber(delayText)
        if delay == nil, !delayText.isEmpty { errors.add(.delay, Copy.delayNotANumber) }
        let status = form.answersDirectly ? wholeNumber(form.statusText.trimmingCharacters(in: .whitespaces)) : nil
        if form.answersDirectly, status == nil { errors.add(.status, Copy.statusNotANumber) }
        func built(stripping: Bool) -> Rule {
            let match: RuleMatch
            let stripping = stripping && (mode.uses(.stripPath) || kept != nil)
            if form.useRegex {
                match = .regex(form.pattern, hosts: form.readHosts, stripPrefix: stripping && !form.stripPrefix.isEmpty ? form.stripPrefix : nil)
            } else {
                match = .pattern(form.pattern, stripPath: stripping && form.strip)
            }
            var rule = form.base ?? Rule(id: id, match: match, target: written)
            rule.id = id
            rule.name = form.name
            rule.note = form.readNote
            rule.enabled = form.enabled
            rule.source = source
            rule.match = match
            rule.target = written
            rule.keepHost = mode.uses(.keepHost) ? form.keepHost : kept?.keepHost ?? false
            rule.rewriteOrigin = mode.uses(.rewriteOrigin) ? form.rewriteOrigin : kept?.rewriteOrigin ?? false
            rule.headers = !mode.uses(.headers) ? [] : requestHeaders.set.map { HeaderSetting(name: $0.trimmedName, value: $0.savedValue) }
            rule.dropHeaders = requestHeaders.drop
            rule.cookies = requestCookies.set.map { CookieSetting(name: $0.trimmedName, value: $0.savedValue) }
            rule.dropCookies = requestCookies.drop
            let requestBody = form.request.body
            rule.replaceRequestBody = !requestBody.replaces ? nil
                : RequestBodySetting(text: requestBody.textMissing && requestBody.text.isEmpty ? nil : requestBody.text)
            rule.cors = form.uses(.cors) && form.cors
            rule.cacheOff = mode.uses(.cacheOff) && form.cacheOff
            rule.responseHeaders = !mode.uses(.responseHeaders) ? [] : responseHeaders.set.map { ResponseHeader(name: $0.trimmedName, value: $0.value) }
            rule.dropResponseHeaders = responseHeaders.drop
            rule.responseCookies = responseCookieLines
            rule.dropResponseCookies = responseCookies.drop
            let body = form.response.body.replaces ? form.response.body.text : nil
            rule.replaceResponseBody = form.answersDirectly ? nil : body
            rule.keepResponseAddresses = mode.uses(.keepResponseAddresses) && form.keepResponseAddresses
            rule.delayMilliseconds = delay
            // A status that does not read stands in as 200, so the body and the
            // rest are still judged as a direct answer's.
            rule.forcedStatus = form.answersDirectly ? status ?? 200 : nil
            rule.forcedBody = form.answersDirectly ? body : nil
            rule.group = form.readGroup
            rule.methods = form.methods
            rule.graphQLOperations = operations
            return rule
        }
        func problems(of rule: Rule) -> [RuleProblem.Reason] {
            RuleBook.saveProblems(in: ConfigFile(rules: others + [rule])).filter { $0.index == others.count }.map(\.reason)
        }
        var rule = built(stripping: true)
        var found = problems(of: rule)
        // The kept stripping no longer fits what was typed, and the panel has
        // no field to fix it in: the rule is saved without it.
        if found.contains(where: { $0 == .stripPathWithoutPath || $0 == .stripPrefixInvalid }) {
            rule = built(stripping: false)
            found = problems(of: rule)
        }
        for reason in found {
            let (field, message) = describe(reason)
            errors.add(field, message)
        }
        if !project.isEmpty, !found.contains(.forcedBodiesTooLarge),
           RuleBook.totalProblems(others + [rule] + project).contains(where: { $0.reason == .forcedBodiesTooLarge }) {
            errors.add(.general, Copy.bodiesTooLargeWithProject)
        }
        // Names that do not read are no names to compare by.
        if errors.of(.graphQL).isEmpty, let clash = clash(form, rule, others: others) {
            errors.add(.match, clash.words)
            errors.matchClash = clash.clash
        }
        return errors.isEmpty ? .success(rule) : .failure(errors)
    }

    /// ASCII digits read as a number; nil for anything else, a sign included.
    private static func wholeNumber(_ text: String) -> Int? {
        !text.isEmpty && text.allSatisfy { $0.isASCII && $0.isNumber } ? Int(text) : nil
    }

    /// `errors`, which a refused save showed, after `old` became `form`: a
    /// field typed in loses what was said about its old text, and every other
    /// error stays only while a save would still say it, so one caused by
    /// another field goes with its cause. A clash takes the words of the
    /// clash there is now. Nothing the save did not say is added.
    public static func edited(_ errors: FormErrors, from old: RuleForm, to form: RuleForm, id: String, source: RuleSource,
                              others: [Rule], project: [Rule] = []) -> FormErrors {
        var errors = errors
        if form.pattern != old.pattern || form.useRegex != old.useRegex { errors.edited(.pattern) }
        if form.graphQLNames != old.graphQLNames { errors.edited(.graphQL) }
        if form.regexHosts != old.regexHosts { errors.edited(.regexHosts) }
        if form.target != old.target || form.targetMode != old.targetMode { errors.edited(.target) }
        if form.note != old.note { errors.edited(.note) }
        if form.group != old.group { errors.edited(.group) }
        if form.statusText != old.statusText || form.answersDirectly != old.answersDirectly { errors.edited(.status) }
        if form.delayText != old.delayText { errors.edited(.delay) }
        guard !errors.isEmpty else { return errors }
        var found = FormErrors()
        if case .failure(let now) = check(form, id: id, source: source, others: others, project: project) { found = now }
        for (field, said) in errors.messages {
            let left = field == .match ? found.of(.match) : said.filter(found.of(field).contains)
            errors.messages[field] = left.isEmpty ? nil : left
        }
        errors.matchClash = errors.of(.match).isEmpty ? nil : found.matchClash
        return errors
    }

    /// The rule the form's match clashes with as `check` judges it now, nil
    /// when none does or the clash is a duplicate's own original pattern.
    public static func matchClash(_ form: RuleForm, id: String, source: RuleSource, others: [Rule]) -> MatchClash? {
        guard case .failure(let found) = check(form, id: id, source: source, others: others) else { return nil }
        return found.matchClash
    }

    /// Whether the form's rule takes requests another rule on its match
    /// takes, as `check` judges it under `.match`.
    public static func clashes(_ form: RuleForm, id: String, source: RuleSource, others: [Rule]) -> Bool {
        guard case .failure(let found) = check(form, id: id, source: source, others: others) else { return false }
        return !found.of(.match).isEmpty
    }

    /// What `RuleEdits.checkClash` would refuse, judged where the Controller
    /// judges it: a duplicate always (it starts on its original's match), an
    /// edit only when `RuleEdits.holdsToClash`. A plain add is not judged.
    static func clash(_ form: RuleForm, _ rule: Rule, others: [Rule]) -> (words: String, clash: MatchClash?)? {
        let before = [form.base, form.known].compactMap(\.self)
        let isSwitched = form.known != nil && form.base?.enabled != rule.enabled
        let judged = form.duplicating != nil || RuleEdits.holdsToClash(rule, from: before, isSwitched: isSwitched)
        guard judged else { return nil }
        // `RuleBook.sameMatch` finds no clash for a rule that fails any check, so
        // a delay or a regex's sites half typed would hide the one there is. The
        // probe has only what it compares; the sites are not among that.
        let match: RuleMatch = switch rule.match {
        case .pattern(let text, _): .pattern(text, stripPath: false)
        case .regex(let source, _, _): .regex(source, hosts: ["example.com"], stripPrefix: nil)
        }
        var probe = Rule(id: rule.id, enabled: rule.enabled, match: match, target: .local(port: 80), group: rule.group,
                         methods: rule.methods, graphQLOperations: rule.graphQLOperations)
        // In another group the copy is judged as any rule there: one address in
        // two groups is what groups are for.
        if let original = form.duplicating, original.group == rule.group, RuleBook.sameMatch(original, probe) {
            return (Copy.duplicateSamePattern, nil)
        }
        // `RuleEdits.clash` passes over the rule's own id; a placeholder id another
        // rule holds would pass over that rule too, so it is judged under one none has.
        while others.contains(where: { $0.id == probe.id }) { probe.id += "+" }
        return RuleEdits.clash(probe, in: others + [probe]).map { (Copy.matchClash($0), $0) }
    }

    public static func describe(_ reason: RuleProblem.Reason) -> (FormField, String) {
        switch reason {
        case .idEmpty, .idDuplicate: (.general, Copy.idProblem)
        case .nameInvalid: (.general, Copy.nameInvalid)
        case .nameDuplicate: (.general, Copy.nameDuplicate)
        case .noteInvalid: (.note, Copy.noteInvalid)
        case .groupInvalid: (.group, Copy.groupInvalid)
        case .pattern(let error): (.pattern, Copy.patternError(error))
        case .regexDoesNotCompile: (.pattern, Copy.regexDoesNotCompile)
        case .graphQLOperations: (.graphQL, Copy.ruleProblem(reason))
        case .regexHostsEmpty: (.regexHosts, Copy.regexHostsEmpty)
        case .regexHost(_, let error): (.regexHosts, Copy.patternError(error))
        case .stripPathWithoutPath: (.pattern, Copy.stripPathWithoutPath)
        case .stripPrefixInvalid: (.general, Copy.stripPrefixInvalid)
        case .localPortOutOfRange: (.target, Copy.localPortOutOfRange)
        case .remoteURLInvalid: (.target, Copy.remoteURLInvalid)
        case .headerNameInvalid(let name): (.headers, Copy.headerNameInvalid(name))
        case .headerForbidden(let name): (.headers, Copy.headerForbidden(name))
        case .headerDuplicate(let name): (.headers, Copy.headerDuplicate(name))
        case .headerValueInvalid(let name): (.headers, Copy.headerValueInvalid(name))
        case .headerValueMissing(let name): (.headers, Copy.headerValueMissing(name))
        case .droppedHeader, .tooMany(.dropHeaders): (.headers, Copy.ruleProblem(reason))
        case .cookie, .cookieHeaderWithCookies, .tooMany(.cookies), .tooMany(.dropCookies): (.cookies, Copy.ruleProblem(reason))
        case .responseHeader, .responseHeadersTooMany, .droppedResponseHeader, .tooMany(.dropResponseHeaders):
            (.responseHeaders, Copy.ruleProblem(reason))
        case .responseCookie, .tooMany(.responseCookies), .tooMany(.dropResponseCookies): (.responseCookies, Copy.ruleProblem(reason))
        // Chosen methods that send no body are fixed in the methods menu as
        // much as in the body.
        case .requestBody(.noMethodSendsBody): (.general, Copy.ruleProblem(reason))
        case .requestBody: (.requestBody, Copy.ruleProblem(reason))
        case .responseBody: (.responseBody, Copy.ruleProblem(reason))
        case .headerClearedByBody(_, let header, _): (header == .request ? .headers : .responseHeaders, Copy.ruleProblem(reason))
        // The header a forced status needs is added among the response headers.
        case .forcedStatusNeedsHeader: (.responseHeaders, Copy.ruleProblem(reason))
        case .forcedStatusNotAllowed: (.status, Copy.ruleProblem(reason))
        case .delayOutOfRange: (.delay, Copy.ruleProblem(reason))
        case .forcedBody: (.responseBody, Copy.ruleProblem(reason))
        // No field of the panel's writes these: a file or pxs does.
        case .responseOptionsOnPassthrough, .methodsEmpty, .forcedBodiesTooLarge: (.general, Copy.ruleProblem(reason))
        }
    }
}
