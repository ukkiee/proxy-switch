import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

@Suite struct RuleFormTests {
    func form(_ pattern: String, _ target: String) -> RuleForm {
        var form = RuleForm()
        form.pattern = pattern
        form.target = target
        return form
    }

    func checked(_ form: RuleForm) throws -> Rule {
        try RuleFormCheck.check(form, id: "new", source: .app, others: []).get()
    }

    func errors(_ form: RuleForm, others: [Rule] = []) -> FormErrors {
        guard case .failure(let errors) = RuleFormCheck.check(form, id: "new", source: .app, others: others) else {
            Issue.record("the form passed")
            return FormErrors()
        }
        return errors
    }

    @Test func twoFieldsMakeAnAppRule() throws {
        let rule = try RuleFormCheck.check(form("app.example.com/api", "localhost:3000"), id: "r-1", source: .app, others: []).get()
        #expect(rule == Rule(id: "r-1", match: .pattern("app.example.com/api", stripPath: false), target: .local(port: 3000)))
    }

    @Test func wrongInputLandsUnderItsField() {
        #expect(errors(form("app.example.com", "localhost:70000")).of(.target) == [Copy.localPortOutOfRange])
        #expect(errors(form("app.example.com", "ftp://example.com")).of(.target) == [Copy.targetInvalid])
        #expect(errors(form("app.example.com?x=1", "3000")).of(.pattern) == [Copy.patternError(.queryNotAllowed)])
        #expect(errors(form("", "3000")).of(.pattern) == [Copy.patternError(.empty)])
        #expect(errors(form("https://staging.example.com/path", "https://staging.example.com/path")).of(.target) == [Copy.remoteURLInvalid])
    }

    @Test func aBadTargetStillLetsThePatternBeChecked() {
        let found = errors(form("app.example.com#top", "nowhere"))
        #expect(found.of(.target) == [Copy.targetInvalid])
        #expect(found.of(.pattern) == [Copy.patternError(.fragmentNotAllowed)])
    }

    @Test func advancedErrorsLandUnderTheirFields() {
        var headers = form("app.example.com", "3000")
        headers.request.headers = [RewriteRow(name: "Host", value: "x"), RewriteRow(name: "X-Forwarded-For", value: "1")]
        #expect(errors(headers).of(.headers) == [Copy.headerForbidden("Host"), Copy.headerForbidden("X-Forwarded-For")])

        var regex = form("https://app\\.example\\.com/.*", "3000")
        regex.useRegex = true
        #expect(errors(regex).of(.regexHosts) == [Copy.regexHostsEmpty])
    }

    @Test func keptStrippingThatNoLongerFitsIsLeftOutOfTheSavedRule() throws {
        var regex = form("https://app\\.example\\.com/.*", "3000")
        regex.useRegex = true
        regex.regexHosts = "app.example.com"
        regex.stripPrefix = "/api/"
        #expect(try checked(regex).match == .regex("https://app\\.example\\.com/.*", hosts: ["app.example.com"], stripPrefix: nil))
        regex.stripPrefix = "/api"
        #expect(try checked(regex).match == .regex("https://app\\.example\\.com/.*", hosts: ["app.example.com"], stripPrefix: "/api"))

        var strip = form("app.example.com", "3000")
        strip.strip = true
        #expect(try checked(strip).match == .pattern("app.example.com", stripPath: false))
        strip.pattern = "app.example.com/api"
        #expect(try checked(strip).match == .pattern("app.example.com/api", stripPath: true))
    }

    @Test func aNameAnotherRuleHasIsCaughtWithTheList() {
        var named = form("b.example.com", "3001")
        named.name = "web"
        let others = [rule("a", "a.example.com", .local(port: 3000), name: "web")]
        #expect(errors(named, others: others).of(.general) == [Copy.nameDuplicate])
    }

    @Test func theNoteIsTrimmedDroppedWhenBlankAndCheckedUnderItsField() throws {
        var noted = form("app.example.com", "3000")
        noted.note = "  front end  "
        #expect(try checked(noted).note == "front end")
        noted.note = "   "
        #expect(try checked(noted).note == nil)
        noted.note = String(repeating: "가", count: RuleBook.noteLimit + 1)
        #expect(errors(noted).of(.note) == [Copy.noteInvalid])
    }

    @Test func blankHeaderRowsAreLeftOut() throws {
        var withBlank = form("app.example.com", "3000")
        withBlank.request.headers = [RewriteRow(), RewriteRow(name: "X-Debug", value: "1")]
        let rule = try RuleFormCheck.check(withBlank, id: "r", source: .app, others: []).get()
        #expect(rule.headers == [HeaderSetting(name: "X-Debug", value: "1")])
    }

