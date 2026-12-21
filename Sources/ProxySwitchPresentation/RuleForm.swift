import Foundation
import ProxySwitchApplication
import ProxySwitchCore

public struct HeaderField: Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var value: String

    public init(id: UUID = UUID(), name: String = "", value: String = "") {
        self.id = id
        self.name = name
        self.value = value
    }
}

/// Where a rule sends what it matches: another server, written in the target
/// field, or the real server the request was going to.
public enum TargetMode: Equatable, Sendable {
    case server, passthrough

    public init(_ target: RuleTarget) {
        self = target == .passthrough ? .passthrough : .server
    }

    /// Whether a rule with this kind of target acts on `option`, as
    /// `RuleBook.decide` reads the rule. The form hides and saves without what
    /// it does not act on.
    public func uses(_ option: RuleOption) -> Bool {
        switch (self, option) {
        case (.server, _): true
        case (.passthrough, .headers), (.passthrough, .responseHeaders): true
        // A passthrough's plan keeps Host, Origin, Referer and the path as sent.
        case (.passthrough, .keepHost), (.passthrough, .rewriteOrigin), (.passthrough, .stripPath): false
        // Core refuses these on a passthrough rule: they would open the real
        // server's answer to other origins or make one up.
        case (.passthrough, .cors), (.passthrough, .cacheOff), (.passthrough, .keepResponseAddresses),
             (.passthrough, .delay), (.passthrough, .forcedStatus), (.passthrough, .forcedBody): false
        }
    }
}

/// The settings a rule carries beside its match and target.
public enum RuleOption: CaseIterable, Sendable {
    case keepHost, rewriteOrigin, headers
    /// Set with pxs: `stripPath` or `stripPrefix`.
    case stripPath
    case cors, cacheOff
    /// Set with pxs only.
    case responseHeaders
    /// Set with pxs only: `Rule.keepResponseAddresses`.
    case keepResponseAddresses
    /// Set with pxs only: `Rule.delayMilliseconds`.
    case delay
    /// Set with pxs only: `Rule.forcedStatus`.
    case forcedStatus
    /// Set with pxs only: `Rule.forcedBody`.
    case forcedBody
}

