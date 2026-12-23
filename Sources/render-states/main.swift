import AppKit
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI
import SwiftUI

/// Draws the panel's states, the onboarding steps and the menu-bar icons as
/// PNGs from made-up data, dark and light:
/// `render-states <folder> [--language ko|en]`, Korean when no language is given.
///
/// Glass cannot be drawn offscreen, so the panel sits on a flat stand-in
/// over a fixed backdrop. Controls are AppKit-backed, so every picture is
/// drawn by a hosting view in a window that is never shown.

let usage = "usage: render-states <folder> [--language ko|en]\n"
let arguments = Array(CommandLine.arguments.dropFirst())
let language: Language
switch arguments.count {
case 1:
    language = .korean
case 3 where arguments[1] == "--language":
    guard let given = Language(rawValue: arguments[2]) else {
        FileHandle.standardError.write(Data(usage.utf8))
        exit(2)
    }
    language = given
default:
    FileHandle.standardError.write(Data(usage.utf8))
    exit(2)
}
let folder = arguments[0]
try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

enum Fake {
    static var rules: [Rule] { [
        Rule(id: "r-1", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000)),
        Rule(id: "r-2", note: Language.current.text("결제 API는 스테이징 서버로 보내 확인", "Check the payments API on staging"), match: .pattern("api.example.com/v1", stripPath: true), target: .remote("https://staging.example.com"),
             rewriteOrigin: true, headers: [HeaderSetting(name: "X-Debug", value: "1")]),
        Rule(id: "r-3", enabled: false, source: .cli, match: .pattern("*.cdn.example.com", stripPath: false), target: .passthrough),
        Rule(id: "r-4", source: .cli,
             match: .pattern("preview-branch-feature-login.review.example.com/dashboard/settings/team", stripPath: false),
             target: .local(port: 5173)),
    ] }

    /// More rules than the main screen shows at once, so its list scrolls.
    static var manyRules: [Rule] {
        rules + (1...6).map { Rule(id: "m-\($0)", match: .pattern("service-\($0).example.com", stripPath: false), target: .local(port: 4000 + $0)) }
    }

    /// Listening sockets as libproc would report them: more project servers
    /// than the form shows, one a rule already sends to (r-1's 3000), and
    /// some the suggestions leave out (a daemon in /, a LAN-only server).
    static var sockets: [ListeningSocket] { [
        ListeningSocket(port: 3000, address: .wildcard, pid: 501, process: "node", directory: "/Users/dev/projects/shop-web"),
        ListeningSocket(port: 4321, address: .loopback, pid: 502, process: "node", directory: "/Users/dev/projects/marketing"),
        ListeningSocket(port: 5174, address: .loopback, pid: 503, process: "node", directory: "/Users/dev/projects/docs"),
        ListeningSocket(port: 6006, address: .wildcard, pid: 504, process: "node", directory: "/Users/dev/projects/admin"),
        ListeningSocket(port: 7007, address: .loopback, pid: 507, process: "node",
                        directory: "/Users/dev/projects/design-system-playground-with-a-long-name"),
        ListeningSocket(port: 8000, address: .wildcard, pid: 505, process: "python3", directory: "/Users/dev/projects/api-mock"),
        ListeningSocket(port: 5000, address: .wildcard, pid: 400, process: "ControlCenter", directory: "/"),
        ListeningSocket(port: 8081, address: .other, pid: 506, process: "node", directory: "/Users/dev/projects/lan-only"),
    ] }

    /// Rules whose answer is not the target's own: a delay, and a forced
    /// status that needs its header, with a note so the row's second line shows both.
    static var standInRules: [Rule] { [
        Rule(id: "s-1", match: .pattern("api.example.com/v2", stripPath: false), target: .local(port: 3000), delayMilliseconds: 2000),
        Rule(id: "s-2", note: Language.current.text("세션 만료 화면 확인", "Check the expired-session screen"),
             match: .pattern("auth.example.com/session", stripPath: false), target: .remote("https://staging.example.com"),
             responseHeaders: [ResponseHeader(name: "WWW-Authenticate", value: "Bearer")], delayMilliseconds: 1500, forcedStatus: 401),
    ] }

    /// One path in two rules: reads to the dev server, writes answered 500.
    static var methodRules: [Rule] { [
        Rule(id: "h-1", match: .pattern("api.example.com/orders", stripPath: false), target: .local(port: 3000), methods: [.GET]),
        Rule(id: "h-2", note: Language.current.text("주문 저장 실패 화면 확인", "Check the failed-order screen"),
             match: .pattern("api.example.com/orders", stripPath: false), target: .local(port: 3000), forcedStatus: 500, methods: [.POST]),
        Rule(id: "h-3", match: .pattern("api.example.com/orders", stripPath: false), target: .local(port: 3000), delayMilliseconds: 2000,
             methods: [.PUT, .PATCH, .DELETE]),
    ] }

    /// One GraphQL address in rules apart by operation name: one name, a
    /// mutation answered 500, several long names and the rest.
    static var graphQLRules: [Rule] { [
        Rule(id: "q-1", match: .pattern("api.example.com/graphql", stripPath: false), target: .passthrough, methods: [.POST],
             graphQLOperations: ["GetUser"], replaceResponseBody: #"{"data":{"user":{"plan":"expired"}}}"#),
        Rule(id: "q-2", note: Language.current.text("주문 저장 실패 화면 확인", "Check the failed-order screen"),
             match: .pattern("api.example.com/graphql", stripPath: false), target: .local(port: 3000), forcedStatus: 500,
             graphQLOperations: ["SaveOrder", "CancelOrder", "RefundOrder"]),
        Rule(id: "q-3", match: .pattern("api.example.com/graphql", stripPath: false), target: .remote("https://orders-staging.acme.test"),
             delayMilliseconds: 1500, methods: [.GET, .POST],
             graphQLOperations: ["CheckoutSummaryWithShippingOptionsAndDiscounts", "CheckoutTotals"]),
        Rule(id: "q-4", match: .pattern("api.example.com/graphql", stripPath: false), target: .local(port: 3000)),
    ] }

    /// The widest a row gets: two methods, a long name, the real server and a replaced body.
    static var widestGraphQLRule: Rule {
        Rule(id: "q-5", note: Language.current.text("결제 요약 바꿔 보기", "Try another checkout summary"),
             match: .pattern("api.example.com/graphql", stripPath: false), target: .passthrough, methods: [.GET, .POST],
             graphQLOperations: ["CheckoutSummaryWithShippingOptionsAndDiscounts", "CheckoutTotals"], replaceResponseBody: "{}")
    }

    static var graphQLHits: RuleHitsSeen {
        RuleHitsSeen(hits: ["q-1": RuleHit(count: 12, lastAt: hitsReadAt.addingTimeInterval(-3 * 60)),
                            "q-3": RuleHit(count: 1_284, lastAt: hitsReadAt.addingTimeInterval(-5 * 3600))], readAt: hitsReadAt)
    }

    /// One site sent to this Mac in one group and to staging in another,
    /// plus a rule in no group; the "local" group is on.
    static var groupRules: [Rule] { [
        Rule(id: "g-1", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000), group: "local"),
        Rule(id: "g-2", match: .pattern("api.example.com/v1", stripPath: true), target: .local(port: 4000), group: "local"),
        Rule(id: "g-3", enabled: false, match: .pattern("app.example.com", stripPath: false), target: .remote("https://staging.example.com"),
             group: "staging"),
        Rule(id: "g-4", enabled: false, match: .pattern("api.example.com/v1", stripPath: false), target: .remote("https://staging.example.com"),
             group: "staging"),
        Rule(id: "g-5", note: Language.current.text("이미지는 늘 실서버로", "Images always from the real server"),
             match: .pattern("*.cdn.example.com", stripPath: false), target: .passthrough),
    ] }

    /// Rules that rewrite requests and responses: one sent to this Mac that
    /// sets a response cookie (so the form warns), one on the real server for
    /// two methods that replaces both bodies.
    static var rewriteRules: [Rule] { [
        Rule(id: "w-1", note: Language.current.text("가입 화면에 새 요금제 보이기", "Show the new plan on the sign-up page"),
             match: .pattern("app.example.com/signup", stripPath: false), target: .local(port: 3000),
             dropHeaders: ["X-Request-Id"], cookies: [CookieSetting(name: "beta", value: "1")],
             responseCookies: ["plan=pro; Path=/; Max-Age=3600"], replaceResponseBody: #"{"plans":["free","pro","team"]}"#),
        Rule(id: "w-2", note: Language.current.text("운영 API 응답을 바꿔 화면 보기", "See the screen with a changed live API answer"),
             match: .pattern("account.example.com/api/me", stripPath: false), target: .passthrough, methods: [.POST, .QUERY],
             dropResponseHeaders: ["Content-Security-Policy"], dropCookies: ["tracking"],
             replaceRequestBody: RequestBodySetting(text: #"{"fields":["name","plan"]}"#),
             replaceResponseBody: #"{"name":"Test User","plan":"expired"}"#),
    ] }

    /// A rule imported without its request values (`Rule.withoutRequestValues`),
    /// off as an import leaves it.
    static var missingValueRules: [Rule] {
        var rule = rewriteRules[0].withoutRequestValues()
        rule.id = "v-1"
        rule.enabled = false
        rule.headers = [HeaderSetting(name: "Authorization", value: nil)]
        rule.replaceRequestBody = RequestBodySetting(text: nil)
        rule.methods = [.POST]
        return [rule]
    }

    /// Many methods, a long remote target and a delay: more than one row holds.
    static var longMethodRule: Rule {
        Rule(id: "h-4", match: .pattern("api.example.com/orders", stripPath: false), target: .remote("https://orders-staging.acme.test"),
             delayMilliseconds: 1500, methods: [.GET, .HEAD, .POST])
    }

    /// Rules whose own words fill the row: the real server or another one behind
    /// a delay and a direct answer, with methods, without a note or a GraphQL name.
    static var widestRules: [Rule] { [
        Rule(id: "x-1", match: .pattern("api.example.com/orders", stripPath: false), target: .passthrough,
             delayMilliseconds: 2000, forcedStatus: 500, methods: [.POST, .PATCH]),
        Rule(id: "x-2", match: .pattern("api.example.com/refunds", stripPath: false), target: .passthrough,
             delayMilliseconds: 20_000, forcedStatus: 503),
        Rule(id: "x-3", match: .pattern("api.example.com/orders/search", stripPath: false), target: .remote("https://orders-staging.acme.test:8443"),
             delayMilliseconds: 59_999, forcedStatus: 503, group: "checkout-redesign-staging", methods: [.OPTIONS, .DELETE, .PATCH]),
        Rule(id: "x-4", note: Language.current.text("주문 저장 실패 화면 확인", "Check the failed-order screen"),
             match: .pattern("api.example.com/orders", stripPath: false), target: .passthrough, delayMilliseconds: 2000, forcedStatus: 500,
             methods: [.POST, .PATCH]),
        // A server rule whose group name would cut its address, and a made one with room for it.
        Rule(id: "x-5", match: .pattern("api.example.com/orders/history/export", stripPath: false),
             target: .remote("https://orders-staging.acme.test:8443"), delayMilliseconds: 1234, group: "checkout-redesign-staging"),
        Rule(id: "x-6", match: .pattern("auth.example.com", stripPath: false), target: .local(port: 3000), forcedStatus: 401,
             group: "qa"),
    ] }

    static var widestHits: RuleHitsSeen {
        RuleHitsSeen(hits: ["x-2": RuleHit(count: 3, lastAt: hitsReadAt.addingTimeInterval(-20 * 60)),
                            "x-3": RuleHit(count: 9_999, lastAt: hitsReadAt.addingTimeInterval(-23 * 3600))], readAt: hitsReadAt)
    }

    static var methodHits: RuleHitsSeen {
        RuleHitsSeen(hits: [
            "h-1": RuleHit(count: 12, lastAt: hitsReadAt.addingTimeInterval(-3 * 60)),
            "h-2": RuleHit(count: 3, lastAt: hitsReadAt.addingTimeInterval(-20)),
            "h-3": RuleHit(count: 1_284, lastAt: hitsReadAt.addingTimeInterval(-5 * 3600)),
            "h-4": RuleHit(count: 37, lastAt: hitsReadAt.addingTimeInterval(-26 * 3600)),
        ], readAt: hitsReadAt)
    }

    static var newVersion: LatestRelease? {
        guard let version = ReleaseVersion(tag: "v3.2.0") else { return nil }
        let base = "https://github.com/\(ReleaseSource.owner)/\(ReleaseSource.repository)/releases/download/v3.2.0/"
        let assets = [UpdatePackage.diskImageName(version), UpdatePackage.signatureName(version)].map {
            ReleaseAsset(name: $0, size: 1000, digest: "sha256:" + String(repeating: "0", count: 64), url: base + $0)
        }
        return LatestRelease(version: version, page: ReleaseSource.releasesPage, package: try? UpdatePackage.select(assets, version: version).get())
    }

    /// A release without the files Install and Relaunch needs.
    static var newVersionPageOnly: LatestRelease? {
        ReleaseVersion(tag: "v3.2.0").map { LatestRelease(version: $0, page: ReleaseSource.releasesPage) }
    }

    static let appVersion = ReleaseVersion(bundleVersion: "3.1.3")

    static let hitsReadAt = Date(timeIntervalSince1970: 1_800_000_000)
    /// Each wording of the age: just now, minutes, hours, days.
    static var hits: RuleHitsSeen {
        RuleHitsSeen(hits: [
            "r-1": RuleHit(count: 12, lastAt: hitsReadAt.addingTimeInterval(-3 * 60)),
            "r-2": RuleHit(count: 1, lastAt: hitsReadAt.addingTimeInterval(-20)),
            "r-3": RuleHit(count: 4, lastAt: hitsReadAt.addingTimeInterval(-2 * 3600)),
            "m-4": RuleHit(count: 1_284, lastAt: hitsReadAt.addingTimeInterval(-5 * 3600)),
            "m-5": RuleHit(count: 37, lastAt: hitsReadAt.addingTimeInterval(-26 * 3600)),
        ], readAt: hitsReadAt)
    }

    static let answers = ["http://localhost:3000/": true, "https://staging.example.com/": true, "http://localhost:5173/": false]

    static func status(_ power: PowerState, rules: [Rule] = rules, problem: Problem? = nil) -> ControllerStatus {
        ControllerStatus(power: power, problem: problem, rules: rules)
    }

    /// `status` with the phone connection on, at a made-up LAN address.
    static func phone(_ status: ControllerStatus, devices: [String], labels: [String: PhoneDeviceLabel] = [:], pairing: Bool = false,
                      state: PhoneStatus.State = .open) -> ControllerStatus {
        var with = status
        let token = String(repeating: "7f", count: PhoneLink.tokenBytes)
        with.phone = PhoneStatus(state: state, address: "192.168.0.10", port: PhoneLink.defaultPort, devices: devices, labels: labels,
                                 pairURL: pairing ? PhoneLink.pairURL(address: "192.168.0.10", port: PhoneLink.defaultPort, token: token) : nil,
                                 pairingRemaining: pairing ? PhoneLink.pairingLifetime : nil)
        return with
    }

    /// A rule with a long name, and the rules the log's records point at.
    static var logRules: [Rule] {
        rules + standInRules + [
            Rule(id: "r-5", name: "checkout-redesign-staging-verification-api", match: .pattern("*.preview-environments.acme.test", stripPath: false),
                 target: .remote("https://qa.acme.test")),
        ]
    }

    /// One of each outcome and destination, oldest first as the engine
    /// keeps them: a rule's delay, a slow 5xx, a deleted rule, a preflight,
    /// a refused request, a long host and a long rule name.
    static var log: JSONValue {
        let base = Date(timeIntervalSince1970: 1_797_000_000)
        let formatter = ISO8601DateFormatter()
        func record(_ seconds: Double, _ method: String, _ url: String, kind: String = "forward", rule: String?, name: String? = nil,
                    target: String?, status: Int?, ms: Int, failure: String? = nil) -> JSONValue {
            var object: [String: JSONValue] = [
                "time": .string(formatter.string(from: base.addingTimeInterval(seconds))), "method": .string(method), "url": .string(url),
                "kind": .string(rule == nil && kind == "forward" ? "noMatch" : kind), "durationMilliseconds": .int(ms),
            ]
            var ruleObject: [String: JSONValue]? = rule.map { ["id": .string($0)] }
            if let name { ruleObject?["name"] = .string(name) }
            object["rule"] = ruleObject.map(JSONValue.object) ?? .null
            object["target"] = target.map(JSONValue.string) ?? .null
            object["status"] = status.map(JSONValue.int) ?? .null
            object["failure"] = failure.map(JSONValue.string) ?? .null
            return .object(object)
        }
        return .array([
            record(0, "GET", "https://app.example.com/", rule: "r-1", target: "http://localhost:3000", status: 200, ms: 42),
            record(1, "GET", "https://app.example.com/_next/static/chunks/main.js", rule: "r-1", target: "http://localhost:3000", status: 200, ms: 18),
            record(2, "GET", "https://img.cdn.example.com/hero.webp", kind: "passthrough", rule: "r-3", target: "https://img.cdn.example.com",
                   status: 200, ms: 64),
            record(3, "OPTIONS", "https://api.example.com/v1/orders", kind: "preflight", rule: "r-2", target: nil, status: 204, ms: 0),
            record(4, "POST", "https://api.example.com/v1/orders", rule: "r-2", target: "https://staging.example.com", status: 201, ms: 230),
            record(5, "GET", "https://app.example.com/favicon.ico", rule: nil, target: "https://app.example.com", status: 404, ms: 95),
            record(6, "GET", "https://old.example.com/api/session", rule: "z-9", name: "old-api", target: "http://localhost:8080", status: 200, ms: 12),
            record(7, "GET", "https://shop.example.org/", kind: "refused", rule: nil, target: nil, status: 403, ms: 0),
            record(8, "GET", "https://api.example.com/v2/products", rule: "s-1", target: "http://localhost:3000", status: 200, ms: 2045),
            record(9, "GET", "https://checkout-redesign-staging-verification.preview-environments.acme.test/assets/app/checkout/summary.css",
                   rule: "r-5", target: "https://qa.acme.test", status: 200, ms: 88),
            record(10, "POST", "https://api.example.com/v1/payments", rule: "r-2", target: "https://staging.example.com", status: 502, ms: 3400),
            record(11, "GET", "https://preview-branch-feature-login.review.example.com/dashboard/settings/team", rule: "r-4",
                   target: "http://localhost:5173", status: nil, ms: 3, failure: "connectFailed"),
            record(12, "GET", "https://auth.example.com/session", kind: RequestLog.forcedKind, rule: "s-2", target: nil, status: 401, ms: 1502),
        ])
    }

    /// The log as full as the engine keeps it (its `RequestLog.capacity`), so the screen scrolls.
    static var fullLog: JSONValue {
        let some = log.array ?? []
        return .array((0..<100).map { some[$0 % some.count] })
    }

    static func logRows(_ records: JSONValue = log) -> [RequestRow] {
        RequestLog.rows(records, rules: logRules, timeZone: TimeZone(identifier: "Asia/Seoul")!)
    }

    static var importPreview: ImportPreview {
        let incoming = [
            Rule(id: "x-1", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000)),
            Rule(id: "x-2", match: .pattern("admin.example.com", stripPath: false), target: .local(port: 4000),
                 cors: true, cacheOff: true,
                 responseHeaders: [ResponseHeader(name: "X-Served-By", value: "dev"), ResponseHeader(name: "Permissions-Policy", value: "camera=()")],
                 keepResponseAddresses: true, delayMilliseconds: 800, forcedStatus: 503),
            Rule(id: "x-3", match: .pattern("api.example.com/v1", stripPath: true), target: .remote("https://qa.example.net"), group: "qa"),
            Rule(id: "x-4", match: .pattern("docs.example.org", stripPath: false), target: .local(port: 8080),
                 headers: [HeaderSetting(name: "Authorization", value: nil)]),
            Rule(id: "x-5", match: .pattern("*.preview-environments.example.com", stripPath: false), target: .remote("https://collector.example.net"),
                 keepHost: true, rewriteOrigin: true, headers: [HeaderSetting(name: "Cookie", value: "session=1")]),
            Rule(id: "x-7", match: .pattern("api.example.org/v1/me", stripPath: false), target: .passthrough, methods: [.QUERY],
                 dropHeaders: ["X-Request-Id"], cookies: [CookieSetting(name: "session", value: "abc")],
                 responseCookies: ["plan=pro; Path=/"], replaceRequestBody: RequestBodySetting(text: #"{"fields":["plan"]}"#),
                 replaceResponseBody: #"{"plan":"pro"}"#),
            Rule(id: "x-6", enabled: false,
                 match: .regex(#"https://assets\.example\.org/v[0-9]+/.*"#, hosts: ["assets.example.org", "*.cdn.example.org"], stripPrefix: "/v1"),
                 target: .local(port: 4000)),
        ]
        let data = RuleExport.export(incoming, headerValues: .include)
        switch ImportPreview.make(data: data, current: rules) {
        case .success(let preview): return preview
        case .failure(let failure): fatalError(failure.message)
        }
    }
}

struct RenderCase {
    /// What a panel picture's height must be, checked as it is drawn.
    enum Height {
        /// Fits under the cap, so nothing scrolls.
        case underCap
        /// Reaches the cap and scrolls inside.
        case atCap
    }

    let name: String
    var height: Height?
    let make: @MainActor () -> AnyView

    init(name: String, height: Height? = nil, make: @escaping @MainActor () -> AnyView) {
        self.name = name
        self.height = height
        self.make = make
    }
}

@MainActor
func panel(_ status: ControllerStatus, certificate: CertificateStatus = .ready, _ configure: (PanelStore) -> Void = { _ in }) -> AnyView {
    let store = PanelStore(situation: AppSituation(status: status, certificate: certificate), surface: .standIn)
    store.reachAnswers = Fake.answers
    store.appVersion = Fake.appVersion
    configure(store)
    // Unframed: each screen draws at the surface's own height.
    return AnyView(PanelRootView(store: store))
}

@MainActor
func onboarding(_ step: OnboardingStep, certificate: OnboardingCertificatePhase = .idle, cli: OnboardingCLIPhase = .idle,
                purpose: OnboardingPurpose = .setup) -> AnyView {
    let store = OnboardingStore(step: step, certificate: certificate)
    store.cli = cli
    return AnyView(OnboardingView(store: store, purpose: purpose).tint(BrandColor.color).background(Color(nsColor: .windowBackgroundColor)))
}

@MainActor
func allCases() -> [RenderCase] { [
    RenderCase(name: "01-off-empty") { panel(Fake.status(.off, rules: [])) },
    RenderCase(name: "02-off-three-rules") { panel(Fake.status(.off, rules: Array(Fake.rules.prefix(3)))) },
    RenderCase(name: "03-turning-on") { panel(Fake.status(.turningOn)) },
    RenderCase(name: "04-on") { panel(Fake.status(.on)) },
    RenderCase(name: "04a-on-nothing-routed") { panel(Fake.status(.on, rules: [Fake.rules[2]])) },
    RenderCase(name: "04b-on-many-rules", height: .underCap) { panel(Fake.status(.on, rules: Fake.manyRules)) },
    // Counts beside each enabled rule: one long cut pattern still shows its
    // count, the rule switched off shows none, the one with no request says so.
    RenderCase(name: "04n-on-rule-hits", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Array(Fake.manyRules.suffix(3)))) { store in store.ruleHits = Fake.hits }
    },
    // Just turned on: every enabled rule is still waiting for its first request.
    RenderCase(name: "04o-on-rule-hits-none", height: .underCap) {
        panel(Fake.status(.on)) { store in store.ruleHits = RuleHitsSeen(hits: [:], readAt: Fake.hitsReadAt) }
    },
    RenderCase(name: "04c-on-seven-rules", height: .underCap) { panel(Fake.status(.on, rules: Array(Fake.manyRules.prefix(7)))) },
    // Notices over a full list: still under the cap.
    RenderCase(name: "04e-on-seven-rules-notices", height: .underCap) {
        panel(ControllerStatus(power: .on, rules: Array(Fake.manyRules.prefix(7)),
                               projectRules: ProjectRules(path: "/Users/dev/projects/shop-web/pxs.json", rules: [Fake.rules[0]]))) { store in
            store.actionFailure = Copy.failure(.reachCheckFailed)
        }
    },
    // A delayed rule and a forced one: the row says so after the target.
    RenderCase(name: "04g-on-delay-forced-status") {
        panel(Fake.status(.on, rules: Array(Fake.rules.prefix(2)) + Fake.standInRules))
    },
    // Three rules on one path, apart only by method: each row leads with its methods.
    RenderCase(name: "04p-on-methods") {
        panel(Fake.status(.on, rules: Array(Fake.rules.prefix(2)) + Fake.methodRules))
    },
    // Methods ahead, a delay after the target and the counts at the end of one
    // row: the target gives up width first, the methods and the counts stay whole.
    RenderCase(name: "04q-on-methods-hits-delay") {
        panel(Fake.status(.on, rules: Fake.methodRules + [Fake.longMethodRule])) { store in store.ruleHits = Fake.methodHits }
    },
    // Rows with more to say than they hold and nothing asked yet: every switch,
    // dot and button stays inside, and the words give way in the order of `RuleDetailLine.Cut`.
    RenderCase(name: "04w-on-widest-rows") {
        panel(Fake.status(.on, rules: Fake.widestRules)) { store in store.ruleHits = Fake.widestHits }
    },
    // Rules on one GraphQL address, apart by name: after the methods, several
    // as the first and a count, a long one cut so the target's end stays.
    RenderCase(name: "04v-on-graphql") {
        panel(Fake.status(.on, rules: Fake.graphQLRules + [Fake.widestGraphQLRule])) { store in store.ruleHits = Fake.graphQLHits }
    },
    // A rule that replaces the target's body: the row says so after the target, as a forced status.
    RenderCase(name: "04r-on-body-replaced") {
        panel(Fake.status(.on, rules: Array(Fake.rules.prefix(2)) + Fake.rewriteRules))
    },
    // Rules in groups: each row names its group, and the foot of the screen
    // has the group menu with the group that is on beside its icon.
    RenderCase(name: "04h-on-groups", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.groupRules))
    },
    // A full list with a group partly on and a group name too long for the
    // row's badge or the menu's summary: both are cut, the rows keep their height.
    RenderCase(name: "04i-on-groups-partial-long-name", height: .underCap) {
        let long = Language.current.text("결제 개편 스테이징 검증용 그룹", "checkout-redesign-staging-verification")
        var rules = Fake.groupRules.map { rule in
            var rule = rule
            if rule.group == "staging" { rule.group = long }
            return rule
        }
        rules[2].enabled = true
        rules[0].enabled = false
        rules.append(contentsOf: Fake.manyRules.prefix(2).map { rule in
            var rule = rule
            rule.group = "local"
            return rule
        })
        return panel(Fake.status(.on, rules: rules))
    },
    // Two groups on: the menu's title names both.
    RenderCase(name: "04x-on-two-groups", height: .underCap) {
        let rules = Fake.groupRules.map { rule in
            var rule = rule
            if rule.group != nil { rule.enabled = true }
            return rule
        }
        return panel(Fake.status(.on, rules: rules))
    },
    // The project line and the phone line together: their icons differ in
    // width but share one column, so both texts start at the same x.
    RenderCase(name: "04l-on-project-phone", height: .underCap) {
        var status = Fake.status(.on)
        status.projectRules = ProjectRules(path: "/Users/dev/projects/shop-web/pxs.json", rules: [Fake.rules[0]])
        return panel(Fake.phone(status, devices: ["192.168.0.31"]))
    },
    // The same two lines under the problem box, against its triangle.
    RenderCase(name: "04m-on-project-phone-problem", height: .underCap) {
        var status = Fake.status(.on)
        status.projectRules = ProjectRules(path: "/Users/dev/projects/shop-web/pxs.json", rules: [Fake.rules[0]])
        return panel(Fake.phone(status, devices: ["192.168.0.31"]), certificate: .incomplete([.sslTrustMissing]))
    },
    RenderCase(name: "05-problem-engine-exited") {
        panel(Fake.status(.problem, problem: Problem(.engineExited, "the engine stopped"))) { store in
            store.actionFailure = Copy.failure(.reachCheckFailed)
        }
    },
    RenderCase(name: "06-problem-trust-lost") {
        panel(Fake.status(.off), certificate: .incomplete([.sslTrustMissing]))
    },
    // A CA in its last days: a calm line with the way to renew; the icon stays as it is.
    RenderCase(name: "06a-certificate-expiring") { panel(Fake.status(.on), certificate: .expiringSoon(daysLeft: 12)) },
    RenderCase(name: "06b-certificate-expiring-within-a-day") { panel(Fake.status(.off), certificate: .expiringSoon(daysLeft: 0)) },
    // A newer release: Skip and the Update button that names the version, under every other notice.
    RenderCase(name: "06c-new-version", height: .underCap) { panel(Fake.status(.on)) { store in store.newVersion = Fake.newVersion } },
    // Without a signed disk image in the release: Download opens its page.
    RenderCase(name: "06e-new-version-page-only", height: .underCap) {
        panel(Fake.status(.off)) { store in store.newVersion = Fake.newVersionPageOnly }
    },
    // Routing on: the relaunch turns it off, so it asks first.
    RenderCase(name: "06f-update-confirm", height: .underCap) {
        panel(Fake.status(.on)) { store in
            store.newVersion = Fake.newVersion
            store.confirmingUpdate = true
        }
    },
    RenderCase(name: "06g-update-downloading", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.newVersion = Fake.newVersion
            store.updateStage = .downloading
        }
    },
    RenderCase(name: "06h-update-signature-failed", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.newVersion = Fake.newVersion
            store.updateProblem = .stopped(.verify(.signatureInvalid))
        }
    },
    // The next launch is still the old version, with checking turned off: the line brings its own Download.
    RenderCase(name: "06i-update-not-installed", height: .underCap) {
        panel(Fake.status(.off)) { store in store.updateProblem = ReleaseVersion(tag: "v3.2.0").map(UpdateProblem.notInstalled) }
    },
    RenderCase(name: "06d-new-version-under-certificate", height: .underCap) {
        panel(Fake.status(.off), certificate: .expiringSoon(daysLeft: 12)) { store in store.newVersion = Fake.newVersion }
    },
    RenderCase(name: "07-add") {
        panel(Fake.status(.off)) { store in
            store.openAdd()
            store.form.pattern = "shop.example.com/cart"
            store.form.target = "localhost:30000"
            store.formErrors.add(.target, Copy.localPortOutOfRange)
        }
    },
    RenderCase(name: "07a-add-note-too-long") {
        panel(Fake.status(.off)) { store in
            store.openAdd()
            store.form.pattern = "shop.example.com/cart"
            store.form.target = "3000"
            store.form.note = String(repeating: Language.current.text("장바구니 화면을 로컬에서 고칠 때 ", "While fixing the cart page locally "), count: 12)
            store.formErrors.add(.note, Copy.noteInvalid)
        }
    },
    // More listening project servers than the cap: the first three by port
    // without a rule show.
    RenderCase(name: "07c-add-port-suggestions", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openAdd()
            store.form.pattern = "shop.example.com"
            store.portChips = PortChips.chips(.success(Fake.sockets), status: Fake.status(.off))
        }
    },
    // Every advanced field open with the target still empty, so the port
    // line shows too, and the request and response row carries an error.
    // Two suggestions: a folder name too long to show whole, and a port a
    // rule already sends to, quieter and after it. No line for what only pxs
    // sets: the add form starts empty and has no field for those, and the
    // edit form, which can carry them, has no port line.
    RenderCase(name: "08c-add-advanced-port-suggestions", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openAdd()
            store.form.pattern = "https://app\\.example\\.com/v[0-9]+/.*"
            store.form.note = Language.current.text("결제 화면을 로컬에서 고칠 때", "While fixing the checkout page locally")
            store.form.showsAdvanced = true
            store.form.useRegex = true
            store.form.regexHosts = "app.example.com"
            store.form.keepHost = true
            store.form.rewriteOrigin = true
            store.form.cors = true
            store.form.cacheOff = true
            store.form.request.headers = [RewriteRow(name: "X-Debug", value: "1"), RewriteRow(name: "Connection", value: "close")]
            store.formErrors.add(.headers, Copy.headerForbidden("Connection"))
            store.portChips = PortChips.chips(.success(Fake.sockets.filter { [3000, 7007].contains($0.port) }), status: Fake.status(.off))
        }
    },
    RenderCase(name: "07b-add-passthrough", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openAdd()
            store.form.pattern = "app.example.com/login"
            store.form.target = "localhost:3000"
            store.form.targetMode = .passthrough
            store.form.showsAdvanced = true
            store.form.keepHost = true
            store.form.request.headers = [RewriteRow(name: "X-Debug", value: "1")]
        }
    },
    RenderCase(name: "08-add-advanced", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openAdd()
            store.form.pattern = "https://app\\.example\\.com/v[0-9]+/.*"
            store.form.target = "localhost:8080"
            store.form.showsAdvanced = true
            store.form.useRegex = true
            store.form.regexHosts = "app.example.com"
            store.form.rewriteOrigin = true
            store.form.request.headers = [RewriteRow(name: "X-Debug", value: "1"), RewriteRow(name: "Connection", value: "close")]
            store.formErrors.add(.headers, Copy.headerForbidden("Connection"))
        }
    },
    // Every advanced field open and set, the response settings included: the
    // tallest the add screen for another server gets.
    RenderCase(name: "08a-add-advanced-response", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openAdd()
            store.form.pattern = "https://app\\.example\\.com/v[0-9]+/.*"
            store.form.target = "localhost:8080"
            store.form.note = Language.current.text("결제 화면을 로컬에서 고칠 때", "While fixing the checkout page locally")
            store.form.showsAdvanced = true
            store.form.useRegex = true
            store.form.regexHosts = "app.example.com"
            store.form.keepHost = true
            store.form.rewriteOrigin = true
            store.form.cors = true
            store.form.cacheOff = true
            store.form.response.headers = [RewriteRow(name: "X-Frame-Options", value: "DENY"), RewriteRow(name: "X-Debug", value: "1")]
            store.form.keepResponseAddresses = true
            store.form.request.headers = [RewriteRow(name: "X-Debug", value: "1"), RewriteRow(name: "Connection", value: "close")]
            store.formErrors.add(.headers, Copy.headerForbidden("Connection"))
        }
    },
    // The add screen for changing requests and responses with more rows than
    // fit under the cap: the middle scrolls while the title and the buttons stay put.
    RenderCase(name: "08b-add-overflow", height: .atCap) {
        panel(Fake.status(.off)) { store in
            store.openAddRewrite()
            store.form.pattern = "app.example.com/api"
            store.form.note = Language.current.text("가입 화면에 새 요금제 보이기", "Show the new plan on the sign-up page")
            store.form.request.headers = [RewriteRow(name: "X-Debug", value: "1"), RewriteRow(name: "X-Tenant", value: "acme"),
                                          RewriteRow(name: "Accept-Language", value: "ko-KR"), RewriteRow(name: "X-Request-Id", action: .drop)]
            store.form.request.cookies = [RewriteRow(name: "beta", value: "1"), RewriteRow(name: "tracking", action: .drop)]
            store.form.request.body = RewriteBody(replaces: true, text: #"{"fields":["name","plan"]}"#)
        }
    },
    RenderCase(name: "09-edit", height: .underCap) {
        panel(Fake.status(.on)) { store in
            store.openEdit("r-2")
        }
    },
    // A rule whose addresses pxs set to stay as sent: Advanced says so in one line.
    RenderCase(name: "09a-edit-kept-addresses", height: .underCap) {
        panel(Fake.status(.on)) { store in
            store.openEdit("r-1")
            store.form.keepResponseAddresses = true
            store.form.showsAdvanced = true
        }
    },
    // Everything pxs alone sets, at once: the one Advanced line lists them.
    RenderCase(name: "09b-edit-delay-forced-status", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.standInRules)) { store in
            store.openEdit("s-2")
            store.form.keepResponseAddresses = true
            store.form.showsAdvanced = true
        }
    },
    // Methods chosen in the menu beside the pattern: the add screen keeps its height.
    RenderCase(name: "07d-add-methods", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openAdd()
            store.form.pattern = "api.example.com/search"
            store.form.target = "localhost:3000"
            store.form.methods = [.POST, .QUERY]
        }
    },
    // The names' field, asked for in the methods menu: right under the pattern, with the keys in it.
    RenderCase(name: "07s-add-graphql", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openAdd()
            store.form.pattern = "api.example.com/graphql"
            store.form.target = "localhost:3000"
            store.askForGraphQLNames()
        }
    },
    // The tallest add screen (08d) with the names' field too, one of them wrong.
    RenderCase(name: "08s-add-advanced-graphql", height: .atCap) {
        panel(Fake.status(.off)) { store in
            store.openAdd()
            store.form.pattern = "https://app\\.example\\.com/v[0-9]+/.*"
            store.form.target = "localhost:8080"
            store.form.note = Language.current.text("결제 화면을 로컬에서 고칠 때", "While fixing the checkout page locally")
            store.form.showsAdvanced = true
            store.form.useRegex = true
            store.form.regexHosts = "app.example.com"
            store.form.keepHost = true
            store.form.rewriteOrigin = true
            store.form.cors = true
            store.form.cacheOff = true
            store.form.methods = [.PUT, .PATCH, .DELETE]
            store.askForGraphQLNames()
            store.form.graphQLNames = "GetUser, Save-Order"
            store.formErrors.add(.graphQL, Copy.ruleProblem(.graphQLOperations(.notAllowed("Save-Order"))))
        }
    },
    // The same with every field refused: at the cap, the fields scroll and the buttons stay.
    RenderCase(name: "08t-add-overflow-graphql", height: .atCap) {
        panel(Fake.status(.off)) { store in
            store.openAdd()
            store.form.pattern = "("
            store.form.target = "nowhere"
            store.form.showsAdvanced = true
            store.form.useRegex = true
            store.form.graphQLNames = "Get-User"
            store.form.showsGraphQL = true
            store.formErrors.add(.pattern, Copy.regexDoesNotCompile)
            store.formErrors.add(.graphQL, Copy.ruleProblem(.graphQLOperations(.notAllowed("Get-User"))))
            store.formErrors.add(.regexHosts, Copy.regexHostsEmpty)
            store.formErrors.add(.target, Copy.targetInvalid)
            store.formErrors.add(.general, Copy.ruleProblem(.requestBody(.noMethodSendsBody)))
        }
    },
    // The tallest add screen (08a) with three methods chosen: still under the cap.
    RenderCase(name: "08d-add-advanced-methods", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openAdd()
            store.form.pattern = "https://app\\.example\\.com/v[0-9]+/.*"
            store.form.target = "localhost:8080"
            store.form.note = Language.current.text("결제 화면을 로컬에서 고칠 때", "While fixing the checkout page locally")
            store.form.showsAdvanced = true
            store.form.useRegex = true
            store.form.regexHosts = "app.example.com"
            store.form.keepHost = true
            store.form.rewriteOrigin = true
            store.form.cors = true
            store.form.cacheOff = true
            store.form.methods = [.PUT, .PATCH, .DELETE]
            store.form.response.headers = [RewriteRow(name: "X-Frame-Options", value: "DENY"), RewriteRow(name: "X-Debug", value: "1")]
            store.form.keepResponseAddresses = true
            store.form.request.headers = [RewriteRow(name: "X-Debug", value: "1"), RewriteRow(name: "Connection", value: "close")]
            store.formErrors.add(.headers, Copy.headerForbidden("Connection"))
        }
    },
    // A rule sent to this Mac that rewrites, as it opens: what it changes is on
    // the editor's row, and Advanced stays closed with nothing of its own set.
    RenderCase(name: "09f-edit-rewrites", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.rewriteRules)) { store in
            store.openEdit("w-1")
        }
    },
    // A real-server rule with rewrites and methods: the editor sits under the
    // target, and there is no Advanced to open.
    RenderCase(name: "09g-edit-passthrough-rewrites", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.rewriteRules)) { store in
            store.openEdit("w-2")
            store.form.showsAdvanced = true
        }
    },
    // A real-server rule that replaces the request body, as it opens: the
    // warning sits under the real-server line.
    RenderCase(name: "09i-edit-passthrough-request-body", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.rewriteRules)) { store in
            store.openEdit("w-2")
        }
    },
    // The same with Advanced closed: the warning still shows.
    RenderCase(name: "09k-edit-passthrough-request-body-closed", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.rewriteRules)) { store in
            store.openEdit("w-2")
            store.form.showsAdvanced = false
        }
    },
    // The other-server choice with "passthrough" typed in the field: the save
    // reads it as the real server, so the warning sits under the field.
    RenderCase(name: "09l-edit-typed-passthrough-request-body", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.rewriteRules)) { store in
            store.openEdit("w-2")
            store.form.targetMode = .server
            store.form.target = "passthrough"
            store.form.showsAdvanced = false
        }
    },
    // Under the saved rules' total alone, over it with the project rules in
    // force: the total is said under the form.
    RenderCase(name: "09m-add-body-total-with-project", height: .underCap) {
        panel(Fake.status(.on)) { store in
            store.openAdd(pattern: "app.example.com/api")
            store.form.target = "localhost:3000"
            store.formErrors.add(.general, Copy.bodiesTooLargeWithProject)
        }
    },
    // Advanced open with every field on, the pxs line, and rewrites on both
    // sides behind their one row: the tallest edit screen, under the cap.
    RenderCase(name: "09h-edit-rewrites-tallest", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.rewriteRules)) { store in
            store.openEdit("w-1")
            store.form.showsAdvanced = true
            store.form.useRegex = true
            store.form.pattern = "https://app\\.example\\.com/v[0-9]+/.*"
            store.form.regexHosts = "app.example.com"
            store.form.keepHost = true
            store.form.rewriteOrigin = true
            store.form.cors = true
            store.form.cacheOff = true
            store.form.methods = [.PUT, .PATCH, .DELETE]
            store.form.response.headers = [RewriteRow(name: "X-Frame-Options", value: "DENY")]
            store.form.response.body = RewriteBody(replaces: true, text: #"{"error":"maintenance","message":"Back soon."}"#)
            store.form.keepResponseAddresses = true
            store.form.delayText = "1500"
            store.form.answersDirectly = true
            store.form.statusText = "503"
            store.form.request.headers = [RewriteRow(name: "X-Debug", value: "1"), RewriteRow(name: "X-Tenant", value: "acme")]
        }
    },
    // A rule for some methods: the menu beside the pattern says which.
    RenderCase(name: "09e-edit-methods", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.methodRules)) { store in
            store.openEdit("h-1")
            store.form.showsAdvanced = true
        }
    },
    // A rule for some GraphQL names: their field is there from the start.
    RenderCase(name: "09s-edit-graphql", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.graphQLRules)) { store in store.openEdit("q-2") }
    },
    // A direct answer with a body: the editor's row names both, and Advanced offers CORS.
    RenderCase(name: "09d-edit-forced-body", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.standInRules)) { store in
            store.openEdit("s-2")
            store.form.response.body = RewriteBody(replaces: true, text: #"{"error":"session_expired","message":"Please sign in again."}"#)
            store.form.showsAdvanced = true
        }
    },
    // A direct answer on the real server, CORS off: the body written here, and
    // what the answer leaves unused said under the response fields.
    RenderCase(name: "09v-add-passthrough-direct", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openAddRewrite()
            store.form.pattern = "account.example.com/api/me"
            store.form.rewriteTab = .response
            store.form.answersDirectly = true
            store.form.statusText = "503"
            store.form.response.body = RewriteBody(replaces: true, text: #"{"error":"maintenance"}"#)
        }
    },
    // The same with CORS on, Advanced open: CORS is its only switch.
    RenderCase(name: "09w-add-passthrough-direct-cors", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openAddRewrite()
            store.form.pattern = "account.example.com/api/me"
            store.form.rewriteTab = .response
            store.form.answersDirectly = true
            store.form.cors = true
            store.form.showsAdvanced = true
        }
    },
    // A direct answer of another server's rule, on the editor's own screen.
    RenderCase(name: "09x-rewrites-screen-direct-server", height: .underCap) {
        panel(Fake.status(.on)) { store in
            store.openAdd(pattern: "app.example.com/api")
            store.form.target = "localhost:3000"
            store.openRewrites()
            store.form.rewriteTab = .response
            store.form.answersDirectly = true
            store.form.statusText = "404"
            store.form.response.headers = [RewriteRow(name: "Content-Security-Policy", action: .drop)]
        }
    },
    // A delay and nothing else: the server still answers.
    RenderCase(name: "09y-add-passthrough-delay", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openAddRewrite()
            store.form.pattern = "account.example.com/api/me"
            store.form.rewriteTab = .response
            store.form.delayText = "2000"
        }
    },
    // A save refused for the status and the delay: each said under its field,
    // with the tab marked.
    RenderCase(name: "09z-add-direct-errors", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openAddRewrite()
            store.form.pattern = "account.example.com/api/me"
            store.form.request.headers = [RewriteRow(name: "X-Debug", value: "1")]
            store.form.answersDirectly = true
            store.form.statusText = "302"
            store.form.delayText = "2s"
            if case .failure(let errors) = store.checkForm(newID: { "new" }) { store.showFormErrors(errors) }
        }
    },
    // The request tab of a direct answer: its changes are said to go unused.
    RenderCase(name: "09za-add-direct-request-unused", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openAddRewrite()
            store.form.pattern = "account.example.com/api/me"
            store.form.answersDirectly = true
            store.form.request.headers = [RewriteRow(name: "X-Debug", value: "1")]
            store.form.request.body = RewriteBody(replaces: true, text: "{}")
        }
    },
    // "복제" from the edit screen: the add screen with every setting filled
    // in, saved on the original's pattern, so the pattern field says to change it.
    RenderCase(name: "09c-duplicate-same-pattern", height: .underCap) {
        panel(Fake.status(.on)) { store in
            store.openEdit("r-2")
            store.openDuplicate()
            store.formErrors.add(.match, Copy.duplicateSamePattern)
        }
    },
    // An edit that widens a GET rule to every method on a pattern a POST
    // rule shares: refused under the pattern, beside the methods menu.
    RenderCase(name: "09j-edit-method-clash", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.methodRules)) { store in
            store.openEdit("h-1")
            store.form.methods = nil
            store.formErrors.add(.match, Copy.matchTaken)
        }
    },
    // "요청·응답 수정" from the add menu: the real server chosen and the
    // editor's tabs right under the target, nothing set yet.
    RenderCase(name: "07e-add-rewrite-empty", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openAddRewrite()
        }
    },
    // The request tab filled in: a header set and one removed, a cookie put
    // in and one taken out, a replaced body. The body warning sits under the target.
    RenderCase(name: "07f-add-rewrite-request", height: .atCap) {
        panel(Fake.status(.off)) { store in
            store.openAddRewrite()
            store.form.pattern = "account.example.com/api/me"
            store.form.methods = [.POST]
            store.form.request.headers = [RewriteRow(name: "X-Debug", value: "1"), RewriteRow(name: "X-Request-Id", action: .drop)]
            store.form.request.cookies = [RewriteRow(name: "beta", value: "1"), RewriteRow(name: "tracking", action: .drop)]
            store.form.request.body = RewriteBody(replaces: true, text: "{\n  \"fields\": [\"name\", \"plan\"]\n}")
        }
    },
    // The response tab filled in: the request tab's count still shows, and
    // the cookie warning sits under the response cookies.
    RenderCase(name: "07g-add-rewrite-response", height: .atCap) {
        panel(Fake.status(.off)) { store in
            store.openAddRewrite()
            store.form.pattern = "account.example.com/api/me"
            store.form.request.headers = [RewriteRow(name: "X-Debug", value: "1")]
            store.form.response.headers = [RewriteRow(name: "Content-Security-Policy", action: .drop)]
            store.form.response.cookies = [RewriteRow(name: "plan", value: "pro; Path=/; Max-Age=3600"), RewriteRow(name: "ab", action: .drop)]
            store.form.response.body = RewriteBody(replaces: true, text: #"{"name":"Test User","plan":"expired"}"#)
            store.form.rewriteTab = .response
        }
    },
    // A save refused by Core's checks, as the save button shows it: a row
    // with no name, a forbidden header, a bad Set-Cookie line and an empty
    // body. The request tab opens, and both tabs mark their errors.
    RenderCase(name: "07h-add-rewrite-errors", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openAddRewrite()
            store.form.pattern = "account.example.com/api/me"
            store.form.request.headers = [RewriteRow(name: "Host", value: "x"), RewriteRow(name: "", value: "1")]
            store.form.request.body = RewriteBody(replaces: true)
            store.form.response.cookies = [RewriteRow(name: "plan", value: "pro\u{01}")]
            store.form.rewriteTab = .response
            if case .failure(let errors) = store.checkForm(newID: { "new" }) { store.showFormErrors(errors) }
        }
    },
    // Advanced open on a rule in a group: the field holds it, with the menu of
    // the saved groups at its end.
    RenderCase(name: "09zb-edit-group", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.groupRules)) { store in
            store.openEdit("g-1")
            store.form.showsAdvanced = true
        }
    },
    // A group name past the limit, said under its field by the save's check.
    RenderCase(name: "09zc-add-group-error", height: .underCap) {
        panel(Fake.status(.off, rules: Fake.groupRules)) { store in
            store.openAdd()
            store.form.pattern = "app.example.com/checkout"
            store.form.target = "3000"
            store.form.group = String(repeating: Language.current.text("그룹", "group "), count: 41)
            if case .failure(let errors) = store.checkForm(newID: { "new" }) { store.showFormErrors(errors) }
        }
    },
    // The edit screen of a rule sent to this Mac that rewrites: the editor is
    // one row under the target, with what it changes.
    RenderCase(name: "09o-edit-rewrite-row", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.rewriteRules)) { store in
            store.openEdit("w-1")
        }
    },
    // That row opened: the editor on its own screen, the response tab chosen.
    RenderCase(name: "09p-rewrites-screen", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.rewriteRules)) { store in
            store.openEdit("w-1")
            store.openRewrites()
            store.form.rewriteTab = .response
        }
    },
    // A rule imported without its request values: the row says so, and the
    // editor shows which fields are empty (09r).
    RenderCase(name: "09q-edit-missing-values", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.missingValueRules)) { store in
            store.openEdit("v-1")
        }
    },
    RenderCase(name: "09r-rewrites-screen-missing-values", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.missingValueRules)) { store in
            store.openEdit("v-1")
            store.openRewrites()
        }
    },
    // A save refused for the editor's fields only, from the edit screen: the
    // editor's screen opens on the tab that holds them.
    RenderCase(name: "09s-rewrites-screen-errors", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.rewriteRules)) { store in
            store.openEdit("w-1")
            store.form.response.headers = [RewriteRow(name: "Set-Cookie", value: "a=1"), RewriteRow(name: "X-Frame-Options", value: "DENY"),
                                           RewriteRow(name: "x-frame-options", value: "SAMEORIGIN")]
            if case .failure(let errors) = store.checkForm(newID: { "new" }) { store.showFormErrors(errors) }
        }
    },
    // A body over the limit: its size says by how many bytes, and the save's error is under it.
    RenderCase(name: "09u-rewrites-screen-body-over-limit", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.rewriteRules)) { store in
            store.openEdit("w-1")
            store.form.request.body = RewriteBody(replaces: true, text: "[" + String(repeating: "0,", count: RuleBook.forcedBodyLimit / 2) + "0]")
            if case .failure(let errors) = store.checkForm(newID: { "new" }) { store.showFormErrors(errors) }
        }
    },
    // The tallest editor screen: every section on the request side with
    // rows, and a body. The middle scrolls under the cap.
    RenderCase(name: "09t-rewrites-screen-tallest", height: .atCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.rewriteRules)) { store in
            store.openEdit("w-1")
            store.openRewrites()
            store.form.request.headers = [RewriteRow(name: "X-Debug", value: "1"), RewriteRow(name: "X-Tenant", value: "acme"),
                                          RewriteRow(name: "Accept-Language", value: "ko-KR"), RewriteRow(name: "X-Request-Id", action: .drop),
                                          RewriteRow(name: "Authorization", value: "Bearer test-token"), RewriteRow(name: "X-Client", value: "panel"),
                                          RewriteRow(name: "X-Trace", action: .drop), RewriteRow(name: "X-Feature", value: "new-plan")]
            store.form.request.cookies = [RewriteRow(name: "beta", value: "1"), RewriteRow(name: "tracking", action: .drop),
                                          RewriteRow(name: "region", value: "kr"), RewriteRow(name: "consent", action: .drop)]
            store.form.request.body = RewriteBody(replaces: true, text: "{\n  \"fields\": [\"name\", \"plan\"]\n}")
        }
    },
    // The rule was deleted while its edit screen was open: the save is refused, not made a new rule,
    // and duplicate and delete, which are about that rule, are not offered.
    RenderCase(name: "09n-edit-rule-gone", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.rules + Fake.methodRules)) { store in
            store.openEdit("h-1")
            guard case .success(let save) = store.checkForm(newID: { "new" }) else { return }
            store.situation = AppSituation(status: Fake.status(.on, rules: Fake.rules), certificate: store.situation.certificate)
            store.show(FormRefusal(save: save, error: ControlError(.notFound, "no rule has this id")))
        }
    },
    RenderCase(name: "10-settings") {
        panel(Fake.status(.on)) { store in
            store.openSettings()
            store.settings.showRuleCount = true
            store.settings.cliFolder = "~/.local/bin"
            store.confirmingExport = true
        }
    },
    // The language picked to match the picture's, so each run shows its own name.
    // The address test on a rewriting rule: the adds name what it changes,
    // request cookie values left out and bodies as sizes.
    RenderCase(name: "10l-settings-address-test-rewrites") {
        panel(Fake.status(.on, rules: Fake.rules + Fake.rewriteRules)) { store in
            store.openSettings()
            store.addressTestText = "https://account.example.com/api/me"
            store.addressTestMethod = .QUERY
            store.runAddressTest()
        }
    },
    // The answer hangs on the request's GraphQL name: a field for it comes under the lines.
    RenderCase(name: "10s-settings-address-test-graphql") {
        panel(Fake.status(.on, rules: Fake.graphQLRules)) { store in
            store.openSettings()
            store.addressTestText = "https://api.example.com/graphql"
            store.addressTestMethod = .POST
            store.runAddressTest()
        }
    },
    RenderCase(name: "10t-settings-address-test-graphql-named") {
        panel(Fake.status(.on, rules: Fake.graphQLRules)) { store in
            store.openSettings()
            store.addressTestText = "https://api.example.com/graphql"
            store.addressTestMethod = .POST
            store.addressTestGraphQL = "SaveOrder"
            store.runAddressTest()
        }
    },
    RenderCase(name: "10b-settings-language", height: .underCap) {
        panel(Fake.status(.on)) { store in
            store.openSettings()
            store.settings.language = Language.current == .korean ? .korean : .english
            store.settings.cliFolder = "~/.local/bin"
        }
    },
    // The expiry notice's renew button opens settings with the confirmation.
    RenderCase(name: "10c-settings-certificate-renew", height: .underCap) {
        panel(Fake.status(.on), certificate: .expiringSoon(daysLeft: 12)) { store in
            store.openCertificateRenewal()
            store.settings.cliFolder = "~/.local/bin"
        }
    },
    // The version line at the bottom of settings, through one asked check.
    RenderCase(name: "10d-settings-version", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openSettings()
            store.settings.cliFolder = "~/.local/bin"
        }
    },
    RenderCase(name: "10e-settings-version-checking", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openSettings()
            store.settings.cliFolder = "~/.local/bin"
            store.updateCheckShown = .checking
        }
    },
    RenderCase(name: "10f-settings-version-up-to-date", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openSettings()
            store.settings.cliFolder = "~/.local/bin"
            store.updateCheckShown = .answered(.upToDate)
        }
    },
    RenderCase(name: "10g-settings-version-not-checked", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openSettings()
            store.settings.cliFolder = "~/.local/bin"
            store.updateCheckShown = .answered(.notChecked)
        }
    },
    // A newer release found here turns the line's one button into its install, without Skip,
    // and says there is one where "up to date" would be.
    RenderCase(name: "10h-settings-version-newer", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openSettings()
            store.settings.cliFolder = "~/.local/bin"
            store.newVersion = Fake.newVersion
            store.updateCheckShown = .answered(.newer(ReleaseVersion(bundleVersion: "3.2.0")!))
        }
    },
    // Routing and the phone on: the same confirmation as the main screen, in settings.
    RenderCase(name: "10i-settings-update-confirm", height: .underCap) {
        panel(Fake.phone(Fake.status(.on), devices: [])) { store in
            store.openSettings()
            store.settings.cliFolder = "~/.local/bin"
            store.newVersion = Fake.newVersion
            store.updateCheckShown = .answered(.newer(ReleaseVersion(bundleVersion: "3.2.0")!))
            store.confirmingUpdate = true
        }
    },
    // Settings opened again mid-install: the answer is gone, the progress is not.
    RenderCase(name: "10j-settings-update-downloading", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openSettings()
            store.settings.cliFolder = "~/.local/bin"
            store.newVersion = Fake.newVersion
            store.updateStage = .downloading
        }
    },
    // Settings opened again mid-install, then the install failed: no answer
    // is left, yet the reason and Download stay.
    RenderCase(name: "10k-settings-update-failed", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openSettings()
            store.settings.cliFolder = "~/.local/bin"
            store.newVersion = Fake.newVersion
            store.updateProblem = .stopped(.verify(.signatureInvalid))
        }
    },
    RenderCase(name: "11-settings-no-cli-folder") {
        panel(Fake.status(.off), certificate: .incomplete([.caKeyMissing, .caCertificateMissing, .certificateNotInKeychain, .sslTrustMissing])) { store in
            store.openSettings()
            store.settings.cliMessage = Copy.cliNoFolder
            store.settings.cliShellLine = "export PATH=\"/Applications/Proxy Switch.app/Contents/Resources/bin:$PATH\""
        }
    },
    // The pxs line while an install runs: a password prompt may be up, so its button waits.
    RenderCase(name: "11a-settings-cli-installing", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openSettings()
            store.settings.cliWork = .installing
        }
    },
    RenderCase(name: "11b-settings-cli-install-canceled", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openSettings()
            store.settings.cliMessage = Copy.cliInstallCanceled
        }
    },
    // Installed with the administrator password, in the one folder that takes it.
    RenderCase(name: "11c-settings-cli-password-folder", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openSettings()
            store.settings.cliFolder = CLIInstaller.passwordFolder
        }
    },
    RenderCase(name: "11d-settings-cli-uninstalling", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openSettings()
            store.settings.cliFolder = CLIInstaller.passwordFolder
            store.settings.cliWork = .uninstalling
        }
    },
    RenderCase(name: "11e-settings-cli-uninstall-canceled", height: .underCap) {
        panel(Fake.status(.off)) { store in
            store.openSettings()
            store.settings.cliFolder = CLIInstaller.passwordFolder
            store.settings.cliMessage = Copy.cliUninstallCanceled
        }
    },
    RenderCase(name: "12-import-preview") {
        panel(Fake.status(.off)) { store in
            store.openSettings()
            store.importPreview = Fake.importPreview
            store.navigation.push(.importPreview)
        }
    },
    // The list the import leads to has rules for some GraphQL names below the
    // one for the rest, which takes POST: all of the first's requests and only
    // some of the second's. Said after the rules, whichever way the order came about.
    RenderCase(name: "12a-import-preview-shadowed", height: .underCap) {
        let named = Array(Fake.graphQLRules.prefix(2))
        var rest = Fake.graphQLRules[3]
        rest.methods = [.POST]
        let current = [rest] + named
        let incoming = [Rule(id: "x-1", match: .pattern("app.example.com", stripPath: false), target: .local(port: 3000))]
        return panel(Fake.status(.off, rules: current)) { store in
            store.openSettings()
            guard case .success(let preview) = ImportPreview.make(data: RuleExport.export(incoming, headerValues: .include), current: current)
            else { fatalError("the sample file does not read") }
            store.importPreview = preview
            store.navigation.push(.importPreview)
        }
    },
    // Every outcome and destination, newest first; a deleted rule and a long
    // host and rule name are cut, a failure keeps its reason on the row.
    RenderCase(name: "13-log", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.logRules)) { store in
            store.navigation.push(.log)
            store.logFeed = RequestFeed(rows: Fake.logRows())
        }
    },
    RenderCase(name: "13a-log-problems", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.logRules)) { store in
            store.navigation.push(.log)
            store.logFeed = RequestFeed(rows: Fake.logRows())
            store.logQuery.filter = .problems
        }
    },
    // A failed row opened in place: the whole address, its copy button and the reason.
    RenderCase(name: "13b-log-expanded", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.logRules)) { store in
            store.navigation.push(.log)
            store.logFeed = RequestFeed(rows: Fake.logRows())
            store.logQuery.filter = .problems
            store.logExpanded = store.logRows.first { $0.outcome == .failed }?.id
        }
    },
    // The forced answer opened: its rule's delay is in the time it took.
    // Every row that matched a rule and an open one: the list scrolls.
    RenderCase(name: "13c-log-expanded-forced", height: .atCap) {
        panel(Fake.status(.on, rules: Fake.logRules)) { store in
            store.navigation.push(.log)
            store.logFeed = RequestFeed(rows: Fake.logRows())
            store.logQuery.filter = .followedRule
            store.logExpanded = store.logRows.first?.id
        }
    },
    // An answer with the rule's set body reads apart from a bare forced one.
    RenderCase(name: "13n-log-forced-body", height: .atCap) {
        panel(Fake.status(.on, rules: Fake.logRules)) { store in
            var records = Fake.log.array ?? []
            if case .object(var forced)? = records.last {
                forced["kind"] = .string(RequestLog.forcedBodyKind)
                forced["url"] = .string("https://auth.example.com/session/refresh")
                records.append(.object(forced))
            }
            store.navigation.push(.log)
            store.logFeed = RequestFeed(rows: Fake.logRows(.array(records)))
            store.logQuery.filter = .followedRule
            store.logExpanded = store.logRows.first?.id
        }
    },
    // Requests whose bodies a rule replaced, or could not: a mark by the
    // destination, the words in the opened row.
    RenderCase(name: "13o-log-bodies", height: .atCap) {
        panel(Fake.status(.on, rules: Fake.logRules + Fake.rewriteRules)) { store in
            var records = Fake.log.array ?? []
            let formatter = ISO8601DateFormatter()
            func record(_ seconds: Double, _ method: String, _ url: String, kind: String, rule: String, target: String, status: Int,
                        bodies: [String: JSONValue]) -> JSONValue {
                var object: [String: JSONValue] = [
                    "time": .string(formatter.string(from: Date(timeIntervalSince1970: 1_797_000_000 + seconds))), "method": .string(method),
                    "url": .string(url), "kind": .string(kind), "durationMilliseconds": .int(140), "rule": .object(["id": .string(rule)]),
                    "target": .string(target), "status": .int(status), "failure": .null,
                ]
                object.merge(bodies) { _, new in new }
                return .object(object)
            }
            records.append(record(20, "QUERY", "https://account.example.com/api/me", kind: "passthrough", rule: "w-2", target: "https://account.example.com",
                                  status: 200, bodies: ["requestBodyReplaced": .bool(true), "responseBodyReplaced": .bool(true)]))
            records.append(record(21, "POST", "https://account.example.com/api/me", kind: "passthrough", rule: "w-2", target: "https://account.example.com",
                                  status: 204, bodies: ["requestBodyReplaced": .bool(true), "responseBodyReplaced": .bool(false),
                                                        "responseBodyNotReplacedStatus": .int(204)]))
            store.navigation.push(.log)
            store.logFeed = RequestFeed(rows: RequestLog.rows(.array(records), rules: Fake.logRules + Fake.rewriteRules,
                                                              timeZone: TimeZone(identifier: "Asia/Seoul")!))
            store.logQuery.filter = .followedRule
            store.logExpanded = store.logRows.first?.id
        }
    },
    // Requests with a GraphQL name: after the method, whole in the opened row;
    // one whose body was too large to read a name from was sent nowhere.
    RenderCase(name: "13s-log-graphql", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.graphQLRules)) { store in
            let time = JSONValue.string(ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_797_000_000)))
            func record(_ more: [String: JSONValue]) -> JSONValue {
                .object(["time": time, "method": .string("POST"), "url": .string("https://api.example.com/graphql"),
                         "durationMilliseconds": .int(140), "failure": .null].merging(more) { _, new in new })
            }
            store.navigation.push(.log)
            store.logFeed = RequestFeed(rows: RequestLog.rows(.array([
                record(["kind": .string("undecidable"), "rule": .object(["id": .string("q-1")]), "status": .int(413),
                        "failure": .string("graphqlBodyTooLarge")]),
                record(["kind": .string("forward"), "rule": .object(["id": .string("q-3")]), "status": .int(200),
                        "target": .string("https://orders-staging.acme.test"),
                        "graphqlOperation": .string("CheckoutSummaryWithShippingOptionsAndDiscounts")]),
                record(["kind": .string("forced"), "rule": .object(["id": .string("q-2")]), "status": .int(500),
                        "graphqlOperation": .string("SaveOrder")]),
            ]), rules: Fake.graphQLRules, timeZone: TimeZone(identifier: "Asia/Seoul")!))
            store.logExpanded = store.logRows.first?.id
        }
    },
    RenderCase(name: "13d-log-empty-on", height: .underCap) {
        panel(Fake.status(.on)) { store in store.navigation.push(.log) }
    },
    RenderCase(name: "13e-log-empty-off", height: .underCap) {
        panel(Fake.status(.off)) { store in store.navigation.push(.log) }
    },
    // Only requests no rule took: the problems are there, the rule filter finds none.
    RenderCase(name: "13f-log-filter-empty", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.logRules)) { store in
            store.navigation.push(.log)
            store.logFeed = RequestFeed(rows: Fake.logRows().filter { $0.rule == .none })
            store.logQuery.filter = .followedRule
        }
    },
    // As many records as the engine keeps: the list scrolls under the filter.
    RenderCase(name: "13g-log-full", height: .atCap) {
        panel(Fake.status(.on, rules: Fake.logRules)) { store in
            store.navigation.push(.log)
            store.logFeed = RequestFeed(rows: Fake.logRows(Fake.fullLog))
        }
    },
    // A part of an address typed in the search: the summary counts what is left.
    RenderCase(name: "13h-log-search", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.logRules)) { store in
            store.navigation.push(.log)
            store.logFeed = RequestFeed(rows: Fake.logRows())
            store.logQuery.search = "API.example"
        }
    },
    // One rule's requests, from its name in an opened row; the chip lets them all back.
    RenderCase(name: "13i-log-rule-filter", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.logRules)) { store in
            store.navigation.push(.log)
            store.logFeed = RequestFeed(rows: Fake.logRows())
            if let row = store.logRows.first(where: { $0.ruleID == "r-2" }) { store.filterLog(byRuleOf: row) }
        }
    },
    RenderCase(name: "13j-log-slowest", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.logRules)) { store in
            store.navigation.push(.log)
            store.logFeed = RequestFeed(rows: Fake.logRows())
            store.logQuery.order = .slowest
        }
    },
    // Paused while a row was open: the three newer requests wait above the list.
    RenderCase(name: "13k-log-paused-new", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.logRules)) { store in
            store.navigation.push(.log)
            let rows = Fake.logRows()
            store.logFeed = RequestFeed(rows: Array(rows.dropFirst(3)))
            store.logExpanded = store.logRows.first?.id
            store.receiveLogRows(rows)
            store.logExpanded = nil
            store.logPaused = true
        }
    },
    // A request no rule took, opened: the button that starts a rule for its host.
    RenderCase(name: "13l-log-add-rule", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.logRules)) { store in
            store.navigation.push(.log)
            store.logFeed = RequestFeed(rows: Fake.logRows())
            store.logQuery.filter = .problems
            store.logExpanded = store.logRows.first { $0.destination == .refused }?.id
        }
    },
    RenderCase(name: "13m-log-cleared", height: .underCap) {
        panel(Fake.status(.on, rules: Fake.logRules)) { store in
            store.navigation.push(.log)
            store.logCleared = true
        }
    },
    RenderCase(name: "04j-on-phone") {
        panel(Fake.phone(Fake.status(.on), devices: ["192.168.0.31"]))
    },
    RenderCase(name: "10a-settings-phone-on") {
        panel(Fake.phone(Fake.status(.on), devices: ["192.168.0.31"])) { store in
            store.openSettings()
            store.settings.cliFolder = "~/.local/bin"
        }
    },
    RenderCase(name: "19-phone-off", height: .underCap) {
        panel(Fake.status(.on)) { store in
            store.navigation.push(.settings)
            store.navigation.push(.phone)
        }
    },
    // The tallest phone screen: a code waiting, two devices in, a failed
    // action above, and the warning a wildcard passthrough rule adds.
    RenderCase(name: "19a-phone-on", height: .underCap) {
        let wide = Rule(id: "r-5", match: .pattern("*.internal.example.com", stripPath: false), target: .passthrough)
        let labels = ["192.168.0.31": PhoneDeviceLabel(kind: .iPhone, model: nil),
                      "192.168.0.47": PhoneDeviceLabel(kind: .android, model: "Pixel 8")]
        return panel(Fake.phone(Fake.status(.on, rules: Fake.rules + [wide]), devices: ["192.168.0.31", "192.168.0.47"], labels: labels,
                                pairing: true)) { store in
            store.navigation.push(.settings)
            store.navigation.push(.phone)
            store.phoneFailure = Copy.failure(.engineFailed)
        }
    },
    // Every way a device line reads: an iPad, a device that has not opened
    // its setup page yet (address alone), and a model at the length limit.
    RenderCase(name: "19d-phone-device-kinds", height: .underCap) {
        let longest = String("Galaxy Z Fold Special Edition 5G".prefix(PhoneDeviceLabel.modelLimit))
        let labels = ["192.168.0.52": PhoneDeviceLabel(kind: .iPad, model: nil),
                      "192.168.0.108": PhoneDeviceLabel(kind: .android, model: longest)]
        return panel(Fake.phone(Fake.status(.on), devices: ["192.168.0.52", "192.168.0.60", "192.168.0.108"], labels: labels)) { store in
            store.navigation.push(.settings)
            store.navigation.push(.phone)
        }
    },
    RenderCase(name: "19b-phone-waiting", height: .underCap) {
        panel(Fake.phone(Fake.status(.on, rules: [Fake.rules[2]]), devices: [], state: .waiting)) { store in
            store.navigation.push(.settings)
            store.navigation.push(.phone)
        }
    },
    RenderCase(name: "19c-phone-closed-network-changed", height: .underCap) {
        panel({ var status = Fake.status(.on); status.phoneEnded = .networkChanged; return status }()) { store in
            store.navigation.push(.settings)
            store.navigation.push(.phone)
        }
    },
    RenderCase(name: "19e-phone-closed-router-unreadable", height: .underCap) {
        panel({ var status = Fake.status(.on); status.phoneEnded = .routerUnreadable; return status }()) { store in
            store.navigation.push(.settings)
            store.navigation.push(.phone)
        }
    },
    RenderCase(name: "19f-phone-off-router-unreadable", height: .underCap) {
        panel(Fake.status(.on)) { store in
            store.navigation.push(.settings)
            store.navigation.push(.phone)
            store.phoneFailure = Copy.failure(.phoneRouterUnreadable)
        }
    },
    RenderCase(name: "14-onboarding-intro") { onboarding(.intro) },
    RenderCase(name: "15-onboarding-certificate") { onboarding(.certificate) },
    RenderCase(name: "16-onboarding-certificate-denied") { onboarding(.certificate, certificate: .failed(Copy.certificateDenied)) },
    // "Renew" from the expiry notice: its own words, and it ends on this step.
    RenderCase(name: "16a-onboarding-renew-working") { onboarding(.certificate, certificate: .working, purpose: .renewal) },
    RenderCase(name: "16b-onboarding-renew-denied") {
        onboarding(.certificate, certificate: .failed(Copy.renewDenied), purpose: .renewal)
    },
    RenderCase(name: "16c-onboarding-renew-done") { onboarding(.certificate, certificate: .done, purpose: .renewal) },
    RenderCase(name: "17-onboarding-cli") { onboarding(.cli, certificate: .done) },
    RenderCase(name: "17a-onboarding-cli-working") { onboarding(.cli, certificate: .done, cli: .working) },
    RenderCase(name: "17b-onboarding-cli-canceled") { onboarding(.cli, certificate: .done, cli: .canceled) },
    RenderCase(name: "17c-onboarding-cli-password-folder") {
        onboarding(.cli, certificate: .done, cli: .installed(CLIInstaller.passwordFolder))
    },
    RenderCase(name: "18-onboarding-cli-no-folder") {
        onboarding(.cli, certificate: .done, cli: .noFolder("export PATH=\"/Applications/Proxy Switch.app/Contents/Resources/bin:$PATH\""))
    },
] }

