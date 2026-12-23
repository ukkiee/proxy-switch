import Foundation

/// What the rules do with one request, as `decide` answers it for the
/// engine, with the reasons other rules that match the address did not take it.
/// Built by `RuleBook.test`, which calls `decide` itself, so the two cannot disagree.
public struct AddressTest: Equatable, Sendable {
    public let url: RequestURL
    public let method: RuleMethod
    /// Asked as a CORS preflight for `method`: an OPTIONS request carrying
    /// Access-Control-Request-Method, matched by the method it asks about.
    public let preflight: Bool
    /// The GraphQL name the request was judged by: the one asked about, or a
    /// GET's own from its address. nil when it has none or none was given.
    public let graphQLName: String?
    /// `decide`'s own answer for this request.
    public let decision: Decision
    /// Whether the PAC file sends this host to the proxy (`RuleBook.routes(host:)`).
    /// A passthrough rule that rewrites nothing (`Rule.rewrites`) adds no host.
    /// When it does not, the browser goes straight to the server and `decision`
    /// never runs; a client set to use the proxy directly is refused.
    public let routed: Bool
    /// Every rule whose pattern or regex matches the URL but that did not take
    /// the request, top to bottom.
    public let passedOver: [PassedOver]
    /// Who answers when a forward rule, or a passthrough rule with a forced
    /// status, takes it (`Forwarding.answer`), by the page that asks; nil for
    /// any other decision. The two differ only for a preflight to a rule with CORS.
    public let answers: Answers?

    public struct Answers: Equatable, Sendable {
        /// A page on an origin the rule's CORS allows: a rule host or loopback (`CORSPolicy`).
        public let ruleHostPage: Forwarding.Answer
        /// A page on any other origin.
        public let otherPage: Forwarding.Answer
    }

    public enum Verdict: String, Equatable, Sendable {
        /// A rule takes the request: it forwards it or passes it through by name.
        case taken
        /// The proxy sees the request and no rule takes it: it goes to its own host.
        case noRule
        /// The host is not in the PAC file: the request never reaches the proxy.
        case notRouted
        /// A regex rule could not be run on the URL; the proxy refuses the request.
        case undecidable
        /// A rule takes only some GraphQL names here and none was given: which
        /// rule takes the request depends on the name in its body.
        case dependsOnGraphQLName = "dependsOnGraphqlName"
    }

    public var verdict: Verdict {
        guard routed else { return .notRouted }
        switch decision {
        case .forward, .passthrough: return .taken
        case .noMatch: return .noRule
        case .undecidable: return .undecidable
        case .needsGraphQLName: return .dependsOnGraphQLName
        }
    }

    /// The rule `decide` chose, also when the host is not routed and it never gets to choose.
    public var rule: RuleRef? {
        switch decision {
        case .noMatch: nil
        case .undecidable(let ref, _), .needsGraphQLName(let ref): ref
        case .forward(let forwarding), .passthrough(let forwarding): forwarding.rule
        }
    }

    /// Where the request is sent, as a URL: the target after any path was
    /// taken off, or the request's own address when it goes to the real server.
    /// nil when it goes nowhere (undecidable), when that depends on its GraphQL
    /// name, or when no request leaves at all (a forced answer).
    public var sentTo: String? {
        switch verdict {
        case .undecidable, .dependsOnGraphQLName: return nil
        case .notRouted, .noRule: return url.matchText
        case .taken: break
        }
        switch decision {
        case .forward(let forwarding): return forwarding.forcedStatus == nil ? forwarding.destination.url : nil
        case .passthrough(let forwarding): return forwarding.forcedStatus == nil ? url.matchText : nil
        case .noMatch, .undecidable, .needsGraphQLName: return url.matchText
        }
    }

    /// The method of the request that leaves: OPTIONS for a preflight.
    public var sentMethod: String {
        preflight ? RuleMethod.OPTIONS.rawValue : method.rawValue
    }

    /// The taking rule's changes to the request a server gets, which every
    /// view of the test shows: nil when no rule takes it, and when no request
    /// leaves at all (`sentTo` is nil: a forced answer). A preflight the
    /// engine answers for a page on a rule host still goes to the target from
    /// any other page, so its OPTIONS carries them; `HeaderPlan.body` is
    /// worked out for `sentMethod`.
    public var sentRequest: HeaderPlan? {
        guard verdict == .taken, sentTo != nil else { return nil }
        switch decision {
        case .forward(let forwarding), .passthrough(let forwarding): return forwarding.headers
        case .noMatch, .undecidable, .needsGraphQLName: return nil
        }
    }

    /// `sentMethod` while `sentRequest` leaves, nil when no request does.
    public var sentRequestMethod: String? {
        sentRequest == nil ? nil : sentMethod
    }

    /// The taking rule's response plan, nil when no rule takes the request.
    public var responsePlan: ResponsePlan? {
        guard verdict == .taken else { return nil }
        switch decision {
        case .forward(let forwarding), .passthrough(let forwarding): return forwarding.response
        case .noMatch, .undecidable, .needsGraphQLName: return nil
        }
    }

    /// The response header names the rule takes out of the answer that comes
    /// back. Only a server's own head loses them: with no request sent (a
    /// forced answer) the engine's own head comes back and keeps every line
    /// (`ResponsePlan.forcedAnswer`).
    public var droppedResponseHeaders: [String] {
        guard sentRequest != nil else { return [] }
        return responsePlan?.drop ?? []
    }

