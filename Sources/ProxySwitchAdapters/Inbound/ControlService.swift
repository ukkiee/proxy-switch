import Foundation
import ProxySwitchApplication
import ProxySwitchCore

/// Turns socket requests into Controller calls. Each command reads exactly
/// its arguments; any other key is refused.
public struct ControlService: Sendable {
    public let controller: Controller

    public init(controller: Controller) {
        self.controller = controller
    }

    public static let commands: [String] = [
        "status", "on", "off", "restore", "map", "unmap", "rules.list", "rules.enable", "rules.disable", "rules.move", "rules.set", "rules.copy",
        "log", "log.clear", "doctor", "export", "import", "groups.list", "groups.use", "groups.off", "phone.on", "phone.off", "phone.status",
        "test",
    ]

    public func handle(_ request: ControlRequest) async -> ControlResponse {
        do {
            return .success(try await dispatch(request))
        } catch {
            return .failure(error)
        }
    }

    private func dispatch(_ request: ControlRequest) async throws(ControlError) -> JSONValue {
        var arguments = ArgumentReader(request.arguments)
        switch request.command {
        case "status":
            try arguments.finish()
            return await controller.currentStatus().json
        case "on":
            let path = try arguments.string("projectPath")
            let contents = try arguments.string("projectContents")
            var allowed = Set<ProjectConsent>()
            for consent in ProjectConsent.allCases where try arguments.bool(consent.argument) == true { allowed.insert(consent) }
            try arguments.finish()
            var project: ProjectRules?
            switch (path, contents) {
            case (nil, nil): break
            case (let path?, let contents?):
                let rules = try ProjectRules.projectRules(path: path, contents: contents)
                try ProjectRules.checkConsent(rules, allowed: allowed)
                project = rules
            default: throw ControlError(.usage, "projectPath and projectContents go together")
            }
            let status = try await controller.turnOn(project: project).get()
            var result = status.json
            // The project rules in force, also when an earlier `on --config` set them.
            if let active = status.projectRules, case .object(var object) = result {
                object["projectScopes"] = .array(active.rules.map(RuleScopeText.json))
                result = .object(object)
            }
            return result
        case "off":
            try arguments.finish()
            let summary = try await controller.turnOff().get()
            return .object(["restore": summary.json, "status": await controller.status().json])
        case "restore":
            try arguments.finish()
            let summary = try await controller.restore().get()
            guard summary.isComplete else { throw RestoreSummary.restoreFailure(summary) }
            return .object(["restore": summary.json])
        case "map":
            var map = MapRequest(pattern: try arguments.requiredString("pattern"), target: try arguments.requiredString("target"))
            map.name = try arguments.string("name")
            map.note = try arguments.string("note")
            map.regex = try arguments.bool("regex") ?? false
            map.hosts = try arguments.strings("hosts") ?? []
            map.strip = try arguments.bool("strip") ?? false
            map.stripPrefix = try arguments.string("stripPrefix")
            map.keepHost = try arguments.bool("keepHost") ?? false
            map.rewriteOrigin = try arguments.bool("rewriteOrigin") ?? false
            map.headers = try (arguments.strings("headers") ?? []).map(Self.header)
            map.cors = try arguments.bool("cors") ?? false
            map.cacheOff = try arguments.bool("cacheOff") ?? false
            map.responseHeaders = try (arguments.strings("responseHeaders") ?? []).map(Self.responseHeader)
            map.keepResponseAddresses = try arguments.bool("keepResponseAddresses") ?? false
            map.delayMilliseconds = try arguments.int("delayMilliseconds")
            map.forcedStatus = try arguments.int("forcedStatus")
            map.forcedBody = try arguments.string("forcedBody")
            map.group = try arguments.string("group")
            map.methods = try arguments.strings("methods").map(Self.methods)
            map.graphQLOperations = try arguments.strings(Self.graphQLKey).map(Self.graphQLOperations)
            let lists = try Self.rewriteLists(&arguments, clearing: false)
            map.dropHeaders = lists[.dropHeaders] ?? []
            map.dropResponseHeaders = lists[.dropResponseHeaders] ?? []
            map.cookies = try (lists[.cookies] ?? []).map(Self.cookie)
            map.dropCookies = lists[.dropCookies] ?? []
            map.responseCookies = lists[.responseCookies] ?? []
            map.dropResponseCookies = lists[.dropResponseCookies] ?? []
            map.replaceRequestBody = try arguments.string("replaceRequestBody")
            map.replaceResponseBody = try arguments.string("replaceResponseBody")
            try arguments.finish()
            let (rule, outcome, status) = try await controller.map(map).get()
            return .object(["outcome": .string(outcome.rawValue), "rule": JSONValue(encoding: rule), "status": status.json])
        case "unmap":
            let reference = try arguments.requiredString("rule")
            try arguments.finish()
            let removed = try await controller.unmap(reference).get()
            return .object(["removed": JSONValue(encoding: removed), "status": await controller.status().json])
        case "rules.list":
            try arguments.finish()
            let status = await controller.status()
            let (hitsState, hits) = Self.hitsJSON(await controller.ruleHits(), rules: status.rules + (status.projectRules?.rules ?? []))
            return .object(["rules": .array(status.rules.map { JSONValue(encoding: $0) }),
                            "projectRules": status.json["projectRules"] ?? .null, "hitsState": .string(hitsState), "hits": hits])
        case "rules.enable", "rules.disable":
            let reference = try arguments.requiredString("rule")
            try arguments.finish()
            return .object(["rule": JSONValue(encoding: try await controller.setEnabled(reference, request.command == "rules.enable").get())])
        case "rules.move":
            let reference = try arguments.requiredString("rule")
            guard let position = try arguments.int("position") else { throw ControlError(.usage, "position is required") }
            try arguments.finish()
            return .object(["rules": .array(try await controller.move(reference, to: position).get().map { JSONValue(encoding: $0) })])
        case "rules.set":
            let reference = try arguments.requiredString("rule")
            var change = RuleUpdate()
            change.target = try arguments.string("target")
            if let name = try arguments.string("name") { change.name = .some(name) }
            if try arguments.bool("clearName") == true {
                guard change.name == nil else { throw ControlError(.usage, "name and clearName together") }
                change.name = .some(nil)
            }
            if let note = try arguments.string("note") { change.note = .some(note) }
            if try arguments.bool("clearNote") == true {
                guard change.note == nil else { throw ControlError(.usage, "note and clearNote together") }
                change.note = .some(nil)
            }
            change.strip = try arguments.bool("strip")
            change.keepHost = try arguments.bool("keepHost")
            change.rewriteOrigin = try arguments.bool("rewriteOrigin")
            if let headers = try arguments.strings("headers") { change.headers = try headers.map(Self.header) }
            if try arguments.bool("clearHeaders") == true {
                guard change.headers == nil else { throw ControlError(.usage, "headers and clearHeaders together") }
                change.headers = []
            }
            change.cors = try arguments.bool("cors")
            change.cacheOff = try arguments.bool("cacheOff")
            change.keepResponseAddresses = try arguments.bool("keepResponseAddresses")
            if let delay = try arguments.int("delayMilliseconds") { change.delayMilliseconds = .some(delay) }
            if try arguments.bool("clearDelay") == true {
                guard change.delayMilliseconds == nil else { throw ControlError(.usage, "delayMilliseconds and clearDelay together") }
                change.delayMilliseconds = .some(nil)
            }
            if let status = try arguments.int("forcedStatus") { change.forcedStatus = .some(status) }
            if try arguments.bool("clearForcedStatus") == true {
                guard change.forcedStatus == nil else { throw ControlError(.usage, "forcedStatus and clearForcedStatus together") }
                change.forcedStatus = .some(nil)
            }
            if let body = try arguments.string("forcedBody") { change.forcedBody = .some(body) }
            if try arguments.bool("clearForcedBody") == true {
                guard change.forcedBody == nil else { throw ControlError(.usage, "forcedBody and clearForcedBody together") }
                change.forcedBody = .some(nil)
            }
            if let group = try arguments.string("group") { change.group = .some(group) }
            if try arguments.bool("clearGroup") == true {
                guard change.group == nil else { throw ControlError(.usage, "group and clearGroup together") }
                change.group = .some(nil)
            }
            if let methods = try arguments.strings("methods") { change.methods = .some(try Self.methods(methods)) }
            if try arguments.bool("clearMethods") == true {
                guard change.methods == nil else { throw ControlError(.usage, "methods and clearMethods together") }
                change.methods = .some(nil)
            }
            if let names = try arguments.strings(Self.graphQLKey) { change.graphQLOperations = .some(try Self.graphQLOperations(names)) }
            if try arguments.bool(Self.clearArgument(Self.graphQLKey)) == true {
                guard change.graphQLOperations == nil else {
                    throw ControlError(.usage, "\(Self.graphQLKey) and \(Self.clearArgument(Self.graphQLKey)) together")
                }
                change.graphQLOperations = .some(nil)
            }
            if let headers = try arguments.strings("responseHeaders") { change.responseHeaders = try headers.map(Self.responseHeader) }
            if try arguments.bool("clearResponseHeaders") == true {
                guard change.responseHeaders == nil else { throw ControlError(.usage, "responseHeaders and clearResponseHeaders together") }
                change.responseHeaders = []
            }
            let lists = try Self.rewriteLists(&arguments, clearing: true)
            change.dropHeaders = lists[.dropHeaders]
            change.dropResponseHeaders = lists[.dropResponseHeaders]
            change.cookies = try lists[.cookies].map { cookies throws(ControlError) in try cookies.map(Self.cookie) }
            change.dropCookies = lists[.dropCookies]
            change.responseCookies = lists[.responseCookies]
            change.dropResponseCookies = lists[.dropResponseCookies]
            change.replaceRequestBody = try Self.replacement("replaceRequestBody", &arguments)
            change.replaceResponseBody = try Self.replacement("replaceResponseBody", &arguments)
            try arguments.finish()
            guard change != RuleUpdate() else { throw ControlError(.usage, "rules set needs at least one change") }
            return .object(["rule": JSONValue(encoding: try await controller.update(reference, change).get())])
        case "rules.copy":
            let reference = try arguments.requiredString("rule")
            let pattern = try arguments.requiredString("pattern")
            let name = try arguments.string("name")
            let methods = try arguments.strings("methods").map(Self.methods)
            let operations = try arguments.strings(Self.graphQLKey).map(Self.graphQLOperations)
            try arguments.finish()
            return .object(["rule": JSONValue(encoding: try await controller.copy(reference, pattern: pattern, name: name, methods: methods,
                                                                                  graphQLOperations: operations).get())])
        case "groups.list":
            try arguments.finish()
            return .object(["groups": .array(RuleGroups.groups(await controller.status().rules).map(Self.groupJSON))])
        case "groups.use", "groups.off":
            let name = try arguments.requiredString("group")
            try arguments.finish()
            let group = request.command == "groups.use" ? await controller.useGroup(name) : await controller.groupOff(name)
            return .object(["group": Self.groupJSON(try group.get()), "rules": .array(await controller.status().rules.map { JSONValue(encoding: $0) })])
        case "phone.on":
            let port = try arguments.int("port")
            try arguments.finish()
            return .object(["phone": try await controller.phoneOn(port: port).get().json])
        case "phone.off":
            try arguments.finish()
            try await controller.phoneOff().get()
            return .object(["phone": .null])
        case "phone.status":
            try arguments.finish()
            await controller.refreshPhone()
            let status = await controller.status()
            return .object(["phone": status.phone?.json ?? .null, "phoneEnded": status.phoneEnded.map { .string($0.rawValue) } ?? .null,
                            "power": .string(status.power.rawValue)])
        case "test":
            let url = try Self.address(try arguments.requiredString("url"))
            let method = try Self.method(try arguments.string("method"))
            let preflight = try arguments.bool("preflight") ?? false
            let operation = try arguments.string("graphqlOperation").map(Self.graphQLOperation)
            let path = try arguments.string("projectPath")
            let contents = try arguments.string("projectContents")
            try arguments.finish()
            var project: ProjectRules?
            switch (path, contents) {
            case (nil, nil): break
            // No consent asked: a test sends nothing anywhere.
            case (let path?, let contents?): project = try ProjectRules.projectRules(path: path, contents: contents)
            default: throw ControlError(.usage, "projectPath and projectContents go together")
            }
            return Self.addressTestJSON(try await controller.testAddress(url, method: method, preflight: preflight, graphQL: operation, project: project).get())
        case "log":
            try arguments.finish()
            return .object(["requests": try await controller.recentRequests().get()])
        case "log.clear":
            try arguments.finish()
            try await controller.clearRecentRequests().get()
            return .object(["cleared": .bool(true)])
        case "doctor":
            try arguments.finish()
            return await controller.doctor()
        case "export":
            let omit = try arguments.bool("omitHeaderValues") ?? false
            try arguments.finish()
            let (data, carries) = await controller.exportRules(omitHeaderValues: omit)
            return .object(["file": .string(String(decoding: data, as: UTF8.self)), "carriesHeaderValues": .bool(carries && !omit)])
        case "import":
            let contents = try arguments.requiredString("contents")
            let replace = try arguments.bool("replace") ?? false
            let apply = try arguments.bool("apply") ?? false
            try arguments.finish()
            let plan = try await controller.importRules(Data(contents.utf8), replace: replace, apply: apply).get()
            return Self.importJSON([
                "applied": .bool(apply),
                "added": .array(plan.additions.map(RuleScopeText.json)),
                "duplicates": .array(plan.duplicates.map(RuleScopeText.json)),
                "conflicts": .array(plan.conflicts.map {
                    .object(["incoming": RuleScopeText.json($0.incoming), "existing": RuleScopeText.json($0.existing), "reason": .string("\($0.reason)")])
                }),
                "needHeaderValues": .array(plan.needHeaderValues.map(JSONValue.string)),
                "removed": .array(plan.removed.map(RuleScopeText.json)),
            ], shadowed: plan.shadowed)
        default:
            throw ControlError(.usage, "unknown command", detail: .object(["command": .string(request.command),
                                                                          "known": .array(Self.commands.map(JSONValue.string))]))
        }
    }

