import Foundation
import ProxySwitchApplication
import ProxySwitchCore

/// The panel's address test in a few lines: what happens to the request,
/// what the rule adds, and why other rules on the address did not take it.
public struct AddressTestLines: Equatable, Sendable {
    public let verdict: AddressTest.Verdict
    public let headline: String
    /// A delay, CORS, headers, the rewrites: what the taking rule adds. nil when none.
    public let adds: String?
    /// One clause per reason, joined; nil when no other rule matched.
    public let passedOver: String?
    /// The answer hangs on the request's GraphQL name: the panel shows a field for one.
    public internal(set) var asksGraphQLName = false
    /// Why the name typed there is none.
    public internal(set) var graphQLNameError: String?

    public init(_ report: AddressTestReport) {
        let test = report.test
        verdict = test.verdict
        let chosen = test.rule.map { Copy.addressTestRule(report.place($0)) }
        var adds: [String] = []
        switch (test.verdict, test.decision) {
        case (.taken, .forward(let forwarding)), (.taken, .passthrough(let forwarding)):
            var changes: [String] = []
            if forwarding.response.cors != nil { changes.append(Copy.addressTestCORS) }
            if let sent = test.sentRequest, !sent.set.isEmpty { changes.append(Copy.addressTestHeaders(sent.set.count)) }
            changes += Self.rewrites(test, forwarding.response)
            if test.preflight, let answers = test.answers {
                headline = Self.preflightHeadline(chosen ?? "", answers, to: forwarding.destination.url, method: test.method, delay: forwarding.delayMilliseconds)
            } else if let status = forwarding.forcedStatus {
                headline = Copy.addressTestForced(chosen ?? "", status: status, body: forwarding.forcedBody != nil)
            } else if case .passthrough = test.decision {
                // A delay alone changes neither the request nor the answer.
                headline = changes.isEmpty ? Copy.addressTestPassthrough(chosen ?? "") : Copy.addressTestPassthroughChanged(chosen ?? "")
            } else {
                headline = Copy.addressTestForward(chosen ?? "", to: forwarding.destination.url)
            }
            // A preflight the app answers does not wait, so the headline puts the delay on the page that does.
            var answersAtOnce = false
            if test.preflight, case .preflight? = test.answers?.ruleHostPage { answersAtOnce = true }
            if let delay = forwarding.delayMilliseconds, !answersAtOnce { adds.append(Copy.delayPhrase(delay)) }
            adds += changes
        case (.noRule, _):
            headline = Copy.addressTestNoRule
        case (.notRouted, _):
            headline = chosen.map { Copy.addressTestNotRouted + ". " + Copy.addressTestNotRoutedMatch($0) } ?? Copy.addressTestNotRouted
        case (.dependsOnGraphQLName, _):
            let names = test.rule.flatMap { report.place($0).rule.graphQLOperations } ?? []
            headline = Copy.addressTestDependsOnGraphQL(chosen ?? "", names: GraphQLOperation.text(names))
        case (.undecidable, _), (.taken, _):
            headline = Copy.addressTestUndecidable(chosen ?? "")
        }
        self.adds = adds.isEmpty ? nil : adds.joined(separator: " · ")

        var off: [String] = []
        var methods: [String] = []
        var otherNames: [String] = []
        var hidden: [String] = []
        var hider: String?
        for passed in test.passedOver {
            let name = Copy.addressTestRule(report.place(passed.rule))
            switch passed.reason {
            case .disabled: off.append(name)
            case .method: methods.append(name)
            case .graphQL: otherNames.append(name)
            case .hidden(let by):
                hidden.append(name)
                hider = Copy.addressTestRule(report.place(by))
            }
        }
        var clauses: [String] = []
        if !off.isEmpty { clauses.append(Copy.addressTestOff(off.joined(separator: ", "))) }
        if !methods.isEmpty { clauses.append(Copy.addressTestOtherMethods(methods.joined(separator: ", "))) }
        if !otherNames.isEmpty { clauses.append(Copy.addressTestOtherGraphQL(otherNames.joined(separator: ", "))) }
        if let hider, !hidden.isEmpty { clauses.append(Copy.addressTestHidden(hidden.joined(separator: ", "), by: hider)) }
        passedOver = clauses.isEmpty ? nil : clauses.joined(separator: " · ")
    }