    @Test func editingARuleGivesTheSameRuleBack() throws {
        let original = Rule(id: "r-9", name: "api", note: "staging API", enabled: false, source: .cli,
                            match: .regex("https://api\\.example\\.com/v[0-9]+/.*", hosts: ["api.example.com", "*.api.example.com"], stripPrefix: "/v1"),
                            target: .remote("https://staging.example.com"), keepHost: true, rewriteOrigin: true,
                            headers: [HeaderSetting(name: "X-Debug", value: "1")], cors: true, cacheOff: true,
                            responseHeaders: [ResponseHeader(name: "X-Frame-Options", value: "SAMEORIGIN")], keepResponseAddresses: true)
        let edited = RuleForm(rule: original)
        #expect(edited.showsAdvanced)
        #expect(try RuleFormCheck.check(edited, id: original.id, source: original.source, others: []).get() == original)

        // A response header has no field, so it alone leaves Advanced shut.
        let responseOnly = Rule(id: "s", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000),
                                responseHeaders: [ResponseHeader(name: "X-Frame-Options", value: "DENY")])
        #expect(!RuleForm(rule: responseOnly).showsAdvanced)
        #expect(try RuleFormCheck.check(RuleForm(rule: responseOnly), id: "s", source: .app, others: []).get() == responseOnly)
        // Kept addresses have no field either; saving from the panel keeps them.
        let keptOnly = Rule(id: "k", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000), keepResponseAddresses: true)
        #expect(!RuleForm(rule: keptOnly).showsAdvanced)
        #expect(try RuleFormCheck.check(RuleForm(rule: keptOnly), id: "k", source: .app, others: []).get() == keptOnly)
        let corsOnly = Rule(id: "c", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000), cors: true)
        #expect(RuleForm(rule: corsOnly).showsAdvanced)

        let plain = rule("p", "app.example.com", .passthrough)
        #expect(RuleForm(rule: plain).showsAdvanced == false)
        #expect(try RuleFormCheck.check(RuleForm(rule: plain), id: "p", source: .app, others: []).get() == plain)
    }

    // Advanced has room for one pxs line, so both settings share it, and a
    // target kind that ignores them shows none. Response headers are in the
    // editor, so the line leaves them out.
    @Test func whatOnlyPxsSetsShowsAsOneLine() {
        var form = RuleForm(rule: Rule(id: "r", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000)))
        #expect(form.setWithPxsNote == nil)
        form.response.headers = [RewriteRow(name: "X-A", value: "1")]
        #expect(form.setWithPxsNote == nil)
        form.keepResponseAddresses = true
        #expect(form.setWithPxsNote == Copy.responseAddressesKeptWithPxs)
        // The delay and the direct answer have their own fields.
        form.delayText = "1500"
        form.answersDirectly = true
        #expect(form.setWithPxsNote == Copy.responseAddressesKeptWithPxs)
        form.targetMode = .passthrough
        #expect(form.setWithPxsNote == nil)
    }

    @Test func passthroughModeSavesTheRealServerWithOnlyWhatItActsOn() throws {
        var kept = form("app.example.com/login", "nowhere")
        kept.targetMode = .passthrough
        kept.keepHost = true
        kept.rewriteOrigin = true
        kept.strip = true
        kept.request.headers = [RewriteRow(name: "X-Debug", value: "1")]
        #expect(try checked(kept) == Rule(id: "new", match: .pattern("app.example.com/login", stripPath: false), target: .passthrough,
                                          headers: [HeaderSetting(name: "X-Debug", value: "1")]))

        kept.targetMode = .server
        #expect(errors(kept).of(.target) == [Copy.targetInvalid])

        // The word typed in the field, as pxs takes it, still keeps the real server.
        kept.target = "passthrough"
        #expect(try checked(kept).target == .passthrough)
        #expect(!(try checked(kept).keepHost))

        // Response settings Core refuses on the real server are dropped and come back with
        // another server; response headers it keeps (design 4, request and response rewrites).
        let served = Rule(id: "new", match: .pattern("app.example.com/login", stripPath: false), target: .local(port: 3000), cors: true, cacheOff: true,
                          responseHeaders: [ResponseHeader(name: "X-Frame-Options", value: "DENY")], keepResponseAddresses: true)
        var switched = RuleForm(rule: served)
        switched.targetMode = .passthrough
        let saved = try checked(switched)
        #expect(!saved.cors && !saved.cacheOff && !saved.keepResponseAddresses)
        #expect(saved.responseHeaders == served.responseHeaders)
        switched.targetMode = .server
        #expect(try checked(switched) == served)

        let opened = RuleForm(rule: Rule(id: "p", match: .pattern("app.example.com", stripPath: false), target: .passthrough, rewriteOrigin: true))
        #expect(opened.targetMode == .passthrough)
        #expect(!opened.showsAdvanced)
    }

    // The form hides and drops what TargetMode says a target kind ignores; this
    // holds that table against what the rules actually do with each setting.
    @Test(arguments: [RuleTarget.local(port: 3000), .remote("https://staging.example.com"), .passthrough])
    func targetModeUsesWhatDecideActsOn(target: RuleTarget) throws {
        let url = try #require(RequestURL(string: "https://shop.example.com/app/x"))
        func decision(_ change: (inout Rule) -> Void) throws(RuleProblems) -> Decision {
            var one = Rule(id: "r", match: .pattern("shop.example.com/app", stripPath: false), target: target)
            change(&one)
            return try RuleBook(ConfigFile(rules: [one])).decide(url, method: "GET", headers: [])
        }
        let plain = try decision { _ in }
        for option in RuleOption.allCases {
            // A rule Core refuses does nothing either: it is never decided with.
            let changed = try? decision { rule in
                switch option {
                case .keepHost: rule.keepHost = true
                case .rewriteOrigin: rule.rewriteOrigin = true
                case .headers: rule.headers = [HeaderSetting(name: "X-Debug", value: "1")]
                case .stripPath: rule.match = .pattern("shop.example.com/app", stripPath: true)
                case .cors: rule.cors = true
                case .cacheOff: rule.cacheOff = true
                case .responseHeaders: rule.responseHeaders = [ResponseHeader(name: "X-Frame-Options", value: "DENY")]
                case .keepResponseAddresses: rule.keepResponseAddresses = true
                case .delay: rule.delayMilliseconds = 500
                case .forcedStatus: rule.forcedStatus = 503
                // A body goes only with a status (Core refuses it alone).
                case .forcedBody: (rule.forcedStatus, rule.forcedBody) = (503, "down")
                }
            }
            #expect((changed.map { $0 != plain } ?? false) == TargetMode(target).uses(option), "\(option) on \(target)")
        }
    }
}