    /// `hitsState` is "counting", "off" (routing is off: nothing is counted)
    /// or "unreadable"; `hits` holds every rule by id while counting, a rule
    /// with no request as count 0 and lastAt null, and is null otherwise.
    static func hitsJSON(_ reading: Result<RuleHitsReading, ControlError>, rules: [Rule]) -> (String, JSONValue) {
        switch reading {
        case .success(.off):
            return ("off", .null)
        case .failure:
            return ("unreadable", .null)
        case .success(.counting(let hits)):
            var entries: [String: JSONValue] = [:]
            for rule in rules {
                let hit = hits[rule.id]
                entries[rule.id] = .object(["count": .int(hit?.count ?? 0),
                                            "lastAt": hit.map { .string($0.lastAt.formatted(.iso8601)) } ?? .null])
            }
            return ("counting", .object(entries))
        }
    }

    static func groupJSON(_ group: RuleGroups.Group) -> JSONValue {
        .object(["name": .string(group.name), "state": .string(group.state.rawValue),
                 "rules": .int(group.ruleCount), "enabled": .int(group.enabledCount)])
    }

    /// "Name=value"; the name is everything before the first "=".
    static func header(_ text: String) throws(ControlError) -> HeaderSetting {
        guard let equals = text.firstIndex(of: "="), equals != text.startIndex else {
            throw ControlError(.usage, "a header is Name=value", detail: .string(text))
        }
        return HeaderSetting(name: String(text[..<equals]), value: String(text[text.index(after: equals)...]))
    }