/// One thing only pxs sets, as the Advanced line names it (`Copy.setWithPxs`).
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
    case delay(milliseconds: Int)
    case forcedStatus(Int)
    case forcedBody(bytes: Int)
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
    /// keeps what the rule being edited has while it still applies (`RuleFormCheck`).
    public var strip = false
    public var stripPrefix = ""
    public var keepHost = false
    public var rewriteOrigin = false
    public var headers: [HeaderField] = []
    public var cors = false
    public var cacheOff = false
    /// Set with pxs; the panel only says how many there are and keeps them
    /// while the target kind applies them.
    public var responseHeaders: [ResponseHeader] = []
    /// Set with pxs, like `responseHeaders`: the panel only says it is on and
    /// keeps it while the target kind applies it.
    public var keepResponseAddresses = false
    /// Set with pxs, like `responseHeaders`.
    public var delayMilliseconds: Int?
    /// Set with pxs, like `responseHeaders`.
    public var forcedStatus: Int?
    /// Set with pxs, like `responseHeaders`.
    public var forcedBody: String?
    /// `Rule.methods`: nil takes every method. `toggle(_:)` never leaves an
    /// empty set, which Core refuses (`methodsEmpty`).
    public var methods: Set<RuleMethod>?
    /// Kept from the rule being edited; the panel has no name field.
    public var name: String?
    /// Kept from the rule being edited; groups are set with pxs.
    public var group: String?
    public var enabled = true
    /// The rule the form was filled from. The saved rule starts as a copy of
    /// it, so what the form has no field for is kept as it is: the request
    /// and response rewrites, which pxs alone sets, are read from here.
    public var base: Rule?
    /// The rule this form duplicates. Saving on its pattern is refused: the
    /// copy would sit behind it on the same requests.
    public var duplicating: Rule?

    public init() {}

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
            regexHosts = hosts.joined(separator: ", ")
            stripPrefix = prefix ?? ""
        }
        targetMode = TargetMode(rule.target)
        target = switch rule.target {
        case .local(let port): "localhost:\(port)"
        case .remote(let origin): origin
        case .passthrough: ""
        }
        keepHost = rule.keepHost
        rewriteOrigin = rule.rewriteOrigin
        headers = rule.headers.map { HeaderField(name: $0.name, value: $0.value ?? "") }
        cors = rule.cors
        cacheOff = rule.cacheOff
        responseHeaders = rule.responseHeaders
        keepResponseAddresses = rule.keepResponseAddresses
        delayMilliseconds = rule.delayMilliseconds
        forcedStatus = rule.forcedStatus
        forcedBody = rule.forcedBody
        methods = rule.methods
        name = rule.name
        group = rule.group
        note = rule.note ?? ""
        enabled = rule.enabled
        // Open too for response cookies, whose warning lives in Advanced, and
        // for a real-server rule's request body, which the line there names.
        showsAdvanced = RuleOption.allCases.contains { targetMode.uses($0) && shows($0) } || !rule.responseCookies.isEmpty
            || (targetMode == .passthrough && rule.replaceRequestBody != nil)
    }

    /// The methods menu's choice: `method` in or out; none left is every method.
    public mutating func toggle(_ method: RuleMethod) {
        var chosen = methods ?? []
        if chosen.remove(method) == nil { chosen.insert(method) }
        methods = chosen.isEmpty ? nil : chosen
    }

    /// What only pxs sets and this target kind applies, request side first.
    /// The rewrites apply to every target kind.
    public var setWithPxs: [PxsSetting] {
        var settings: [PxsSetting] = []
        let kept = base
        if let kept {
            if !kept.dropHeaders.isEmpty { settings.append(.droppedHeaders(kept.dropHeaders.count)) }
            if !kept.cookies.isEmpty { settings.append(.requestCookies(kept.cookies.count)) }
            if !kept.dropCookies.isEmpty { settings.append(.droppedCookies(kept.dropCookies.count)) }
            if let body = kept.replaceRequestBody { settings.append(.requestBody(bytes: body.text?.utf8.count)) }
        }
        if targetMode.uses(.responseHeaders), !responseHeaders.isEmpty { settings.append(.responseHeaders(responseHeaders.count)) }
        if let kept {
            if !kept.dropResponseHeaders.isEmpty { settings.append(.droppedResponseHeaders(kept.dropResponseHeaders.count)) }
            if !kept.responseCookies.isEmpty { settings.append(.responseCookies(kept.responseCookies.count)) }
            if !kept.dropResponseCookies.isEmpty { settings.append(.droppedResponseCookies(kept.dropResponseCookies.count)) }
        }
        if targetMode.uses(.keepResponseAddresses), keepResponseAddresses { settings.append(.keptAddresses) }
        if targetMode.uses(.delay), let delayMilliseconds { settings.append(.delay(milliseconds: delayMilliseconds)) }
        if targetMode.uses(.forcedStatus), let forcedStatus { settings.append(.forcedStatus(forcedStatus)) }
        if targetMode.uses(.forcedBody), let forcedBody { settings.append(.forcedBody(bytes: forcedBody.utf8.count)) }
        if let body = kept?.replaceResponseBody { settings.append(.responseBody(bytes: body.utf8.count)) }
        return settings
    }

    /// The one line Advanced shows for `setWithPxs`, or nil when there is none.
    public var setWithPxsNote: String? { Copy.setWithPxs(setWithPxs) }

    /// Shown under that line while the rule sets response cookies: they
    /// outlive the rule, unlike everything else it changes.
    public var responseCookieWarning: String? {
        base?.responseCookies.isEmpty == false ? Copy.responseCookiesStay : nil
    }

    /// Shown under the real-server choice while the rule replaces the request
    /// body: the real server gets that text from the signed-in person, which
    /// the target line alone does not say. Read from the choice, so switching
    /// another rule to the real server shows it too.
    public var passthroughRequestBodyWarning: String? {
        // By the target the save reads, so "passthrough" typed with the other choice counts.
        // A body an export left without its text has nothing to send.
        readTarget == .passthrough && base?.replaceRequestBody?.text != nil ? Copy.passthroughSendsRequestBody : nil
    }

    /// The target a save writes: the real server for that choice, else the
    /// field read as `RuleEdits.target` reads it, nil when it does not read.
    public var readTarget: RuleTarget? {
        switch targetMode {
        case .passthrough: return .passthrough
        case .server: return try? RuleEdits.target(target.trimmingCharacters(in: .whitespaces))
        }
    }

    /// Whether the panel's field for `option` holds something set. Path
    /// stripping, response headers and kept addresses have no field.
    func shows(_ option: RuleOption) -> Bool {
        switch option {
        case .keepHost: keepHost
        case .rewriteOrigin: rewriteOrigin
        case .headers: !headers.isEmpty
        case .cors: cors
        case .cacheOff: cacheOff
        case .stripPath, .responseHeaders, .keepResponseAddresses, .delay, .forcedStatus, .forcedBody: false
        }
    }
}