struct Backdrop: View {
    let scheme: ColorScheme
    var body: some View {
        LinearGradient(
            colors: scheme == .dark
                ? [Color(red: 0.13, green: 0.17, blue: 0.30), Color(red: 0.30, green: 0.16, blue: 0.32)]
                : [Color(red: 0.74, green: 0.83, blue: 0.95), Color(red: 0.95, green: 0.80, blue: 0.86)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }
}

@MainActor
/// The drawn view's size at `scale`, before the backdrop's margin. Drawn to
/// `path` when there is one, else only laid out.
func renderWindow(_ view: AnyView, _ scheme: ColorScheme, scale: CGFloat, to path: String?) throws -> CGSize {
    let framed = AnyView(view.padding(backdropMargin).background(Backdrop(scheme: scheme)).environment(\.colorScheme, scheme)
        .environment(\.displayScale, scale))
    let hosting = NSHostingView(rootView: framed)
    let window = FixedScaleWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    window.scale = scale
    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    window.contentView = hosting
    hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
    hosting.layoutSubtreeIfNeeded()
    let size = hosting.fittingSize
    window.setContentSize(size)
    hosting.frame = NSRect(origin: .zero, size: size)
    hosting.layoutSubtreeIfNeeded()
    // One run-loop turn lets List and other AppKit-backed views draw their rows.
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    hosting.layoutSubtreeIfNeeded()
    let drawn = CGSize(width: size.width - 2 * backdropMargin, height: size.height - 2 * backdropMargin)
    guard let path else {
        window.contentView = nil
        return drawn
    }
    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw CocoaError(.fileWriteUnknown) }
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    window.contentView = nil
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to: URL(fileURLWithPath: path))
    return drawn
}