    /// The `rules.set` argument that takes off what `key` sets: "clear"
    /// and the key, as "clearDropHeaders" for "dropHeaders".
    public static func clearArgument(_ key: String) -> String {
        "clear" + key.prefix(1).uppercased() + key.dropFirst()
    }

    /// The rewrite lists `map` and `rules.set` take, each under its
    /// `RewriteList` field name; a list not given has no entry. `clearing`
    /// (`rules.set`) reads each list's `clearArgument` too, which leaves it empty.
    static func rewriteLists(_ arguments: inout ArgumentReader, clearing: Bool) throws(ControlError) -> [RewriteList: [String]] {
        var lists: [RewriteList: [String]] = [:]
        for list in RewriteList.allCases {
            let given = try arguments.strings(list.rawValue)
            if clearing, try arguments.bool(clearArgument(list.rawValue)) == true {
                guard given == nil else { throw ControlError(.usage, "\(list.rawValue) and \(clearArgument(list.rawValue)) together") }
                lists[list] = []
            } else if let given {
                lists[list] = given
            }
        }
        return lists
    }

    /// A replaced body for `rules.set`: .some(text) sets it, .some(nil)
    /// (the "clear" argument) takes it off, nil leaves it.
    static func replacement(_ key: String, _ arguments: inout ArgumentReader) throws(ControlError) -> String?? {
        let clearKey = clearArgument(key)
        let text = try arguments.string(key)
        guard try arguments.bool(clearKey) == true else { return text.map { .some($0) } }
        guard text == nil else { throw ControlError(.usage, "\(key) and \(clearKey) together") }
        return .some(nil)
    }