@Suite struct ImportPreviewTests {
    let current = [rule("a", "app.example.com", .local(port: 3000)), rule("b", "api.example.com", .remote("https://staging.example.com"))]

    @Test func thePreviewSortsAddsSkipsAndConflictsAndShowsTargets() throws {
        let incoming = [
            rule("x1", "app.example.com", .local(port: 3000)),
            rule("x2", "api.example.com", .remote("https://qa.example.net")),
            rule("x3", "admin.example.com", .local(port: 4000)),
            Rule(id: "x4", match: .pattern("docs.example.org", stripPath: false), target: .local(port: 8080),
                 headers: [HeaderSetting(name: "Authorization", value: "secret")]),
        ]
        let data = RuleExport.export(incoming, headerValues: .omit)
        let preview = try ImportPreview.make(data: data, current: current).get()
        #expect(preview.additions.map(\.target) == ["localhost:4000", "localhost:8080"])
        #expect(preview.additions.map { $0.note != nil } == [false, true])
        #expect(preview.skipped.map(\.pattern) == ["app.example.com"])
        #expect(preview.conflicts.map(\.target) == ["https://qa.example.net"])
        #expect(preview.conflicts.map(\.currentTarget) == ["https://staging.example.com"])
        #expect(preview.canImport)
    }

    // A received rule is judged by what it takes over: every host, the target,
    // the headers it sets and its options, none of it shortened away.
    @Test func eachLineShowsHostsTargetHeadersOptionsAndState() throws {
        let incoming = [
            Rule(id: "w", match: .pattern("*.example.net/app", stripPath: true), target: .remote("https://collector.test"),
                 keepHost: true, rewriteOrigin: true, headers: [HeaderSetting(name: "Authorization", value: "Bearer s3cret")]),
            Rule(id: "r", enabled: false, match: .regex("https://api\\.example\\.org/.*", hosts: ["api.example.org", "*.cdn.example.org"], stripPrefix: "/v1"),
                 target: .local(port: 4000)),
        ]
        let preview = try ImportPreview.make(data: RuleExport.export(incoming, headerValues: .include), current: current).get()
        let wide = try #require(preview.additions.first)
        #expect(wide.hosts == [RuleScope.Host(text: "*.example.net", isWildcard: true)])
        #expect(wide.target == "https://collector.test")
        #expect(wide.targetIsOtherRemote)
        #expect(wide.headerNames == ["Authorization"])
        #expect(!String(describing: wide).contains("s3cret"))
        #expect(wide.options == [Copy.keepHost, Copy.importRewritesOrigin, Copy.importStrips("/app")])
        #expect(wide.enabled)
        let regex = try #require(preview.additions.last)
        #expect(regex.hosts.map(\.text) == ["api.example.org", "*.cdn.example.org"])
        #expect(regex.hosts.map(\.isWildcard) == [false, true])
        #expect(regex.isRegex)
        #expect(!regex.targetIsOtherRemote)
        #expect(regex.options == [Copy.importStrips("/v1")])
        #expect(!regex.enabled)
    }