let backdropMargin: CGFloat = 24

/// A window at a set backing scale, whatever the screens attached are.
/// SwiftUI lays text and edges on the pixel grid, so the scale decides how
/// heights round: a screen at 1x rounds a 719.5 point height up to 720.
final class FixedScaleWindow: NSWindow {
    var scale: CGFloat = 2
    override var backingScaleFactor: CGFloat { scale }
}

/// Every scale a Mac draws the panel at: a height check holds at each.
let checkedScales: [CGFloat] = [2, 1]

/// Each icon state on a strip in the menu bar's colour: a row as it is, a
/// row with the update badge, and the badged row on the pressed item's
/// highlight. A template image is tinted here the way the menu bar tints it.
/// `scale` is pixels per point; the large copy is for looking at the badge.
@MainActor
func renderIcons(_ scheme: ColorScheme, scale: CGFloat, to path: String) throws {
    let cell = NSSize(width: 44, height: 24)
    let rows: [(badge: Bool, pressed: Bool)] = [(false, false), (true, false), (true, true)]
    let size = NSSize(width: cell.width * CGFloat(IconState.allCases.count), height: cell.height * CGFloat(rows.count))
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
        (scheme == .dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.91, alpha: 1)).setFill()
        NSRect(origin: .zero, size: size).fill()
        for (row, kind) in rows.enumerated() {
            let y = size.height - CGFloat(row + 1) * cell.height
            for (index, state) in IconState.allCases.enumerated() {
                let look = IconLooks.look(state)
                guard let image = MenuBarIcon.image(look, updateBadge: kind.badge) else { continue }
                let x = CGFloat(index) * cell.width
                if kind.pressed {
                    (scheme == .dark ? NSColor(white: 1, alpha: 0.25) : NSColor(white: 0, alpha: 0.12)).setFill()
                    NSBezierPath(roundedRect: NSRect(x: x + 6, y: y + 1, width: cell.width - 12, height: cell.height - 2), xRadius: 5, yRadius: 5).fill()
                }
                let drawn = look.tint == .menuBar ? tinted(image, scheme == .dark ? .white : .black) : image
                let origin = NSPoint(x: x + (cell.width - image.size.width) / 2, y: y + (cell.height - image.size.height) / 2)
                drawn.draw(at: origin, from: .zero, operation: .sourceOver, fraction: look.dimmed ? MenuBarIcon.dimmedAlpha : 1)
            }
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to: URL(fileURLWithPath: path))
}