    /// "name=value", as `--cookie` takes it; the name is everything before
    /// the first "=". Whether name and value may be stored is Core's check.
    static func cookie(_ text: String) throws(ControlError) -> CookieSetting {
        guard let equals = text.firstIndex(of: "="), equals != text.startIndex else {
            throw ControlError(.usage, "a cookie is name=value", detail: .string(text))
        }
        return CookieSetting(name: String(text[..<equals]), value: String(text[text.index(after: equals)...]))
    }

    /// Read as `pxs map --method` reads it (`RuleMethod.parse`), so the
    /// socket takes no method the CLI would refuse.
    static func methods(_ words: [String]) throws(ControlError) -> Set<RuleMethod> {
        switch RuleMethod.parse(words) {
        case .success(let methods): return methods
        case .failure(let error): throw methodError(error)
        }
    }

    public static func methodError(_ error: MethodParseError) -> ControlError {
        let allowed = RuleMethod.allCases.map(\.rawValue).joined(separator: ", ")
        switch error {
        case .empty: return ControlError(.usage, "a method list needs at least one of \(allowed)")
        case .notAllowed(let word): return ControlError(.usage, "a method is one of \(allowed)", detail: .string(word))
        }
    }

    /// The `map`, `rules.set` and `rules.copy` argument and the settings key of `Rule.graphQLOperations`.
    public static let graphQLKey = RuleValue.graphqlOperations.rawValue