public enum FormField: Hashable, Sendable {
    case pattern, target, note, regexHosts, headers, general
    /// The pattern and methods together take requests another rule takes.
    /// Shown under the pattern; kept apart from `.pattern` so a change of
    /// methods can judge it again without touching the pattern's own errors.
    case match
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

    /// The field was edited: what was said about its old text no longer
    /// holds, nor does anything said about the form as a whole.
    public mutating func edited(_ field: FormField) {
        messages[field] = nil
        messages[.general] = nil
        if field == .pattern {
            messages[.match] = nil
            matchClash = nil
        }
    }

    public var isEmpty: Bool { messages.isEmpty }
    public func of(_ field: FormField) -> [String] { messages[field] ?? [] }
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
        // By the target as read, so "passthrough" typed in the field counts too.
        let mode = target.map(TargetMode.init) ?? form.targetMode
        let headers = !mode.uses(.headers) ? [] : form.headers
            .filter { !($0.name.isEmpty && $0.value.isEmpty) }
            .map { HeaderSetting(name: $0.name.trimmingCharacters(in: .whitespaces), value: $0.value) }
        func built(stripping: Bool) -> Rule {
            let match: RuleMatch
            let stripping = stripping && mode.uses(.stripPath)
            if form.useRegex {
                let hosts = form.regexHosts.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
                let prefix = form.stripPrefix.trimmingCharacters(in: .whitespaces)
                match = .regex(form.pattern, hosts: hosts, stripPrefix: stripping && !prefix.isEmpty ? prefix : nil)
            } else {
                match = .pattern(form.pattern, stripPath: stripping && form.strip)
            }
            // A placeholder target lets the other checks run while the target is wrong.
            var rule = form.base ?? Rule(id: id, match: match, target: .passthrough)
            rule.id = id
            rule.name = form.name
            rule.note = RuleBook.normalizedNote(form.note)
            rule.enabled = form.enabled
            rule.source = source
            rule.match = match
            rule.target = target ?? .passthrough
            rule.keepHost = mode.uses(.keepHost) && form.keepHost
            rule.rewriteOrigin = mode.uses(.rewriteOrigin) && form.rewriteOrigin
            rule.headers = headers
            rule.cors = mode.uses(.cors) && form.cors
            rule.cacheOff = mode.uses(.cacheOff) && form.cacheOff
            rule.responseHeaders = mode.uses(.responseHeaders) ? form.responseHeaders : []
            rule.keepResponseAddresses = mode.uses(.keepResponseAddresses) && form.keepResponseAddresses
            rule.delayMilliseconds = mode.uses(.delay) ? form.delayMilliseconds : nil
            rule.forcedStatus = mode.uses(.forcedStatus) ? form.forcedStatus : nil
            rule.forcedBody = mode.uses(.forcedBody) ? form.forcedBody : nil
            rule.group = form.group
            rule.methods = form.methods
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
        if let clash = clash(form, rule, others: others) {
            errors.add(.match, clash.words)
            errors.matchClash = clash.clash
        }
        return errors.isEmpty ? .success(rule) : .failure(errors)
    }