    /// The response cookie names the rule takes out, by the same reading as
    /// `droppedResponseHeaders`: a forced answer has no server cookie to lose.
    public var droppedResponseCookies: [String] {
        guard sentRequest != nil else { return [] }
        return responsePlan?.cookies.drop ?? []
    }

    public struct PassedOver: Equatable, Sendable {
        public let rule: RuleRef
        public let reason: Reason
    }

    public enum Reason: Equatable, Sendable {
        /// The rule is switched off.
        case disabled
        /// The rule takes only these methods, and not the request's.
        case method(Set<RuleMethod>)
        /// The rule takes only these GraphQL names, and the request has another or none.
        case graphQL(Set<String>)
        /// A rule above it took the request first, or stopped the search
        /// because it could not be run (`Decision.undecidable`). Said of a rule
        /// with names too while the request's is not known: no name reaches it.
        case hidden(by: RuleRef)
    }
}

/// Why typed text is not an address `RuleBook.test` can take.
public enum AddressInputError: Error, Equatable, Sendable {
    /// No scheme://, so there is no telling http from https.
    case noScheme
    /// A scheme other than http or https, as written.
    case schemeNotAllowed(String)
    /// No host, user info in it, a port outside 1...65535 or anything else URLComponents does not read.
    case invalid
}

extension AddressTest {
    /// Reads a typed address with URLComponents, as `RequestURL` does.
    /// Only http and https: a browser's WebSocket starts from a page on one of them.
    public static func parse(_ text: String) -> Result<RequestURL, AddressInputError> {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let parts = URLComponents(string: trimmed) else { return .failure(.invalid) }
        guard let scheme = parts.scheme?.lowercased(), parts.encodedHost != nil || trimmed.contains("://") else {
            return .failure(.noScheme)
        }
        guard scheme == Scheme.http.rawValue || scheme == Scheme.https.rawValue else { return .failure(.schemeNotAllowed(scheme)) }
        guard let url = RequestURL(string: trimmed), !url.host.isEmpty else { return .failure(.invalid) }
        return .success(url)
    }
}

extension RuleBook {
    /// The request `method` to `url` (a preflight asking for it when
    /// `preflight`), judged by `decide` as the engine judges it, with the
    /// PAC answer for its host and the rules that matched but did not take it.
    /// `graphQL`: the operation name the request would carry. Without one a
    /// GET is read as the engine reads it, from its address; any other
    /// request's is left open rather than guessed.
    public func test(_ url: RequestURL, method: RuleMethod, preflight: Bool = false, graphQL given: String? = nil) -> AddressTest {
        let headers = preflight ? [HTTPHeaderField(name: "Access-Control-Request-Method", value: method.rawValue)] : []
        let sent = preflight ? RuleMethod.OPTIONS.rawValue : method.rawValue
        let asked = given.map(GraphQLRequestName.named)
            ?? (GraphQLOperation.isInAddress(method: sent) ? .read(inAddress: url) : .unread)
        let decision = decide(url, method: sent, headers: headers, graphQL: asked)
        let matching = Self.matchingMethod(sent, headers: headers)
        let name = Self.matchingName(asked, url: url, method: sent, headers: headers)
        let chosen: RuleRef? = switch decision {
        case .noMatch: nil
        case .undecidable(let ref, _), .needsGraphQLName(let ref): ref
        case .forward(let forwarding), .passthrough(let forwarding): forwarding.rule
        }
        var isOpen = false
        if case .needsGraphQLName = decision { isOpen = true }
        var passedOver: [AddressTest.PassedOver] = []
        for rule in compiled where rule.index != chosen?.index {
            guard case .match = rule.matcher.match(url) else { continue }
            let ref = RuleRef(index: rule.index, id: rule.rule.id, name: rule.rule.name)
            let reason: AddressTest.Reason
            if !rule.rule.enabled {
                reason = .disabled
            } else if let methods = rule.rule.methods, !methods.contains(where: { $0.rawValue == matching }) {
                reason = .method(methods)
            } else if isOpen {
                // Below a rule the name decides on: it may yet be this one's.
                continue
            } else if let names = rule.rule.graphQLOperations, name.rulesOut(names) {
                reason = .graphQL(names)
            } else if let chosen, chosen.index < rule.index {
                reason = .hidden(by: chosen)
            } else {
                // Above the chosen rule, on and taking the method and the name: decide saw
                // it miss, and a match that missed once misses again. Not reached.
                continue
            }
            passedOver.append(AddressTest.PassedOver(rule: ref, reason: reason))
        }
        var answers: AddressTest.Answers?
        let answering: Forwarding? = switch decision {
        case .forward(let forwarding): forwarding
        case .passthrough(let forwarding): forwarding.forcedStatus == nil ? nil : forwarding
        case .noMatch, .undecidable, .needsGraphQLName: nil
        }
        if let forwarding = answering {
            // localhost is always an allowed origin; no Origin at all is judged
            // as one that is not allowed.
            let allowed = headers + [HTTPHeaderField(name: "Origin", value: "http://localhost")]
            answers = AddressTest.Answers(ruleHostPage: forwarding.answer(method: sent, requestHeaders: allowed),
                                          otherPage: forwarding.answer(method: sent, requestHeaders: headers))
        }
        return AddressTest(url: url, method: method, preflight: preflight, graphQLName: name.name, decision: decision, routed: routes(host: url.host),
                           passedOver: passedOver, answers: answers)
    }
}