    /// Read as `pxs map --graphql` reads them (`GraphQLOperation.parse`).
    static func graphQLOperations(_ words: [String]) throws(ControlError) -> Set<String> {
        switch GraphQLOperation.parse(words) {
        case .success(let names): return names
        case .failure(let error): throw graphQLError(error)
        }
    }

    public static func graphQLError(_ error: GraphQLNameError) -> ControlError {
        let form = "letters, digits and _, not starting with a digit, at most \(GraphQLOperation.nameLimit) long"
        return switch error {
        case .empty: ControlError(.usage, "a GraphQL name list needs at least one operation name: \(form)")
        case .notAllowed(let word): ControlError(.usage, "a GraphQL operation name is \(form)", detail: .string(word))
        case .tooMany: ControlError(.usage, "a rule takes at most \(GraphQLOperation.countLimit) GraphQL operation names")
        }
    }

    /// One name, read as `--graphql` reads a list.
    public static func graphQLOperation(_ text: String) throws(ControlError) -> String {
        let names = try graphQLOperations([text])
        guard names.count == 1, let name = names.first else {
            throw ControlError(.usage, "an address test takes one GraphQL operation name", detail: .string(text))
        }
        return name
    }

    /// An http or https URL, read by `AddressTest.parse` for the socket and pxs alike.
    public static func address(_ text: String) throws(ControlError) -> RequestURL {
        switch AddressTest.parse(text) {
        case .success(let url): return url
        case .failure(.noScheme): throw ControlError(.usage, "the address needs http:// or https:// in front", detail: .string(text))
        case .failure(.schemeNotAllowed(let scheme)):
            throw ControlError(.usage, "the address must be http or https, not \(scheme)", detail: .string(text))
        case .failure(.invalid): throw ControlError(.usage, "the address does not read as an http or https URL with a host", detail: .string(text))
        }
    }

    /// One method, read as `--method` reads a list; GET when none is given.
    public static func method(_ text: String?) throws(ControlError) -> RuleMethod {
        guard let text else { return .GET }
        let methods = try methods([text])
        guard methods.count == 1, let method = methods.first else {
            throw ControlError(.usage, "an address test takes one method", detail: .string(text))
        }
        return method
    }