    /// The rewrites that act on this request and its answer, in the Advanced
    /// line's words. Request cookie values stay out; bodies show as sizes.
    /// With no request sent (a forced answer) the request side and the
    /// names taken out of a server's head do nothing (`AddressTest`); the
    /// rule's own response headers and cookies still go on the engine's answer.
    private static func rewrites(_ test: AddressTest, _ response: ResponsePlan) -> [String] {
        var settings: [PxsSetting] = []
        if !response.set.isEmpty { settings.append(.responseHeaders(response.set.count)) }
        if let plan = test.sentRequest {
            if !plan.drop.isEmpty { settings.append(.droppedHeaders(plan.drop.count)) }
            if !plan.cookies.set.isEmpty { settings.append(.requestCookies(plan.cookies.set.count)) }
            if !plan.cookies.drop.isEmpty { settings.append(.droppedCookies(plan.cookies.drop.count)) }
            if let body = plan.body { settings.append(.requestBody(bytes: body.text.utf8.count)) }
        }
        if !test.droppedResponseHeaders.isEmpty { settings.append(.droppedResponseHeaders(test.droppedResponseHeaders.count)) }
        if !response.cookies.add.isEmpty { settings.append(.responseCookies(response.cookies.add.count)) }
        if !test.droppedResponseCookies.isEmpty { settings.append(.droppedResponseCookies(test.droppedResponseCookies.count)) }
        if let body = response.body { settings.append(.responseBody(bytes: body.utf8.count)) }
        return settings.map(Copy.pxsPhrase)
    }

    /// The panel never asks for a preflight (`pxs test --preflight` does); a
    /// report that is one is worded from the same answers.
    private static func preflightHeadline(_ rule: String, _ answers: AddressTest.Answers, to target: String, method: RuleMethod,
                                          delay: Int?) -> String {
        var parts: [String] = []
        switch answers.ruleHostPage {
        case .preflight: parts.append(Copy.addressTestPreflightAnswered(rule))
        case .forced(let status, let body): parts.append(Copy.addressTestForced(rule, status: status, body: body != nil))
        case .target: parts.append(Copy.addressTestForward(rule, to: target))
        }
        if answers.otherPage != answers.ruleHostPage {
            let waits = delay.map { " (" + Copy.delayPhrase($0) + ")" } ?? ""
            switch answers.otherPage {
            case .forced(let status, _): parts.append(Copy.addressTestPreflightElsewhereForced(status) + waits)
            case .target: parts.append(Copy.addressTestPreflightElsewhereSent(target) + waits)
            case .preflight: break
            }
        }
        // Forced even for a rule-host page: the rule has no CORS and the preflight fails.
        if case .forced = answers.ruleHostPage { parts.append(Copy.addressTestPreflightBlocked(method.rawValue)) }
        return parts.joined(separator: ". ")
    }
}

/// What the panel shows under its address field once Return or the button is pressed.
public enum AddressTestShown: Equatable, Sendable {
    case lines(AddressTestLines)
    /// The address did not read, or the rule lists clash: one sentence why.
    case refused(String)

    /// Reads `text` with `AddressTest.parse` and judges it against
    /// `status`'s rules, the project rules in force included. `graphQL`: the
    /// name field as typed, read only when the answer hangs on a name.
    public static func run(_ text: String, method: RuleMethod, graphQL typed: String = "", status: ControllerStatus) -> AddressTestShown {
        switch AddressTest.parse(text) {
        case .failure(let error):
            return .refused(Copy.addressTestInput(error))
        case .success(let url):
            switch AddressTestReport.make(url, method: method, preflight: false, status: status) {
            case .success(let report):
                var lines = AddressTestLines(report)
                guard report.test.verdict == .dependsOnGraphQLName else { return .lines(lines) }
                let name = typed.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty {
                    if !GraphQLOperation.isName(name) {
                        lines.graphQLNameError = Copy.ruleProblem(.graphQLOperations(.notAllowed(name)))
                    } else if case .success(let named) = AddressTestReport.make(url, method: method, preflight: false, graphQL: name, status: status) {
                        lines = AddressTestLines(named)
                    }
                }
                lines.asksGraphQLName = true
                return .lines(lines)
            case .failure: return .refused(Copy.addressTestClash)
            }
        }
    }
}

extension Copy {
    static func addressTestPreflightAnswered(_ rule: String) -> String {
        t("\(rule)이 받아서 CORS 확인에 앱이 바로 204로 답해요(규칙 호스트·localhost의 페이지)",
          "\(rule) takes it and the app answers the CORS check with 204 at once (pages on rule hosts and localhost)")
    }
    static func addressTestPreflightElsewhereForced(_ status: Int) -> String {
        t("다른 출처의 페이지에는 \(status) 응답을 줘요", "A page on any other origin gets \(status)")
    }
    static func addressTestPreflightElsewhereSent(_ target: String) -> String {
        t("다른 출처의 페이지에서 오면 보내요 → \(target)", "From a page on any other origin it goes to \(target)")
    }
    static func addressTestPreflightBlocked(_ method: String) -> String {
        t("다른 출처의 페이지가 보낸 확인이라면 브라우저가 \(method) 요청을 보내지 않아요. CORS를 켜세요",
          "If a page on another origin sends this check, the browser won’t send the \(method) after it. Turn on CORS")
    }
}
