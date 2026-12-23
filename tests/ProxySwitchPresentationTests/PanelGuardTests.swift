import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// What the form and Settings say before a save or an export would do
/// something the person did not mean: a method change that clashes, a
/// real-server rule that sends a set request body, request values in a file.
@Suite struct PanelGuardTests {
    func onAPI(_ id: String, _ methods: Set<RuleMethod>?, target: RuleTarget = .local(port: 3000), group: String? = nil) -> Rule {
        Rule(id: id, match: .pattern("app.example.com/api", stripPath: false), target: target, group: group, methods: methods)
    }

    func refused(_ form: RuleForm, id: String, others: [Rule]) -> FormErrors? {
        guard case .failure(let errors) = RuleFormCheck.check(form, id: id, source: .app, others: others) else { return nil }
        return errors
    }

    // MARK: Method clashes (the judgment `pxs rules set --method` makes)

    /// Edited to every method, the GET rule would take the POST rule's
    /// requests: refused in the form, under the pattern, as `rules set --no-method` is.
    @Test func anEditWhoseNewMethodsOverlapAnotherRuleIsRefused() throws {
        let reads = onAPI("r", [.GET]), writes = onAPI("w", [.POST])
        var form = RuleForm(rule: reads)
        form.methods = nil
        let errors = try #require(refused(form, id: "r", others: [writes]))
        #expect(!errors.of(.match).isEmpty)
        #expect(errors.of(.general).isEmpty)
        // Methods the other rule does not take are saved.
        form.methods = [.GET, .HEAD]
        #expect(refused(form, id: "r", others: [writes]) == nil)
    }

    /// The form leaves alone what the Controller leaves alone: an edit that
    /// keeps the methods, and a plain add.
    @Test func anEditKeepingItsMethodsAndAPlainAddAreNotJudged() {
        let every = onAPI("e", nil), writes = onAPI("w", [.POST])
        var form = RuleForm(rule: writes)
        form.note = "kept methods"
        #expect(refused(form, id: "w", others: [every]) == nil)
        var added = RuleForm()
        added.pattern = "app.example.com/api"
        added.target = "3000"
        #expect(refused(added, id: "n", others: [every]) == nil)
    }

    /// A duplicate is judged against every rule, not its original alone.
    @Test func aDuplicateMovedOntoAThirdRulesMethodIsRefused() throws {
        let reads = onAPI("r", [.GET]), writes = onAPI("w", [.POST])
        var copy = RuleForm(duplicating: reads)
        copy.toggle(.GET)
        copy.toggle(.POST)
        let errors = try #require(refused(copy, id: "c", others: [reads, writes]))
        #expect(!errors.of(.match).isEmpty)
        copy.toggle(.POST)
        copy.toggle(.PUT)
        #expect(refused(copy, id: "c", others: [reads, writes]) == nil)
    }

    /// An on rule in another group on the same match hides an on edit, as
    /// the Controller judges it.
    @Test func anOnRuleInAnotherGroupIsAClashToo() throws {
        let theirs = onAPI("t", [.POST], group: "qa")
        var form = RuleForm(rule: onAPI("m", [.GET], group: "dev"))
        form.methods = [.POST]
        let errors = try #require(refused(form, id: "m", others: [theirs]))
        #expect(!errors.of(.match).isEmpty)
    }

    /// Choosing methods that no longer overlap takes the clash away before
    /// the next save; a clash that stays is still said, and another field's
    /// error is left as it was.
    @Test func changingTheMethodsJudgesTheClashAgain() throws {
        let original = onAPI("w", [.POST])
        var copy = RuleForm(duplicating: original)
        copy.target = "nowhere"
        let opened = copy
        let errors = try #require(refused(copy, id: "c", others: [original]))
        copy.toggle(.QUERY)
        let still = RuleFormCheck.edited(errors, from: opened, to: copy, id: "c", source: .app, others: [original])
        #expect(!still.of(.match).isEmpty)
        #expect(still.of(.target) == [Copy.targetInvalid])
        copy.toggle(.POST)
        let cleared = RuleFormCheck.edited(errors, from: opened, to: copy, id: "c", source: .app, others: [original])
        #expect(cleared.of(.match).isEmpty)
        #expect(cleared.of(.target) == [Copy.targetInvalid])
    }

    /// The duplicate's message says the methods are a way out too.
    @Test func theDuplicateMessageNamesMethods() {
        #expect(Language.$bound.withValue(.korean) { Copy.duplicateSamePattern }.contains("메서드"))
        #expect(Language.$bound.withValue(.english) { Copy.duplicateSamePattern }.contains("method"))
    }

    // MARK: Real-server rules that send a set request body

    func sendingBody(_ target: RuleTarget) -> Rule {
        var rule = onAPI("b", [.POST], target: target)
        rule.replaceRequestBody = RequestBodySetting(text: "{}")
        return rule
    }

    /// The target line names where requests go and nothing about leaving them as sent.
    @Test func theRealServerLineSaysOnlyWhereRequestsGo() {
        #expect(!Language.$bound.withValue(.korean) { Copy.passthroughExplained }.contains("그대로"))
        #expect(!Language.$bound.withValue(.english) { Copy.passthroughExplained }.contains("as they are"))
    }