    /// `errors` after the methods menu changed `form`: what was said about
    /// the match is judged again, and the rest stays as it was until the next save.
    public static func methodsChanged(_ errors: FormErrors, form: RuleForm, id: String, source: RuleSource, others: [Rule]) -> FormErrors {
        var errors = errors
        errors.messages[.general] = nil
        guard !errors.of(.match).isEmpty else { return errors }
        errors.messages[.match] = nil
        errors.matchClash = nil
        if case .failure(let found) = check(form, id: id, source: source, others: others), !found.of(.match).isEmpty {
            errors.messages[.match] = found.of(.match)
            errors.matchClash = found.matchClash
        }
        return errors
    }

    /// The rule the form's match clashes with as `check` judges it now, nil
    /// when none does or the clash is a duplicate's own original pattern.
    public static func matchClash(_ form: RuleForm, id: String, source: RuleSource, others: [Rule]) -> MatchClash? {
        guard case .failure(let found) = check(form, id: id, source: source, others: others) else { return nil }
        return found.matchClash
    }

    /// Whether the form's rule takes a method another rule on its match
    /// takes, as `check` judges it under `.match`.
    public static func clashes(_ form: RuleForm, id: String, source: RuleSource, others: [Rule]) -> Bool {
        guard case .failure(let found) = check(form, id: id, source: source, others: others) else { return false }
        return !found.of(.match).isEmpty
    }

    /// What `RuleEdits.checkClash` would refuse, judged where the Controller
    /// judges it: a duplicate always (it starts on its original's match), an
    /// edit only when its methods changed. A plain add and an edit that keeps
    /// the methods are saved as `pxs` would not check them either.
    static func clash(_ form: RuleForm, _ rule: Rule, others: [Rule]) -> (words: String, clash: MatchClash?)? {
        let judged = form.duplicating != nil || (form.base.map { $0.methods != form.methods } ?? false)
        guard judged else { return nil }
        if let original = form.duplicating, RuleBook.sameMatch(original, rule) { return (Copy.duplicateSamePattern, nil) }
        // `RuleEdits.clash` passes over the rule's own id; a placeholder id another
        // rule holds would pass over that rule too, so it is judged under one none has.
        var probe = rule
        while others.contains(where: { $0.id == probe.id }) { probe.id += "+" }
        return RuleEdits.clash(probe, in: others + [probe]).map { (Copy.matchClash($0), $0) }
    }

    public static func describe(_ reason: RuleProblem.Reason) -> (FormField, String) {
        switch reason {
        case .idEmpty, .idDuplicate: (.general, Copy.idProblem)
        case .nameInvalid: (.general, Copy.nameInvalid)
        case .nameDuplicate: (.general, Copy.nameDuplicate)
        case .noteInvalid: (.note, Copy.noteInvalid)
        case .groupInvalid: (.general, Copy.groupInvalid)
        case .pattern(let error): (.pattern, Copy.patternError(error))
        case .regexDoesNotCompile: (.pattern, Copy.regexDoesNotCompile)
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
        // The panel has no fields for these; they come from pxs or a file.
        case .responseHeader, .responseHeadersTooMany, .responseOptionsOnPassthrough, .delayOutOfRange, .forcedStatusNotAllowed,
             .forcedStatusNeedsHeader, .forcedBody, .methodsEmpty, .forcedBodiesTooLarge, .droppedHeader, .droppedResponseHeader, .cookie,
             .responseCookie, .tooMany, .cookieHeaderWithCookies, .requestBody, .responseBody: (.general, Copy.ruleProblem(reason))
        // A request header is in the form's header rows; a response header is set with pxs.
        case .headerClearedByBody(_, let header, _): (header == .request ? .headers : .general, Copy.ruleProblem(reason))
        }
    }
}
