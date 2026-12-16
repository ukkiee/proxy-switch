import Foundation
import ProxySwitchApplication
import ProxySwitchCore

/// The panel's address test in a few lines: what happens to the request,
/// what the rule adds, and why other rules on the address did not take it.
public struct AddressTestLines: Equatable, Sendable {
    public let verdict: AddressTest.Verdict
    public let headline: String
    /// A delay, CORS, cache off, headers: what the taking rule adds. nil when none.
    public let adds: String?
    /// One clause per reason, joined; nil when no other rule matched.
    public let passedOver: String?

    public init(_ report: AddressTestReport) {
        let test = report.test
        verdict = test.verdict
        let chosen = test.rule.map { Copy.addressTestRule(report.place($0)) }
        var adds: [String] = []
        switch (test.verdict, test.decision) {
        case (.taken, .forward(let forwarding)):
            if let status = forwarding.forcedStatus {
                headline = Copy.addressTestForced(chosen ?? "", status: status, body: forwarding.forcedBody != nil)
            } else {
                headline = Copy.addressTestForward(chosen ?? "", to: forwarding.destination.url)
            }
            if let delay = forwarding.delayMilliseconds { adds.append(Copy.delayPhrase(delay)) }
            if forwarding.response.cors != nil { adds.append(Copy.addressTestCORS) }
            if !forwarding.headers.set.isEmpty { adds.append(Copy.addressTestHeaders(forwarding.headers.set.count)) }
        case (.taken, .passthrough(_, let plan)):
            headline = Copy.addressTestPassthrough(chosen ?? "")
            if !plan.set.isEmpty { adds.append(Copy.addressTestHeaders(plan.set.count)) }
        case (.noRule, _):
            headline = Copy.addressTestNoRule
        case (.notRouted, _):
            headline = chosen.map { Copy.addressTestNotRouted + ". " + Copy.addressTestNotRoutedMatch($0) } ?? Copy.addressTestNotRouted
        case (.undecidable, _), (.taken, _):
            headline = Copy.addressTestUndecidable(chosen ?? "")
        }
        self.adds = adds.isEmpty ? nil : adds.joined(separator: " · ")

        var off: [String] = []
        var methods: [String] = []
        var hidden: [String] = []
        var hider: String?
        for passed in test.passedOver {
            let name = Copy.addressTestRule(report.place(passed.rule))
            switch passed.reason {
            case .disabled: off.append(name)
            case .method: methods.append(name)
            case .hidden(let by):
                hidden.append(name)
                hider = Copy.addressTestRule(report.place(by))
            }
        }
        var clauses: [String] = []
        if !off.isEmpty { clauses.append(Copy.addressTestOff(off.joined(separator: ", "))) }
        if !methods.isEmpty { clauses.append(Copy.addressTestOtherMethods(methods.joined(separator: ", "))) }
        if let hider, !hidden.isEmpty { clauses.append(Copy.addressTestHidden(hidden.joined(separator: ", "), by: hider)) }
        passedOver = clauses.isEmpty ? nil : clauses.joined(separator: " · ")
    }
}

/// What the panel shows under its address field once Return or the button is pressed.
public enum AddressTestShown: Equatable, Sendable {
    case lines(AddressTestLines)
    /// The address did not read, or the rule lists clash: one sentence why.
    case refused(String)

    /// Reads `text` with `AddressTest.parse` and judges it against
    /// `status`'s rules, the project rules in force included.
    public static func run(_ text: String, method: RuleMethod, status: ControllerStatus) -> AddressTestShown {
        switch AddressTest.parse(text) {
        case .failure(let error):
            return .refused(Copy.addressTestInput(error))
        case .success(let url):
            switch AddressTestReport.make(url, method: method, preflight: false, status: status) {
            case .success(let report): return .lines(AddressTestLines(report))
            case .failure: return .refused(Copy.addressTestClash)
            }
        }
    }
}