    /// Opened, the rule shows the warning and the editor with the body on
    /// the same screen; switched to from another server, it shows the warning too.
    @Test func aSetRequestBodyOnTheRealServerIsWarnedAbout() throws {
        let form = RuleForm(rule: sendingBody(.passthrough))
        #expect(form.rewriteLayout == .inline)
        let korean = try #require(Language.$bound.withValue(.korean) { form.passthroughRequestBodyWarning })
        #expect(korean.contains("요청 본문") && korean.contains("실서버") && korean.contains("로그인"))
        let english = try #require(Language.$bound.withValue(.english) { form.passthroughRequestBodyWarning })
        #expect(english.contains("request body") && english.contains("real server") && english.contains("signed in"))

        var switched = RuleForm(rule: sendingBody(.local(port: 3000)))
        #expect(switched.passthroughRequestBodyWarning == nil)
        switched.targetMode = .passthrough
        #expect(switched.passthroughRequestBodyWarning != nil)
        #expect(RuleForm(rule: onAPI("p", [.POST], target: .passthrough)).passthroughRequestBodyWarning == nil)
    }

    // MARK: Export, totals and missing values

    /// Every request value an export carries is named, and so is what stays.
    @Test func theExportWarningNamesEachRequestValueAndWhatStays() {
        let korean = Language.$bound.withValue(.korean) { [Copy.exportWarningTitle, Copy.exportWarningBody, Copy.exportWithoutValues] }
        #expect(["헤더 값", "쿠키 값", "요청 본문", "응답"].allSatisfy { korean[1].contains($0) })
        #expect(korean[0].contains("요청") && korean[2].contains("요청"))
        let english = Language.$bound.withValue(.english) { [Copy.exportWarningTitle, Copy.exportWarningBody, Copy.exportWithoutValues] }
        #expect(["header values", "cookie values", "request bodies", "response"].allSatisfy { english[1].contains($0) })
        #expect(english[0].contains("Request") && english[2].contains("request"))
    }

    /// The total holds every kind of body, so the message names all three.
    @Test func theTotalMessageNamesEveryKindOfBody() {
        let korean = Language.$bound.withValue(.korean) { Copy.ruleProblem(.forcedBodiesTooLarge) }
        #expect(["규칙 응답", "요청 본문", "응답 본문", "256"].allSatisfy { korean.contains($0) })
        let english = Language.$bound.withValue(.english) { Copy.ruleProblem(.forcedBodiesTooLarge) }
        #expect(["ule response", "request", "response", "256"].allSatisfy { english.contains($0) })
    }

    /// A group that could not be turned on says which values are missing and
    /// where they are filled: the rule's editor, or pxs.
    /// The error is shaped as `Controller.groupError` shapes it: the ids in its detail.
    @Test(arguments: [MissingRequestValue.headerValue, .cookieValue, .requestBody])
    func aGroupMissingValuesSaysWhereToFillThem(_ kind: MissingRequestValue) {
        var rule = onAPI("g", [.POST], group: "g")
        switch kind {
        case .headerValue: rule.headers = [HeaderSetting(name: "Authorization", value: nil)]
        case .cookieValue: rule.cookies = [CookieSetting(name: "session", value: nil)]
        case .requestBody: rule.replaceRequestBody = RequestBodySetting(text: nil)
        }
        #expect(rule.missingRequestValues == [kind])
        let error = ControlError(.invalidRule, "x", detail: .array([.string("g")]))
        let english = Language.$bound.withValue(.english) { Copy.groupFailure(error, rules: [rule]) }
        let korean = Language.$bound.withValue(.korean) { Copy.groupFailure(error, rules: [rule]) }
        switch kind {
        case .headerValue:
            #expect(english.contains("header values") && !english.contains("cookie"))
            #expect(korean.contains("헤더 값") && !korean.contains("쿠키"))
        case .cookieValue:
            #expect(english.contains("cookie values") && !english.contains("header"))
            #expect(korean.contains("쿠키 값") && !korean.contains("헤더"))
        case .requestBody:
            #expect(english.contains("request body") && !english.contains("header"))
            #expect(korean.contains("요청 본문") && !korean.contains("헤더"))
        }
        #expect(english.contains("Modify request and response") && english.contains("pxs rules set"))
        #expect(korean.contains("요청·응답 수정") && korean.contains("pxs rules set"))
        // An invalid-rule error naming no rule that misses a value is worded as any other failure.
        #expect(Copy.groupFailure(ControlError(.invalidRule, "x"), rules: [rule]) == Copy.failure(ControlError(.invalidRule, "x")))
    }

    // MARK: Headers a replaced body takes out

    /// Each header's error sits under the editor section it is set in.
    @Test func aHeaderTheReplacedBodyTakesOutIsRefusedWhereItIsSet() throws {
        var request = sendingBody(.local(port: 3000))
        request.headers = [HeaderSetting(name: "Content-Encoding", value: "gzip")]
        let requestErrors = try #require(refused(RuleForm(rule: request), id: "b", others: []))
        #expect(requestErrors.of(.headers).contains { $0.contains("Content-Encoding") })
        #expect(requestErrors.of(.general).isEmpty)

        var response = onAPI("r", nil)
        response.replaceResponseBody = "{}"
        response.responseHeaders = [ResponseHeader(name: "ETag", value: "\"v1\"")]
        let responseErrors = try #require(refused(RuleForm(rule: response), id: "r", others: []))
        #expect(responseErrors.of(.responseHeaders).contains { $0.contains("ETag") })
        #expect(responseErrors.of(.headers).isEmpty && responseErrors.of(.general).isEmpty)
    }
}