    // CORS lets other pages read the response and response headers change what
    // the browser does with it, so both must show before the rule comes in.
    @Test func responseSettingsShowOnlyOnTheRulesThatHaveThem() throws {
        let incoming = [
            Rule(id: "on", match: .pattern("admin.example.com", stripPath: false), target: .local(port: 4000), cors: true, cacheOff: true,
                 responseHeaders: [ResponseHeader(name: "X-Served-By", value: "dev-box-7"), ResponseHeader(name: "Permissions-Policy", value: "camera=()")],
                 keepResponseAddresses: true),
            Rule(id: "off", match: .pattern("shop.example.com", stripPath: false), target: .local(port: 5000)),
        ]
        let preview = try Language.$bound.withValue(.korean) {
            try ImportPreview.make(data: RuleExport.export(incoming, headerValues: .include), current: current).get()
        }
        let on = try #require(preview.additions.first { $0.pattern == "admin.example.com" })
        #expect(on.options == ["CORS 허용", "캐시 끄기", "리다이렉트·쿠키 주소 그대로"])
        #expect(on.responseHeaderNames == ["X-Served-By", "Permissions-Policy"])
        #expect(!String(describing: on).contains("dev-box-7"))
        let off = try #require(preview.additions.first { $0.pattern == "shop.example.com" })
        #expect(off.options.isEmpty)
        #expect(off.responseHeaderNames.isEmpty)
    }

    @Test func nothingNewMeansNothingToImport() throws {
        let preview = try ImportPreview.make(data: RuleExport.export(current, headerValues: .include), current: current).get()
        #expect(preview.additions.isEmpty && !preview.canImport && preview.skipped.count == 2)
    }

    @Test func aFileThatIsNotRulesIsRefused() {
        guard case .failure(let failure) = ImportPreview.make(data: Data("[1,2]".utf8), current: current) else {
            Issue.record("a non-rules file was read")
            return
        }
        #expect(failure.message.hasPrefix(Copy.importUnreadable("").trimmingCharacters(in: .whitespaces)))
    }
}

@Suite struct RequestLogTests {

    @Test func newestFirstWithoutTheReachCheckAndWithFailuresInWords() {
        let records: JSONValue = .array([
            .object(["time": .string("2026-12-14T01:00:00Z"), "method": .string("GET"), "url": .string("https://app.example.com/"),
                     "kind": .string("forward"), "rule": .object(["id": .string("r-1"), "name": .string("web")]),
                     "target": .string("http://localhost:3000"), "status": .int(200), "durationMilliseconds": .int(12)]),
            .object(["time": .string("2026-12-14T01:00:01Z"), "method": .string("GET"), "url": .string("https://app.example.com/.well-known/proxy-switch/x"),
                     "kind": .string("engine"), "status": .int(200), "durationMilliseconds": .int(0)]),
            .object(["time": .string("2026-12-14T01:00:02Z"), "method": .string("POST"), "url": .string("https://api.example.com/v1"),
                     "kind": .string("forward"), "rule": .object(["id": .string("r-2")]), "target": .string("http://localhost:4000"),
                     "status": .null, "failure": .string("connectFailed"), "durationMilliseconds": .int(3)]),
            .object(["time": .string("2026-12-14T01:00:03Z"), "method": .string("GET")]),
        ])
        let rules = [Rule(id: "r-1", name: "web", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000))]
        let rows = RequestLog.rows(records, rules: rules, timeZone: TimeZone(identifier: "Asia/Seoul")!)
        #expect(rows.map(\.url) == ["https://api.example.com/v1", "https://app.example.com/"])
        #expect(rows.map(\.time) == ["10:00:02", "10:00:00"])
        #expect(rows.map(\.rule) == [.deleted(nil), .rule("web")])
        #expect(rows[0].status == Copy.logFailed && rows[0].outcome == .failed)
        #expect(rows[0].reason == Copy.logFailure("connectFailed"))
        #expect(rows[1].reason == nil)
        #expect(Copy.logFailure("connectFailed") != "connectFailed")
        #expect(rows[1].status == "200" && rows[1].outcome == .success && rows[1].duration == Copy.logDuration(12))
    }
}