    /// An import's answer with `shadowed`: for each rule that takes requests
    /// first, the rules below it, by their places in the list the import leads
    /// to. The import may have been saved by now, so where `shadowed` would
    /// make the answer longer than the socket carries it is left out, which
    /// pxs tells.
    static func importJSON(_ answer: [String: JSONValue], shadowed: [RuleBook.Shadowed], limit: Int = ControlSocketServer.lineLimit) -> JSONValue {
        func placed(_ rule: Rule, at index: Int) -> [String: JSONValue] {
            var object: [String: JSONValue] = ["position": .int(index + 1)]
            if let name = rule.name { object["name"] = .string(name) }
            return object
        }
        var whole = answer
        whole["shadowed"] = .array(Dictionary(grouping: shadowed, by: \.byIndex).sorted { $0.key < $1.key }.map { index, below in
            let scope = RuleScope(below[0].by)
            var by = placed(below[0].by, at: index)
            // The rules below are on the same one.
            by["match"] = .string(scope.match)
            if scope.isRegex { by["regex"] = .bool(true) }
            return .object(["by": .object(by), "rules": .array(below.map {
                var rule = placed($0.rule, at: $0.index)
                if let methods = $0.methods { rule["methods"] = .array(methods.sorted().map { .string($0.rawValue) }) }
                return .object(rule)
            })])
        })
        return .object(ControlResponse.success(.object(whole)).json.line().utf8.count > limit ? answer : whole)
    }

    /// The test as `pxs test --json` prints it: each rule it names as
    /// `RuleScopeText.json` with its list and position. GraphQL names can be
    /// long, so each rule's stand once: a rule passed over by them says so in
    /// `reason`, and `hiddenBy` is the taking rule, whole in `rule`.
    public static func addressTestJSON(_ report: AddressTestReport) -> JSONValue {
        let test = report.test
        func rule(_ ref: RuleRef) -> JSONValue {
            let place = report.place(ref)
            guard case .object(var object) = RuleScopeText.json(place.rule) else { return .null }
            object["list"] = .string(place.list.rawValue)
            object["position"] = .int(place.position)
            return .object(object)
        }
        var answer: JSONValue = .null
        // The answer's effects are what happens to this request: none when it
        // never reaches the proxy (notRouted). The rule's own settings stay in "rule".
        let taken = test.verdict == .taken
        switch test.decision {
        case .forward(let forwarding):
            // Host and Origin are what the target is told: nothing when no request reaches it.
            let host: JSONValue = switch test.sentRequest?.host {
            case .keepOriginal?: .string("original")
            case .set?: .string("target")
            case nil: .null
            }
            answer = .object([
                "kind": .string("forward"),
                "target": .string(forwarding.destination.url),
                "requestHeaderNames": .array((test.sentRequest?.set ?? []).map { .string($0.name) }),
                "hostHeader": host,
                "rewritesOrigin": .bool(test.sentRequest?.originRewrite != nil),
                "cors": .bool(taken && forwarding.response.cors != nil),
                "cacheOff": .bool(taken && forwarding.response.cacheOff),
                "responseHeaderNames": .array(taken ? forwarding.response.set.map { .string($0.name) } : []),
                "keepsResponseAddresses": .bool(forwarding.response.addresses == nil),
                "delayMilliseconds": taken ? forwarding.delayMilliseconds.map(JSONValue.int) ?? .null : .null,
                "forcedStatus": taken ? forwarding.forcedStatus.map(JSONValue.int) ?? .null : .null,
                "forcedBodyBytes": taken ? forwarding.forcedBody.map { .int($0.utf8.count) } ?? .null : .null,
            ].merging(rewriteJSON(test, forwarding.response)) { first, _ in first })
        case .passthrough(let forwarding):
            answer = .object([
                "kind": .string("passthrough"),
                "requestHeaderNames": .array((test.sentRequest?.set ?? []).map { .string($0.name) }),
                "cors": .bool(taken && forwarding.response.cors != nil),
                "responseHeaderNames": .array(taken ? forwarding.response.set.map { .string($0.name) } : []),
                "delayMilliseconds": taken ? forwarding.delayMilliseconds.map(JSONValue.int) ?? .null : .null,
                "forcedStatus": taken ? forwarding.forcedStatus.map(JSONValue.int) ?? .null : .null,
                "forcedBodyBytes": taken ? forwarding.forcedBody.map { .int($0.utf8.count) } ?? .null : .null,
            ].merging(rewriteJSON(test, forwarding.response)) { first, _ in first })
        case .noMatch, .undecidable, .needsGraphQLName:
            break
        }
        if test.preflight, let answers = test.answers, case .object(var object) = answer {
            func by(_ reply: Forwarding.Answer) -> JSONValue {
                switch reply {
                case .preflight: .object(["by": .string("proxy"), "status": .int(204)])
                case .forced(let status, _): .object(["by": .string("forced"), "status": .int(status)])
                case .target: .object(["by": .string("target")])
                }
            }
            object["preflight"] = .object(["ruleHostPage": by(answers.ruleHostPage), "otherPage": by(answers.otherPage)])
            answer = .object(object)
        }
        var undecidable: JSONValue = .null
        if case .undecidable(_, let why) = test.decision {
            let text: String = switch why {
            case .tooLong: "tooLong"
            case .timedOut: "timedOut"
            case .graphQL(.tooLarge): "graphqlBodyTooLarge"
            case .graphQL(.encoded): "graphqlBodyEncoded"
            }
            undecidable = .string(text)
        }
        return .object([
            "url": .string(test.url.matchText),
            "method": .string(test.method.rawValue),
            "preflight": .bool(test.preflight),
            "graphqlOperation": test.graphQLName.map(JSONValue.string) ?? .null,
            "verdict": .string(test.verdict.rawValue),
            "routed": .bool(test.routed),
            "rule": test.rule.map(rule) ?? .null,
            "sentTo": test.sentTo.map(JSONValue.string) ?? .null,
            "answer": answer,
            "undecidable": undecidable,
            "passedOver": .array(test.passedOver.map { passed in
                var object: [String: JSONValue] = ["rule": rule(passed.rule)]
                switch passed.reason {
                case .disabled: object["reason"] = .string("disabled")
                case .method(let methods):
                    object["reason"] = .string("method")
                    object["methods"] = .array(methods.sorted().map { .string($0.rawValue) })
                case .graphQL:
                    object["reason"] = .string("graphql")
                case .hidden(let by):
                    object["reason"] = .string("hidden")
                    guard case .object(var hiding) = rule(by) else { break }
                    hiding[Self.graphQLKey] = nil
                    object["hiddenBy"] = .object(hiding)
                }
                return .object(object)
            }),
            "projectRules": report.projectPath.map(JSONValue.string) ?? .null,
        ])
    }