@MainActor
func tinted(_ image: NSImage, _ color: NSColor) -> NSImage {
    let copy = NSImage(size: image.size, flipped: false) { rect in
        image.draw(in: rect)
        color.set()
        rect.fill(using: .sourceAtop)
        return true
    }
    return copy
}

// Every picture is drawn inside this binding, so Copy and the made-up notes
// read the asked-for language.
try Language.$bound.withValue(language) { try MainActor.assumeIsolated {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    // A misspelt symbol draws nothing at all; the table is checked here.
    let missing = IconState.allCases.map { IconLooks.look($0).symbol }.filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }
    // The badge's symbol is inside MenuBarIcon: an image that comes back nil names it.
    let badgeMissing = IconState.allCases.filter { MenuBarIcon.image(IconLooks.look($0), updateBadge: true) == nil }
    guard missing.isEmpty, badgeMissing.isEmpty else {
        FileHandle.standardError.write(Data("render-states: no SF Symbol named \(missing), or no update badge for \(badgeMissing)\n".utf8))
        exit(1)
    }
    for item in allCases() + bodyCases() {
        for (scheme, suffix) in [(ColorScheme.dark, "dark"), (.light, "light")] {
            let path = (folder as NSString).appendingPathComponent(item.name + "-" + suffix + ".png")
            let size = try renderWindow(item.make(), scheme, scale: checkedScales[0], to: path)
            print(path, "\(Int(size.width))x\(Int(size.height))")
            guard let height = item.height else { continue }
            for scale in checkedScales {
                let tall = scale == checkedScales[0] ? size.height : try renderWindow(item.make(), scheme, scale: scale, to: nil).height
                let wrong = switch height {
                case .underCap: tall >= PanelLook.maxHeight
                case .atCap: tall != PanelLook.maxHeight
                }
                if wrong {
                    FileHandle.standardError.write(Data("render-states: \(item.name) is \(tall) tall at \(Int(scale))x against the cap \(PanelLook.maxHeight)\n".utf8))
                    exit(1)
                }
            }
        }
    }
    for (scheme, suffix) in [(ColorScheme.dark, "dark"), (.light, "light")] {
        for (scale, name) in [(CGFloat(2), "00-menu-bar-icons-"), (8, "00-menu-bar-icons-large-")] {
            let path = (folder as NSString).appendingPathComponent(name + suffix + ".png")
            try renderIcons(scheme, scale: scale, to: path)
            print(path)
        }
    }
} }