    /// What a rule's rewrites do to this request, names and sizes only:
    /// request cookie values stay hidden like request header values. The
    /// request side is `AddressTest.sentRequest`, empty when no request
    /// leaves; its body is the one sent for the method that leaves. The
    /// response side is empty too when the request never reaches the proxy.
    static func rewriteJSON(_ test: AddressTest, _ response: ResponsePlan) -> [String: JSONValue] {
        let strings = { (names: [String]) in JSONValue.array(names.map(JSONValue.string)) }
        let request = test.sentRequest
        let taken = test.verdict == .taken
        return [
            "sentMethod": test.sentRequestMethod.map(JSONValue.string) ?? .null,
            "dropHeaderNames": strings(request?.drop ?? []),
            "requestCookieNames": strings(request?.cookies.set.map(\.name) ?? []),
            "dropCookieNames": strings(request?.cookies.drop ?? []),
            "requestBodyBytes": request?.body.map { .int($0.text.utf8.count) } ?? .null,
            "dropResponseHeaderNames": strings(test.droppedResponseHeaders),
            "responseCookieNames": strings(taken ? response.cookies.addedNames : []),
            "dropResponseCookieNames": strings(test.droppedResponseCookies),
            "responseBodyBytes": taken ? response.body.map { .int($0.utf8.count) } ?? .null : .null,
        ]
    }

    /// The same "Name=value" form; a response header always has its value.
    static func responseHeader(_ text: String) throws(ControlError) -> ResponseHeader {
        let parsed = try header(text)
        return ResponseHeader(name: parsed.name, value: parsed.value ?? "")
    }
}
