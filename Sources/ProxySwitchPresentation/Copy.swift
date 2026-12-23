import Foundation
import ProxySwitchApplication
import ProxySwitchCore

/// Every sentence the app shows, in one place, each in Korean and English
/// side by side through `t(_:_:)`. Which one shows is `Language.current`;
/// kinds and log lines stay in English elsewhere.
public enum Copy {
    public static let appName = "Proxy Switch"

    /// Korean first, then English. Taking both as arguments makes a missing
    /// translation a compile error.
    static func t(_ korean: String, _ english: String) -> String {
        Language.current.text(korean, english)
    }

    // MARK: Problems: what happened, then what to do

    public struct ProblemText: Equatable, Sendable {
        public let cause: String
        /// What to do about it; nil when the cause says it all.
        public let action: String?
    }

    /// One entry per `Problem.Kind`; the switch has no default so a new kind
    /// does not compile until it has its words.
    public static func problem(_ kind: Problem.Kind) -> ProblemText {
        switch kind {
        case .engineExited:
            ProblemText(cause: t("프록시가 갑자기 멈춰서 네트워크 설정을 되돌렸어요", "The proxy stopped unexpectedly, so network settings were restored"),
                        action: t("다시 켜 보세요. 또 멈추면 최근 요청 기록을 확인해 주세요", "Try turning it on again. If it stops again, check Recent Requests"))
        case .engineStartFailed:
            ProblemText(cause: t("프록시를 시작하지 못했어요", "Couldn’t start the proxy"),
                        action: t("설정에서 인증서 상태를 확인하고 다시 켜 보세요", "Check the certificate in Settings, then try again"))
        case .reachCheckFailed:
            ProblemText(cause: t("요청이 프록시를 거치지 않아서 켜지 않았어요", "Requests weren’t going through the proxy, so it stayed off"),
                        action: t("VPN이나 다른 프록시 앱을 끄고 다시 켜 보세요", "Turn off any VPN or other proxy app, then try again"))
        case .systemProxyFailed:
            ProblemText(cause: t("네트워크 프록시 설정을 바꾸지 못했어요", "Couldn’t change the network proxy settings"),
                        action: t("잠시 뒤 다시 켜 보세요", "Try again in a moment"))
        case .systemProxyChanged:
            ProblemText(cause: t("네트워크 프록시 설정이 다른 곳에서 바뀌어서 껐어요", "Another app changed the network proxy settings, so the proxy was turned off"),
                        action: t("다시 켜 보세요. 또 꺼지면 VPN이나 다른 프록시 앱을 확인해 주세요", "Try turning it on again. If it turns off again, check for a VPN or another proxy app"))
        case .restoreIncomplete:
            ProblemText(cause: t("네트워크 프록시 설정을 다 되돌리지 못했어요", "Couldn’t restore all network proxy settings"),
                        action: t("터미널에서 pxs restore 를 실행해 주세요", "Run pxs restore in Terminal"))
        }
    }

    /// The kind's words, except where the restore that came with it left
    /// services behind: then the words say which, and what to do.
    public static func problem(_ problem: Problem) -> ProblemText {
        guard let restore = problem.restore, !restore.isComplete else { return self.problem(problem.kind) }
        let cause: String
        switch problem.kind {
        case .engineExited: cause = t("프록시가 갑자기 멈췄는데 네트워크 설정을 다 되돌리지 못했어요", "The proxy stopped unexpectedly and couldn’t restore all network settings")
        case .restoreIncomplete: cause = self.problem(problem.kind).cause
        default: cause = self.problem(problem.kind).cause + t(". 네트워크 설정도 다 되돌리지 못했어요", ". Some network settings weren’t restored either")
        }
        return ProblemText(cause: cause + remainingSuffix(restore), action: restoreAction)
    }

    static func remainingSuffix(_ restore: RestoreSummary) -> String {
        restore.remaining.isEmpty ? "" : ": " + restore.remaining.joined(separator: ", ")
    }

    public static var restoreAction: String { t("터미널에서 pxs restore 를 실행해 주세요", "Run pxs restore in Terminal") }

    /// The kind's words, except where the error says more by its type: a
    /// timed-out write whose restore left services behind (which, and what to
    /// do), a match clash, and bodies over the total.
    public static func failure(_ error: ControlError) -> String {
        if error.kind == .systemProxyTimedOut, let restore = error.detail?["restore"]?.decoded(as: RestoreSummary.self), !restore.isComplete {
            return t("네트워크 설정 명령이 끝나지 않아서 켜지 않았는데, 네트워크 설정도 다 되돌리지 못했어요",
                     "The network settings command didn’t finish, so the proxy stayed off, and some network settings weren’t restored")
                + remainingSuffix(restore) + ". " + restoreAction
        }
        return error.matchClash.map(matchClash) ?? error.bodyTotal.map(bodyTotal) ?? error.staleEdit.map(staleEdit) ?? failure(error.kind)
    }

    /// What changed elsewhere under an open edit screen, and what saving again does.
    static func staleEdit(_ edit: StaleEdit) -> String {
        let names = edit.values.map(ruleValue).joined(separator: ", ")
        guard !names.isEmpty else {
            return t("편집하는 사이에 다른 곳에서 이 규칙이 바뀌어서 저장하지 않았어요. 다시 저장하면 폼의 값으로 덮어써요",
                     "Not saved. This rule changed elsewhere while you were editing. Save again to replace it with this form")
        }
        return t("편집하는 사이에 다른 곳에서 바뀐 값이 있어서 저장하지 않았어요: \(names). 다시 저장하면 폼의 값으로 덮어써요",
                 "Not saved. Changed elsewhere while you were editing: \(names). Save again to replace the rule with this form")
    }

    static func ruleValue(_ value: RuleValue) -> String {
        switch value {
        case .match: t("패턴(경로 떼기 포함)", "pattern (with its path stripping)")
        case .target: t("대상", "target")
        case .methods: t("메서드", "methods")
        case .graphqlOperations: t("GraphQL 이름", "GraphQL names")
        case .note: t("메모", "note")
        case .group: t("그룹", "group")
        case .keepHost: t("Host 헤더 유지", "original Host header")
        case .rewriteOrigin: t("Origin·Referer 바꾸기", "Origin and Referer rewrite")
        case .cors: t("CORS 허용", "CORS")
        case .cacheOff: t("캐시 끄기", "caching")
        case .headers: t("요청 헤더", "request headers")
        case .dropHeaders: t("없앨 요청 헤더", "removed request headers")
        case .cookies: t("요청 쿠키", "request cookies")
        case .dropCookies: t("없앨 요청 쿠키", "removed request cookies")
        case .replaceRequestBody: t("요청 본문", "request body")
        case .responseHeaders: t("응답 헤더", "response headers")
        case .dropResponseHeaders: t("없앨 응답 헤더", "removed response headers")
        case .responseCookies: t("응답 쿠키", "response cookies")
        case .dropResponseCookies: t("없앨 응답 쿠키", "removed response cookies")
        case .replaceResponseBody: t("응답 본문", "response body")
        case .keepResponseAddresses: t("응답 주소 유지", "kept response addresses")
        case .delayMilliseconds: t("응답 지연", "response delay")
        case .forcedStatus: t("규칙 응답 상태 코드", "rule response status")
        case .forcedBody: t("규칙 응답 본문", "rule response body")
        }
    }

    /// The Controller's total judgment and the form's, in the same words.
    static func bodyTotal(_ total: ControlError.BodyTotal) -> String {
        switch total {
        case .savedRules: ruleProblem(.forcedBodiesTooLarge)
        case .withProject: bodiesTooLargeWithProject
        }
    }

    /// The Controller's match judgment and the form's, in the same words.
    public static func matchClash(_ clash: MatchClash) -> String {
        switch clash {
        case .sameGroup(let rule): rule.graphQLOperations == nil ? matchTaken : matchTakenGraphQL
        case .otherGroups: matchTakenInOtherGroup
        }
    }

    // MARK: Accessibility names

    public static var powerSwitchLabel: String { t("Proxy Switch 켜기", "Turn on Proxy Switch") }
    public static func ruleSwitchLabel(_ pattern: String, note: String?) -> String {
        note.map { t("\($0), \(pattern) 규칙 켜기", "Turn on \($0), \(pattern)") } ?? t("\(pattern) 규칙 켜기", "Turn on \(pattern)")
    }
    /// The rule row's own button, which opens the rule's edit screen.
    public static func ruleEditLabel(_ pattern: String, note: String?) -> String {
        note.map { t("\($0), \(pattern) 규칙 편집", "Edit \($0), \(pattern)") } ?? t("\(pattern) 규칙 편집", "Edit \(pattern)")
    }
    /// What the rule row shows besides its name: read as the edit button's
    /// value, since the button hides the texts inside it.
    public static func ruleRowDetails(_ row: RuleRow) -> String {
        ([row.targetLine] + [row.activity, row.group.map(groupBadgeHelp), row.isCLI ? cliBadgeHelp : nil].compactMap { $0 }).joined(separator: ", ")
    }
    /// "3분 전 · 12회" for a rule that took requests this on period, "아직 요청 없음" for one that took none.
    public static func ruleActivity(_ hit: RuleHit?, now: Date) -> String {
        guard let hit else { return t("아직 요청 없음", "No requests yet") }
        let ago = timeAgo(seconds: Int(now.timeIntervalSince(hit.lastAt)))
        return t("\(ago) · \(hit.count)회", "\(ago) · \(hit.count) \(hit.count == 1 ? "request" : "requests")")
    }
    /// The row's own form of `ruleActivity`: "3m ago · 12×", "5h ago · 1.2k×".
    /// Korean is short already and keeps its words.
    public static func ruleActivityShort(_ hit: RuleHit?, now: Date) -> String {
        guard let hit else { return t("아직 요청 없음", "No requests yet") }
        return ruleActivityTime(hit, now: now) + " · " + countShort(hit.count)
    }
    /// `ruleActivityShort` without the count, for a row with no room for it.
    public static func ruleActivityTime(_ hit: RuleHit?, now: Date) -> String {
        guard let hit else { return t("아직 요청 없음", "No requests yet") }
        return switch Age(seconds: Int(now.timeIntervalSince(hit.lastAt))) {
        case .now: t("방금", "Just now")
        case .minutes(let n): t("\(n)분 전", "\(n)m ago")
        case .hours(let n): t("\(n)시간 전", "\(n)h ago")
        case .days(let n): t("\(n)일 전", "\(n)d ago")
        }
    }
    /// "12회", "12×"; from 1,000 (English) or 10,000 (Korean, which counts in
    /// 만) one decimal rounded down, so a count never reads larger than it is.
    static func countShort(_ count: Int) -> String {
        func cut(_ value: Int, _ unit: Int) -> String {
            let tenths = value * 10 / unit
            return tenths % 10 == 0 || tenths >= 100 ? "\(tenths / 10)" : "\(tenths / 10).\(tenths % 10)"
        }
        let korean = count < 10_000 ? "\(count)회" : count < 100_000_000 ? cut(count, 10_000) + "만회" : cut(count, 100_000_000) + "억회"
        let english = count < 1_000 ? "\(count)×" : count < 1_000_000 ? cut(count, 1_000) + "k×" : cut(count, 1_000_000) + "M×"
        return t(korean, english)
    }
    /// The rule row's methods: three or more read "PUT 외 2", "PUT +2"; fewer as `RuleMethod.text` writes them.
    public static func methodsShort(_ methods: Set<RuleMethod>) -> String {
        methods.count >= 3 ? methodsShortest(methods) : RuleMethod.text(methods)
    }
    /// As `methodsShort`, from two methods on: for a row with little room.
    public static func methodsShortest(_ methods: Set<RuleMethod>) -> String {
        guard methods.count > 1, let first = methods.min() else { return RuleMethod.text(methods) }
        return t("\(first.rawValue) 외 \(methods.count - 1)", "\(first.rawValue) +\(methods.count - 1)")
    }
    /// The rule row's GraphQL names: the first and a count, "GetUser 외 2", "GetUser +2".
    /// Shorter than the methods, as one name can be as long as all of those.
    public static func graphQLShort(_ names: Set<String>) -> String {
        guard names.count > 1, let first = names.min() else { return GraphQLOperation.text(names) }
        return t("\(first) 외 \(names.count - 1)", "\(first) +\(names.count - 1)")
    }
    static func timeAgo(seconds: Int) -> String {
        switch Age(seconds: seconds) {
        case .now: t("방금", "Just now")
        case .minutes(let n): t("\(n)분 전", "\(n) min ago")
        case .hours(let n): t("\(n)시간 전", "\(n) hr ago")
        case .days(let n): t("\(n)일 전", n == 1 ? "1 day ago" : "\(n) days ago")
        }
    }
    /// Whole units, rounded down; a time ahead of now (the clock moved back) is `now`.
    private enum Age {
        case now, minutes(Int), hours(Int), days(Int)

        init(seconds: Int) {
            switch seconds {
            case ..<60: self = .now
            case ..<3600: self = .minutes(seconds / 60)
            case ..<86400: self = .hours(seconds / 3600)
            default: self = .days(seconds / 86400)
            }
        }
    }
    public static var removeHeader: String { t("헤더 지우기", "Remove header") }

    /// The menu-bar item's name for VoiceOver.
    public static func iconLabel(_ state: IconState) -> String {
        switch state {
        case .off: t("Proxy Switch, 꺼짐", "Proxy Switch, off")
        case .turningOn: t("Proxy Switch, 켜는 중", "Proxy Switch, turning on")
        case .on: t("Proxy Switch, 켜짐", "Proxy Switch, on")
        case .turningOff: t("Proxy Switch, 끄는 중", "Proxy Switch, turning off")
        case .problem: t("Proxy Switch, 문제 있음", "Proxy Switch, needs attention")
        }
    }
    /// Added to `iconLabel` while the icon carries the update badge.
    public static var iconLabelUpdate: String { t("업데이트 있음", "update available") }

    public static var trustLost: ProblemText {
        ProblemText(cause: t("인증서 신뢰가 꺼졌어요", "The certificate is no longer trusted"), action: t("인증서를 다시 설치해 주세요", "Reinstall the certificate"))
    }
    public static func localServerDown(_ targets: [String]) -> ProblemText {
        // Which ones is told by the red dots on their rows.
        ProblemText(cause: targets.count == 1
                        ? t("\(targets[0]) 이 응답하지 않아요", "\(targets[0]) isn’t responding")
                        : t("서버 \(targets.count)곳이 응답하지 않아요", "\(targets.count) servers aren’t responding"),
                    action: nil)
    }
    public static func projectRules(count: Int, path: String) -> String {
        t("프로젝트 규칙 \(count)개가 끌 때까지 함께 동작해요 · \(path)",
          (count == 1 ? "1 project rule" : "\(count) project rules") + " active until turned off · \(path)")
    }
    public static var caExpired: ProblemText {
        ProblemText(cause: t("인증서 기간이 끝났어요", "The certificate has expired"), action: t("설정에서 인증서를 다시 만들어 주세요", "Create a new certificate in Settings"))
    }
    /// The panel's notice for a CA in its last days (`CertificateStatus.expiringSoon`).
    public static func certificateExpiring(_ daysLeft: Int) -> String {
        t("인증서가 \(expiryWhen(daysLeft)) 만료돼요", "The certificate expires \(expiryWhen(daysLeft))")
    }
    /// The same, as the settings screen's certificate status.
    public static func certificateExpiringStatus(_ daysLeft: Int) -> String {
        t("\(expiryWhen(daysLeft)) 만료돼요", "Expires \(expiryWhen(daysLeft))")
    }
    /// Days are whole 24-hour spans counted down, so 0 is under a day left.
    private static func expiryWhen(_ daysLeft: Int) -> String {
        switch daysLeft {
        case ...0: t("24시간 안에", "within 24 hours")
        case 1: t("하루 뒤", "in 1 day")
        default: t("\(daysLeft)일 뒤", "in \(daysLeft) days")
        }
    }

    public static func configIssue(_ kind: ConfigIssue.Kind) -> String {
        switch kind {
        case .setAside: t("설정 파일을 읽지 못해서 다른 이름으로 옮겨 두고 빈 설정으로 시작했어요", "Couldn’t read the settings file, so it was set aside and a new one was started")
        case .couldNotSetAside: t("설정 파일을 읽지 못해서 지금은 바꾼 내용을 저장할 수 없어요", "Couldn’t read the settings file, so changes can’t be saved for now")
        case .rejectedEdit: t("설정 파일에 잘못된 내용이 있어서 이전 규칙을 그대로 쓰고 있어요", "The settings file has invalid content, so the previous rules are still in use")
        case .fileMissing: t("설정 파일이 사라졌어요. 지금 규칙은 그대로 쓰고 있어요", "The settings file is missing. The current rules are still in use")
        }
    }

    /// The kind's sentence, then where the file went and what was refused.
    public static func configIssue(_ issue: ConfigIssue) -> String {
        var text = configIssue(issue.kind)
        if let movedTo = issue.movedTo { text += t("\n옮긴 파일: \(movedTo)", "\nMoved to: \(movedTo)") }
        if let error = issue.fileError { text += t("\n이유: ", "\nReason: ") + configFileError(error) }
        for problem in issue.ruleProblems { text += t("\n규칙 \(problem.id): ", "\nRule \(problem.id): ") + ruleProblem(problem.reason) }
        return text
    }

    public static func configFileError(_ error: ConfigFileError) -> String {
        switch error {
        case .notJSON: t("JSON 으로 읽히지 않아요", "It isn’t valid JSON")
        case .missingField(let at): t("\(at) 칸이 없어요", "The \(at) field is missing")
        case .wrongType(let at): t("\(at) 칸의 형식이 맞지 않아요", "The \(at) field has the wrong type")
        case .unknownValue(let at, let value): t("\(at) 칸의 값 \(value) 는 쓸 수 없어요", "The value \(value) isn’t allowed in \(at)")
        case .unsupportedVersion(let version): t("버전 \(version) 파일은 읽을 수 없어요", "Version \(version) files can’t be read")
        case .invalidRules(let problems): problems.map { t("규칙 \($0.id): ", "Rule \($0.id): ") + ruleProblem($0.reason) }.joined(separator: ", ")
        }
    }

    public static func ruleProblem(_ reason: RuleProblem.Reason) -> String {
        switch reason {
        case .idEmpty, .idDuplicate: idProblem
        case .nameInvalid: nameInvalid
        case .nameDuplicate: nameDuplicate
        case .noteInvalid: noteInvalid
        case .groupInvalid: groupInvalid
        case .pattern(let error): patternError(error)
        case .regexDoesNotCompile: regexDoesNotCompile
        case .regexHostsEmpty: regexHostsEmpty
        case .regexHost(let host, let error): "\(host): " + patternError(error)
        case .stripPathWithoutPath: stripPathWithoutPath
        case .stripPrefixInvalid: stripPrefixInvalid
        case .localPortOutOfRange: localPortOutOfRange
        case .remoteURLInvalid: remoteURLInvalid
        case .headerNameInvalid(let name): headerNameInvalid(name)
        case .headerForbidden(let name): headerForbidden(name)
        case .headerDuplicate(let name): headerDuplicate(name)
        case .headerValueInvalid(let name): headerValueInvalid(name)
        case .headerValueMissing(let name): headerValueMissing(name)
        case .responseHeader(let name, let problem): responseHeaderProblem(name, problem)
        case .responseHeadersTooMany: responseHeadersTooMany
        case .responseOptionsOnPassthrough: responseOptionsOnPassthrough
        case .delayOutOfRange: delayOutOfRange
        case .forcedStatusNotAllowed: forcedStatusNotAllowed
        case .forcedStatusNeedsHeader(let name): forcedStatusNeedsHeader(name)
        case .forcedBody(let problem): forcedBodyProblem(problem)
        case .methodsEmpty: t("메서드를 하나 이상 정해야 해요", "Name at least one method")
        case .graphQLOperations(.empty): t("쉼표 사이에 GraphQL 이름을 넣어 주세요", "Enter a GraphQL name between the commas")
        case .graphQLOperations(.notAllowed(let name)):
            t("GraphQL 이름으로 쓸 수 없어요: \(name). 영문자, 숫자, _ 로 \(GraphQLOperation.nameLimit)자까지, 숫자로 시작하지 않게 써 주세요",
              "Not a GraphQL name: \(name). Use up to \(GraphQLOperation.nameLimit) letters, digits and _, not starting with a digit")
        case .graphQLOperations(.tooMany):
            t("GraphQL 이름은 규칙마다 \(GraphQLOperation.countLimit)개까지예요", "A rule can list at most \(GraphQLOperation.countLimit) GraphQL names")
        case .forcedBodiesTooLarge:
            t("규칙 응답 본문, 요청 본문, 응답 본문은 모든 규칙을 합쳐 \(bodySize(RuleBook.forcedBodyTotalLimit))까지예요",
              "Rule response, request and response bodies can add up to at most \(bodySize(RuleBook.forcedBodyTotalLimit)) across all rules")
        case .droppedHeader(let name, let problem): rewriteProblem(name, problem, ko: "헤더", en: "header")
        case .droppedResponseHeader(let name, let problem): rewriteProblem(name, problem, ko: "응답 헤더", en: "response header")
        case .cookie(let name, let problem): rewriteProblem(name, problem, ko: "쿠키", en: "cookie")
        case .responseCookie(let name, let problem): rewriteProblem(name, problem, ko: "응답 쿠키", en: "response cookie")
        case .tooMany(let list): rewriteListTooLong(list)
        case .cookieHeaderWithCookies:
            t("Cookie 헤더를 바꾸거나 지우는 규칙에는 쿠키를 넣거나 뺄 수 없어요", "A rule that sets or removes the Cookie header can’t also set or remove cookies")
        case .requestBody(let problem): replacedBodyProblem(problem, request: true)
        case .responseBody(let problem): replacedBodyProblem(problem, request: false)
        case .headerClearedByBody(let name, let header, let body):
            t("\(body == .request ? "요청" : "응답") 본문을 바꾸는 규칙이라 \(name) \(header == .request ? "요청" : "응답") 헤더는 넣을 수 없어요. 본문을 바꿀 때 지우는 헤더예요",
              "This rule replaces the \(body.rawValue) body, so it can’t set the \(name) \(header.rawValue) header: replacing the body removes it")
        }
    }

    /// A header or cookie entry of a rewrite list; `ko` ends in a vowel, so the particles below fit.
    static func rewriteProblem(_ name: String, _ problem: RewriteProblem, ko: String, en: String) -> String {
        switch problem {
        case .nameInvalid: t("\(ko) 이름을 쓸 수 없어요: \(name)", "Invalid \(en) name: \(name)")
        case .forbidden: t("\(name) \(ko)는 지울 수 없어요", "The \(name) \(en) can’t be removed")
        case .duplicate: t("\(name) \(ko)가 두 번 있어요", "The \(name) \(en) appears twice")
        case .setAndDropped: t("\(name) \(ko)를 넣으면서 지울 수는 없어요", "The \(name) \(en) can’t be both set and removed")
        case .overridesCacheOff: t("캐시 끄기와 \(name) \(ko) 지우기는 함께 쓸 수 없어요", "Cache off and removing the \(name) \(en) can’t be used together")
        case .valueInvalid: t("\(name) \(ko) 값을 쓸 수 없어요", "The \(name) \(en) value isn’t valid")
        case .valueTooLong:
            t("\(name) \(ko) 값은 \(RuleBook.responseHeaderValueLimit)바이트까지예요", "The \(name) \(en) value is limited to \(RuleBook.responseHeaderValueLimit) bytes")
        case .valueMissing: t("\(name) \(ko) 값을 채워 주세요", "Enter a value for the \(name) \(en)")
        }
    }

    static func rewriteListTooLong(_ list: RewriteList) -> String {
        let (ko, en): (String, String) = switch list {
        case .dropHeaders: ("지울 헤더", "headers to remove")
        case .dropResponseHeaders: ("지울 응답 헤더", "response headers to remove")
        case .cookies: ("넣을 쿠키", "cookies to set")
        case .dropCookies: ("뺄 쿠키", "cookies to remove")
        case .responseCookies: ("넣을 응답 쿠키", "response cookies to set")
        case .dropResponseCookies: ("뺄 응답 쿠키", "response cookies to remove")
        }
        return t("\(ko)는 \(RuleBook.responseHeaderLimit)개까지예요", "A rule can list at most \(RuleBook.responseHeaderLimit) \(en)")
    }

    static func replacedBodyProblem(_ problem: ReplacedBodyProblem, request: Bool) -> String {
        let ko = request ? "요청 본문" : "응답 본문"
        let en = request ? "request body" : "response body"
        switch problem {
        case .empty: return t("바꿀 \(ko)이 비어 있어요", "The replacement \(en) is empty")
        case .tooLarge: return t("바꿀 \(ko)은 \(bodySize(RuleBook.forcedBodyLimit))까지예요", "A replacement \(en) can be at most \(bodySize(RuleBook.forcedBodyLimit))")
        case .valueMissing: return t("바꿀 \(ko)을 채워 주세요", "Enter the replacement \(en)")
        case .noMethodSendsBody:
            let methods = RuleMethod.text(RuleBook.requestBodyMethods)
            return t("요청 본문은 \(methods) 요청에만 바꿔요. 메서드에 그중 하나를 넣어 주세요",
                     "A request body is replaced only on \(methods) requests. Add one of them to the methods")
        case .withForcedStatus:
            return t("응답 본문 바꾸기와 규칙 응답은 함께 쓸 수 없어요", "Replacing the response body and a rule response can’t be used together")
        }
    }

    /// Why an action from the panel did not go through.
    public static func failure(_ kind: ControlErrorKind) -> String {
        switch kind {
        case .usage, .invalidRule: t("규칙 내용을 확인해 주세요", "Check the rule")
        case .ambiguousRule: t("같은 패턴의 규칙이 여러 개예요", "More than one rule has this pattern")
        case .notFound: t("그 규칙을 찾지 못했어요", "Couldn’t find that rule")
        // Also an id or name another rule has, and project rules that clash with the saved ones.
        case .ruleConflict: t("다른 규칙이나 프로젝트 규칙과 겹쳐요", "It clashes with another rule or a project rule")
        case .projectNeedsApproval: t("프로젝트 규칙이 다른 서버로 보내거나 헤더나 응답 본문을 정해요. 허용 옵션을 붙여 다시 켜 주세요",
                                      "Project rules send requests to another server, change headers or set a response body. Turn on again with the allow options")
        case .onboardingIncomplete: t("인증서를 먼저 설치해 주세요", "Install the certificate first")
        case .reachCheckFailed: t("요청이 프록시를 거치지 않아서 켜지 않았어요", "Requests weren’t going through the proxy, so it stayed off")
        case .engineFailed: t("프록시를 시작하지 못했어요", "Couldn’t start the proxy")
        case .systemProxyFailed: t("네트워크 프록시 설정을 바꾸지 못했어요", "Couldn’t change the network proxy settings")
        case .systemProxyTimedOut: t("네트워크 설정 명령이 끝나지 않아서 켜지 않고 되돌렸어요. 잠시 뒤 다시 켜 보세요",
                                     "The network settings command didn’t finish, so the proxy stayed off and settings were restored. Try again in a moment")
        case .settingsWriteFailed: t("설정 파일을 저장하지 못했어요", "Couldn’t save the settings file")
        case .settingsUnavailable: t("설정 파일을 읽지 못해서 저장할 수 없어요", "Couldn’t read the settings file, so changes can’t be saved")
        case .appUnreachable, .ownerAlreadyRunning: t("다른 Proxy Switch 가 이미 실행 중이에요", "Another Proxy Switch is already running")
        case .restoreIncomplete: t("네트워크 프록시 설정을 다 되돌리지 못했어요. ", "Couldn’t restore all network proxy settings. ") + restoreAction
        case .shuttingDown: t("Proxy Switch 를 끄는 중이라 바꿀 수 없어요", "Proxy Switch is quitting, so nothing can be changed")
        case .changedSincePreview: t("미리 본 뒤 규칙이 바뀌었어요. 바뀐 내용으로 다시 확인해 주세요", "The rules changed after the preview. Review the changes and try again")
        case .certificateChanging: t("인증서를 바꾸는 중이라 지금은 켤 수 없어요", "The certificate is being changed, so the proxy can’t turn on right now")
        case .phoneNeedsRouting: t("휴대폰은 Proxy Switch 를 켠 동안에만 연결돼요", "Phones can connect only while Proxy Switch is on")
        case .phoneNoNetwork: t("집이나 사무실 같은 사설 네트워크에 연결되어 있지 않아요", "This Mac isn’t on a private network, like one at home or the office")
        case .phoneRouterUnreadable: t("이 네트워크의 라우터를 아직 확인하지 못했어요. 잠시 뒤 다시 켜 보세요",
                                       "Couldn’t identify this network’s router yet. Try turning it on again in a moment")
        case .phonePortInUse: t("다른 앱이 이 포트를 쓰고 있어요. pxs phone on --port 로 다른 포트를 골라 주세요",
                                "Another app is using this port. Choose another with pxs phone on --port")
        case .protocolError, .internalFailure: t("알 수 없는 문제가 생겼어요", "Something went wrong")
        }
    }

    // MARK: Main screen

    public static var emptyTitle: String { t("아직 규칙이 없어요", "No rules yet") }
    public static let emptyExamplePattern = "app.example.com"
    public static let emptyExampleTarget = "localhost:3000"
    public static var addRule: String { t("규칙 추가", "Add rule") }
    public static let cliBadge = "CLI"
    public static var cliBadgeHelp: String { t("CLI로 추가됨", "Added from the CLI") }
    /// The row's group label, the group menu and the form's field all lead with it.
    public static var groupWord: String { t("그룹", "Group") }
    public static func groupBadgeHelp(_ name: String) -> String { "\(groupWord): \(name)" }
    /// Under the pointer: the label's whole name, and where the group is switched.
    public static func groupBadgeTooltip(_ name: String) -> String {
        groupBadgeHelp(name) + "\n" + t("아래 그룹 메뉴에서 한 번에 켜고 꺼요", "Switch it on or off from the group menu below")
    }
    public static var groupInvalid: String {
        t("그룹 이름은 \(RuleGroups.nameLimit)자 이하로, 앞뒤 공백과 제어 문자 없이 써 주세요",
          "Use a group name of up to \(RuleGroups.nameLimit) characters, with no spaces around it and no control characters")
    }
    public static var groupHint: String { t("같은 그룹의 규칙을 한 번에 켜고 꺼요", "Rules in a group switch on and off together") }
    /// In the form's empty group field.
    public static var groupNone: String { t("없음", "None") }
    /// The form's group menu item that takes the rule out of its group.
    public static var groupLeave: String { t("그룹 없음", "No group") }
    /// The button at the end of the form's group field.
    public static var groupChoose: String { t("저장된 그룹에서 고르기", "Choose a saved group") }
    public static var groupsMenu: String { t("규칙 그룹", "Rule groups") }
    public static var groupsMenuHelp: String {
        t("고른 그룹만 켜거나 꺼요. 같은 주소의 규칙이 함께 켜지면 목록에서 위에 있는 규칙이 요청을 받아요",
          "Turns only the chosen group on or off. When rules for one address are on together, the one higher in the list takes the request")
    }
    /// A group's name in the menu, with how much of it is on when that is not all or nothing.
    public static func groupMenuItem(_ group: RuleGroups.Group) -> String {
        switch group.state {
        case .on, .off: group.name
        case .partial: t("\(group.name) (\(group.ruleCount)개 중 \(group.enabledCount)개 켜짐)", "\(group.name) (\(group.enabledCount) of \(group.ruleCount) on)")
        }
    }
    /// The group menu's title: the word, then the groups with any rule on.
    public static func groupsMenuTitle(_ groups: [RuleGroups.Group]) -> String {
        groupsMenuSummary(groups).map { "\(groupWord) \($0)" } ?? groupWord
    }
    /// The groups with any rule on, nil when none has.
    public static func groupsMenuSummary(_ groups: [RuleGroups.Group]) -> String? {
        let active = groups.filter { $0.state != .off }
        guard !active.isEmpty else { return nil }
        return active.map { $0.state == .partial ? t("\($0.name)(일부)", "\($0.name) (partly)") : $0.name }.joined(separator: ", ")
    }
    /// A save was refused while the person was on another screen. `reason` is a sentence of its own.
    public static func keptForm(pattern: String, reason: String) -> String {
        let shown = elided(pattern.trimmingCharacters(in: .whitespaces))
        return t("규칙을 저장하지 못했어요\n\(shown)\n\(reason)", "A rule wasn’t saved\n\(shown)\n\(reason)")
    }
    /// A text of the person's own inside a line of ours, its middle left out when long.
    static func elided(_ text: String) -> String {
        text.count > 40 ? text.prefix(24) + "…" + text.suffix(12) : text
    }
    /// `elided` for a text that may hold anything: what breaks a line, turns
    /// the writing or does not show is written as JSON escapes it. It goes by
    /// scalars, since one character can be made of thousands.
    static func elidedOnOneLine(_ text: String) -> String {
        func cut(_ text: String) -> String {
            let scalars = text.unicodeScalars
            return scalars.count > 40 ? String(scalars.prefix(24)) + "…" + String(scalars.suffix(12)) : text
        }
        // Cut again after, as an escape is longer than what it stands for.
        return cut(cut(text).unicodeScalars.map { scalar in
            switch scalar {
            case "\n": #"\n"#
            case "\r": #"\r"#
            case "\t": #"\t"#
            // Joins the parts of an emoji.
            case "\u{200D}": String(scalar)
            default:
                switch scalar.properties.generalCategory {
                case .control, .format, .lineSeparator, .paragraphSeparator:
                    String(scalar).utf16.map { #"\u"# + String(repeating: "0", count: 4 - String($0, radix: 16).count) + String($0, radix: 16) }.joined()
                default: String(scalar)
                }
            }
        }.joined())
    }
    public static var keptFormReopen: String { t("다시 열기", "Reopen") }
    public static var keptFormDismiss: String { t("알림 지우기", "Dismiss") }
    public static var keptFormDismissHelp: String { t("알림과 함께 입력한 내용도 지워요", "Also discards what you typed") }
    public static var passthroughTarget: String { t("실서버 유지", "Original server") }
    public static var recentRequests: String { t("최근 요청", "Recent requests") }
    public static var settings: String { t("설정", "Settings") }
    public static var quit: String { t("종료", "Quit") }
    public static var turnOn: String { t("켜기", "Turn on") }
    public static var turnOff: String { t("끄기", "Turn off") }
    public static var reachUnknown: String { t("확인 중", "Checking") }
    public static var reachUp: String { t("대상 서버가 응답해요", "Target server is responding") }
    public static var reachDown: String { t("대상 서버가 응답하지 않아요", "Target server isn’t responding") }
    public static var dragToReorder: String { t("끌어서 순서 바꾸기", "Drag to reorder") }

    // MARK: Rule form

    public static var addTitle: String { t("규칙 추가", "Add rule") }
    public static var editTitle: String { t("규칙 편집", "Edit rule") }
    public static var patternLabel: String { t("패턴", "Pattern") }
    public static let patternPlaceholder = "app.example.com/api"
    public static var regexLabel: String { t("정규식", "Regex") }
    public static let regexPlaceholder = "https://app\\.example\\.com/v[0-9]+/.*"
    public static var targetLabel: String { t("대상", "Target") }
    public static let targetPlaceholder = "localhost:3000"
    public static var targetHint: String { t("포트, localhost:포트 또는 https:// 주소", "A port, localhost:port, or an https:// address") }
    public static var targetModeLabel: String { t("보낼 곳", "Send to") }
    // The English pair is shorter than the row's words: each side of the
    // switch has a fixed width (ModeSwitch.segmentWidth at its call site).
    public static var targetModeServer: String { t("다른 서버", "Custom") }
    public static var targetModePassthrough: String { t("실서버 유지", "Original") }
    /// Under the real-server choice while the editor sits right below it.
    public static var passthroughExplained: String {
        t("요청을 원래 가던 서버로 보내요", "Sends requests on to the server they were going to")
    }
    /// Under the real-server choice while the editor is a row further down.
    public static var passthroughExplainedWithRow: String {
        t("요청을 원래 가던 서버로 보내요. 헤더·쿠키·본문은 요청·응답 수정에서 바꿔요",
          "Sends requests on to the server they were going to. Change headers, cookies and bodies in Modify request and response")
    }
    /// As `passthroughExplained` and `passthroughExplainedWithRow`, for a direct answer.
    public static var directExplained: String {
        t("실서버 대신 Proxy Switch가 답해요", "Proxy Switch replies in place of the original server")
    }
    public static var directExplainedWithRow: String {
        t("실서버 대신 Proxy Switch가 답해요. 답은 요청·응답 수정에서 정해요",
          "Proxy Switch replies in place of the original server. Set the answer in Modify request and response")
    }
    // The English is short: it shares a row with the delay.
    public static var answerModeLabel: String { t("응답 방식", "Source") }
    public static var answerModeServer: String { t("서버에서 받기", "Server") }
    public static var answerModeDirect: String { t("여기서 만들기", "This rule") }
    /// Under the mode's row while the rule makes the answer.
    public static var answerModeDirectExplained: String {
        t("서버에 요청을 보내지 않아요. 이 규칙에서 상태 코드와 내용을 정해요", "No request goes to the server. You set the status and content")
    }
    public static var statusLabel: String { t("상태 코드", "Status code") }
    public static var delayLabel: String { t("지연", "Delay") }
    public static var delayPlaceholder: String { t("없음", "None") }
    public static let delayUnit = "ms"
    public static var statusNotANumber: String { t("상태 코드는 숫자로 적어 주세요", "Enter the status code as a number") }
    public static var delayNotANumber: String {
        t("지연은 밀리초 숫자로 적어 주세요", "Enter the delay as a number of milliseconds")
    }
    public static var directDropsUnused: String {
        t("규칙 응답에는 지우기 줄이 쓰이지 않아요", "Lines that remove are not used by a rule response")
    }
    public static var directRequestUnused: String {
        t("요청을 서버에 보내지 않아서 요청 쪽 수정은 쓰이지 않아요", "The request is not sent, so changes to it are not used")
    }
    public static var directNeedsCORS: String {
        t("다른 주소의 페이지가 이 응답을 읽게 하려면 고급의 “CORS 허용”을 켜 주세요. \(corsReaders)만 읽을 수 있어요",
          "“Allow CORS” under Advanced lets pages on \(corsReaders) read this")
    }
    public static var passthroughSendsRequestBody: String {
        t("정해 둔 요청 본문이 로그인한 계정으로 실서버에 가요", "The set request body goes to the real server as you, signed in")
    }
    public static var portSuggestionsLabel: String { t("열려 있는 포트", "Listening now") }
    public static func portSuggestionFill(port: Int, process: String, folder: String) -> String {
        t("대상 칸에 localhost:\(port) 넣기, \(folder) 폴더의 \(process)", "Fill in localhost:\(port), \(process) in \(folder)")
    }
    public static var portHasRule: String { t("이미 이 포트로 보내는 규칙이 있어요", "A rule already sends to this port") }
    public static var noteLabel: String { t("메모", "Note") }
    public static var notePlaceholder: String { t("이 규칙이 무엇인지 적어 두세요 (선택)", "What this rule is for (optional)") }
    public static var advanced: String { t("고급", "Advanced") }
    public static var savingRule: String { t("저장하는 중", "Saving") }
    public static var moveUp: String { t("위로 옮기기", "Move up") }
    public static var moveDown: String { t("아래로 옮기기", "Move down") }
    public static var patternModeLabel: String { t("패턴 종류", "Pattern type") }
    public static var patternModeAddress: String { t("주소", "Address") }
    public static var patternModeRegex: String { t("정규식", "Regex") }
    public static var regexHostsLabel: String { t("적용할 사이트", "Sites") }
    public static var regexHostsHint: String { t("이 사이트로 가는 요청만 정규식으로 검사해요", "Only requests to these sites are checked against the regex") }
    public static let regexHostsPlaceholder = "app.example.com, *.example.com"
    public static var keepHost: String { t("Host 헤더를 원래 사이트 이름으로 보내기", "Send the original site name in the Host header") }
    public static var rewriteOrigin: String { t("Origin·Referer 를 대상 주소로 바꾸기", "Rewrite Origin and Referer to the target") }
    public static var rewriteOriginHint: String { t("대상 서버가 요청이나 HMR을 막을 때 켜세요", "Turn on if the target server blocks requests or HMR") }
    public static var cors: String { t("CORS 허용", "Allow CORS") }
    public static var corsHint: String {
        t("\(corsReaders)에서만 부를 수 있어요", "Only for \(corsReaders)")
    }
    /// The pages CORS opens an answer to, as `ResponsePlan` judges them.
    private static var corsReaders: String {
        t("프록시를 거치는 규칙의 사이트와 localhost", "localhost and sites whose rules go through the proxy")
    }
    public static var cacheOff: String { t("캐시 끄기", "Disable caching") }
    public static var cacheOffHint: String {
        t("고친 파일이 안 보일 때 켜세요. 남은 캐시는 강력 새로고침으로 비워요",
          "Turn on if changes don't show. Hard-reload clears old cache")
    }
    public static var responseAddressesKeptWithPxs: String {
        t("리다이렉트·쿠키 주소는 대상이 보낸 그대로 둬요 (pxs 로 설정)", "Redirect and cookie addresses stay as sent (set with pxs)")
    }
    public static func methodsPhrase(_ methods: String) -> String { t("\(methods) 요청만", "\(methods) only") }
    public static func graphQLPhrase(_ names: String) -> String { t("GraphQL \(names) 요청만", "GraphQL \(names) only") }
    public static var graphQLMenuItem: String { t("GraphQL 이름…", "GraphQL Names…") }
    public static var graphQLLabel: String { t("GraphQL 이름", "GraphQL names") }
    public static let graphQLPlaceholder = "GetUser, SaveOrder"
    public static var graphQLHint: String {
        t("이 이름의 요청만 받아요. 여러 개는 쉼표로 나누고, 비우면 모든 요청이에요",
          "Takes only requests with these names. Separate several with commas; leave blank for every request")
    }
    /// Bytes under 1 KB as bytes, else KB with at most one decimal.
    public static func bodySize(_ bytes: Int) -> String {
        guard bytes >= 1024 else { return t("\(bytes)바이트", bytes == 1 ? "1 byte" : "\(bytes) bytes") }
        let tenths = (bytes * 10 + 512) / 1024
        return (tenths % 10 == 0 ? "\(tenths / 10)" : "\(tenths / 10).\(tenths % 10)") + "KB"
    }
    /// One line for everything only pxs sets: Advanced has no room for two.
    /// One setting gets its sentence; more are listed after one label.
    public static func setWithPxs(_ settings: [PxsSetting]) -> String? {
        switch settings.count {
        case 0: nil
        case 1: pxsSentence(settings[0])
        default: t("pxs 로 설정: ", "Set with pxs: ") + settings.map(pxsPhrase).joined(separator: ", ")
        }
    }
    /// A setting alone on the Advanced line.
    static func pxsSentence(_ setting: PxsSetting) -> String {
        switch setting {
        case .keptAddresses: responseAddressesKeptWithPxs
        // The editor holds these, so the line never does (`RuleForm.setWithPxs`).
        case .droppedHeaders, .requestCookies, .droppedCookies, .requestBody, .responseHeaders, .droppedResponseHeaders,
             .responseCookies, .droppedResponseCookies, .responseBody: pxsPhrase(setting)
        }
    }
    /// A setting in the Advanced line's list, and in the address test's "adds".
    public static func pxsPhrase(_ setting: PxsSetting) -> String {
        switch setting {
        case .droppedHeaders(let n): t("요청 헤더 \(n)개 지움", "\(counted(n, "request header")) removed")
        case .requestCookies(let n): t("요청 쿠키 \(n)개", counted(n, "request cookie"))
        case .droppedCookies(let n): t("요청 쿠키 \(n)개 뺌", "\(counted(n, "request cookie")) removed")
        case .requestBody(let bytes?): t("요청 본문 교체(\(bodySize(bytes)))", "request body replaced (\(bodySize(bytes)))")
        case .requestBody(nil): t("요청 본문 교체(글 빠짐)", "request body replaced (text left out)")
        case .responseHeaders(let n): t("응답 헤더 \(n)개", counted(n, "response header"))
        case .droppedResponseHeaders(let n): t("응답 헤더 \(n)개 지움", "\(counted(n, "response header")) removed")
        case .responseCookies(let n): t("응답 쿠키 \(n)개", counted(n, "response cookie"))
        case .droppedResponseCookies(let n): t("응답 쿠키 \(n)개 뺌", "\(counted(n, "response cookie")) removed")
        case .keptAddresses: t("리다이렉트·쿠키 주소 그대로", "addresses as sent")
        case .responseBody(let bytes): t("응답 본문 교체(\(bodySize(bytes)))", "response body replaced (\(bodySize(bytes)))")
        }
    }
    /// "1 request header", "2 request headers": every noun counted here takes an s.
    static func counted(_ count: Int, _ noun: String) -> String { count == 1 ? "1 \(noun)" : "\(count) \(noun)s" }
    /// Under the response cookies of a rule that sets one.
    public static var responseCookiesStay: String {
        t("응답 쿠키는 규칙을 꺼도 남고, 같은 이름의 운영 쿠키를 덮어써요",
          "Response cookies outlive the rule and replace live ones of the same name")
    }
    public static var methodsLabel: String { t("메서드", "Methods") }
    /// The methods menu with nothing chosen: the rule takes every method.
    /// The same in both languages, in capitals like the method names around it.
    public static let methodsAny = "ANY"
    /// What VoiceOver says for `methodsAny`.
    public static var methodsAll: String { t("모든 메서드", "All methods") }
    /// The method menus, top to bottom, a divider between groups: the methods
    /// that carry an API's work, QUERY beside GET as the other read, then the rest.
    /// Only the menus' order; lists of methods are written in `allCases` order.
    public static let methodMenuGroups: [[RuleMethod]] = [
        [.GET, .QUERY, .POST, .PUT, .PATCH, .DELETE],
        [.HEAD, .OPTIONS],
    ]
    public static var methodsHelp: String {
        t("고른 메서드의 요청만 이 규칙이 받아요. 고르지 않으면 모든 메서드예요", "The rule takes only requests with the chosen methods, or every method when none is chosen")
    }
    /// Under a second in milliseconds, else in seconds with only the
    /// decimals it needs: 1500 is "1.5초", short enough for a rule row.
    public static func delayLength(_ milliseconds: Int) -> String {
        guard milliseconds >= 1000 else { return "\(milliseconds)ms" }
        var seconds = String(milliseconds / 1000)
        var fraction = String(String(milliseconds % 1000).reversed()).padding(toLength: 3, withPad: "0", startingAt: 0)
        fraction = String(fraction.reversed())
        while fraction.hasSuffix("0") { fraction.removeLast() }
        if !fraction.isEmpty { seconds += "." + fraction }
        return t("\(seconds)초", "\(seconds)s")
    }
    public static func delayPhrase(_ milliseconds: Int) -> String { t("\(delayLength(milliseconds)) 지연", "\(delayLength(milliseconds)) delay") }
    public static func forcedStatusPhrase(_ status: Int) -> String { t("\(status) 규칙 응답", "rule response \(status)") }
    /// `forcedStatusPhrase` as a rule row shows it: the row has little room, and
    /// the words must not read as the server having answered the status.
    public static func forcedStatusShort(_ status: Int) -> String { t("\(status) 응답 생성", "\(status) (rule)") }
    /// What a rule row says of an answer that is not the target's own as it
    /// comes: nil when nothing is set. A made status leads, so a line cut
    /// short still shows it. `short`: as the row shows it, with a delay of a
    /// second or more rounded to a tenth, rather than as VoiceOver reads it.
    public static func ruleRowResponse(delayMilliseconds: Int?, forcedStatus: Int?, replacesResponseBody: Bool = false, short: Bool = false) -> String? {
        let delay = delayMilliseconds.map { short && $0 >= 1000 ? ($0 + 50) / 100 * 100 : $0 }
        let parts = [forcedStatus.map(short ? forcedStatusShort : forcedStatusPhrase), delay.map(delayPhrase),
                     replacesResponseBody ? t("본문 교체", "body replaced") : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    public static var headerNamePlaceholder: String { t("이름", "Name") }
    public static var headerValuePlaceholder: String { t("값", "Value") }
    public static var addHeader: String { t("헤더 추가", "Add header") }

    // MARK: Request and response editor

    /// The two add choices; the second opens the add screen with the editor under the target.
    public static var addTargetRule: String { t("대상 서버 변경", "Change target server") }
    public static var addRewriteRule: String { t("요청·응답 수정", "Modify request and response") }
    /// The form's row and the editor's own screen.
    public static var rewriteTitle: String { t("요청·응답 수정", "Modify request and response") }
    public static var rewriteRowHint: String { t("헤더, 쿠키, 본문을 바꿔요", "Changes headers, cookies and bodies") }
    public static var rewriteTabsLabel: String { t("요청과 응답", "Request and response") }
    public static func rewriteTab(_ side: MessageSide) -> String {
        side == .request ? t("요청", "Request") : t("응답", "Response")
    }
    /// What VoiceOver adds to a tab: how many settings it holds and whether one is wrong.
    public static func rewriteTabValue(count: Int, hasErrors: Bool) -> String {
        let settings = count == 0 ? t("설정 없음", "nothing set") : t("설정 \(count)개", count == 1 ? "1 setting" : "\(count) settings")
        return hasErrors ? settings + t(", 오류 있음", ", has errors") : settings
    }
    public static func rewriteSection(_ section: RewriteSection) -> String {
        switch section {
        case .headers: t("헤더", "Headers")
        case .cookies: t("쿠키", "Cookies")
        case .body: t("본문", "Body")
        }
    }
    /// The design's words: a header is set or removed, a cookie put in or taken out.
    public static func rewriteAction(_ action: RewriteAction, _ section: RewriteSection) -> String {
        switch (action, section) {
        case (.set, .cookies): t("넣기", "Set")
        case (.drop, .cookies): t("빼기", "Remove")
        case (.set, _): t("바꾸기", "Set")
        case (.drop, _): t("지우기", "Remove")
        }
    }
    /// What one row is, as VoiceOver names its fields and buttons.
    static func rewriteNoun(_ section: RewriteSection, _ side: MessageSide) -> (ko: String, en: String) {
        switch (section, side) {
        case (.cookies, .request): ("요청 쿠키", "request cookie")
        case (.cookies, .response): ("응답 쿠키", "response cookie")
        case (_, .request): ("요청 헤더", "request header")
        case (_, .response): ("응답 헤더", "response header")
        }
    }
    /// "요청 헤더 2 이름": rows told apart by their place, which stays while names are typed.
    public static func rewriteNameLabel(_ section: RewriteSection, _ side: MessageSide, row: Int) -> String {
        let noun = rewriteNoun(section, side)
        return t("\(noun.ko) \(row) 이름", "Name of \(noun.en) \(row)")
    }
    public static func rewriteValueLabel(_ section: RewriteSection, _ side: MessageSide, row: Int) -> String {
        let noun = rewriteNoun(section, side)
        return t("\(noun.ko) \(row) 값", "Value of \(noun.en) \(row)")
    }
    public static func rewriteActionLabel(_ section: RewriteSection, _ side: MessageSide, row: Int) -> String {
        let noun = rewriteNoun(section, side)
        return t("\(noun.ko) \(row) 동작", "Action of \(noun.en) \(row)")
    }
    public static func rewriteDeleteRow(_ section: RewriteSection, _ side: MessageSide, row: Int, name: String) -> String {
        let noun = rewriteNoun(section, side)
        let named = name.isEmpty ? "" : " (\(name))"
        return t("\(noun.ko) \(row)\(named) 줄 삭제", "Delete \(noun.en) \(row)\(named)")
    }
    public static var addCookie: String { t("쿠키 추가", "Add cookie") }
    /// A Set-Cookie line after its name: attributes go in the same field.
    public static let responseCookieValuePlaceholder = "on; Path=/; Max-Age=3600"
    public static var rewriteValueMissing: String { t("빠진 값", "Left out") }
    public static var rewriteValuesMissing: String {
        t("내보낼 때 빠진 값이 있어요. 채워야 규칙을 켤 수 있어요", "Values were left out at export. Fill them in to turn the rule on")
    }
    public static var rewriteBodyMissing: String {
        t("내보낼 때 본문이 빠졌어요. 채워야 규칙을 켤 수 있어요", "The body was left out at export. Fill it in to turn the rule on")
    }
    public static var rewriteNameMissing: String {
        t("이름이 빈 줄이 있어요. 이름을 넣거나 줄을 삭제해 주세요", "A row has no name. Enter one or delete the row")
    }
    public static var bodyKeep: String { t("그대로", "Keep") }
    public static var bodyReplace: String { t("바꾸기", "Replace") }
    /// The body choice of a direct answer, which has no body of the server's to keep.
    public static var bodyNone: String { t("없음", "None") }
    public static var bodyWrite: String { t("쓰기", "Write") }
    public static func bodyChoiceLabel(_ side: MessageSide) -> String {
        side == .request ? t("요청 본문", "Request body") : t("응답 본문", "Response body")
    }
    public static func bodyTextLabel(_ side: MessageSide, direct: Bool = false) -> String {
        if side == .response, direct { return bodyChoiceLabel(side) }
        return side == .request ? t("바꿀 요청 본문", "Replacement request body") : t("바꿀 응답 본문", "Replacement response body")
    }
    /// The formats' names are the same in both languages.
    public static func bodyFormat(_ format: BodyFormat) -> String {
        switch format {
        case .json: "JSON"
        case .graphQL: "GraphQL"
        case .text: "Text"
        case .html: "HTML"
        case .xml: "XML"
        case .javaScript: "JavaScript"
        case .form: "x-www-form-urlencoded"
        }
    }
    /// "자동 · JSON": `sent` is what the engine sends the body as; nil while there is no body yet.
    public static func bodyAutomatic(_ sent: BodyFormat?) -> String {
        let automatic = t("자동", "Auto")
        return sent.map { "\(automatic) · \(bodyFormat($0))" } ?? automatic
    }
    /// A Content-Type the menu does not know, as it is written, its middle
    /// left out when long.
    public static func bodyOtherType(_ value: String) -> String {
        value.allSatisfy(\.isWhitespace) ? t("값 없음", "No value") : elided(value)
    }
    public static func bodyFormatLabel(_ side: MessageSide) -> String {
        side == .request ? t("요청 본문 형식", "Request body type") : t("응답 본문 형식", "Response body type")
    }
    public static var bodyFormatHelp: String { t("고르면 Content-Type 헤더도 함께 맞춰요", "Also sets the Content-Type header") }
    public static var bodyIndent: String { t("정렬", "Format") }
    public static var bodyIndentHelp: String {
        t("JSON 들여쓰기만 맞춰요. 키 순서와 값은 그대로예요", "Lays out the JSON. Key order and values stay as they are")
    }
    /// The format button left the text alone: laid out, it would be `bytes` long.
    public static func bodyIndentOverLimit(bytes: Int) -> String {
        let over = (bytes - RuleBook.forcedBodyLimit).formatted(.number.locale(Locale(identifier: "en_US")))
        return t("정렬하면 본문이 한도 \(bodySize(RuleBook.forcedBodyLimit))를 \(over)바이트 넘어서 그대로 뒀어요",
                 "Left as it is: formatted, it would be \(over) bytes over the \(bodySize(RuleBook.forcedBodyLimit)) limit")
    }
    public static var bodyEnlarge: String { t("크게 보기", "Enlarge") }
    public static func bodyEnlargeLabel(_ side: MessageSide) -> String {
        side == .request ? t("요청 본문 크게 보기", "Enlarge the request body") : t("응답 본문 크게 보기", "Enlarge the response body")
    }
    /// What is wrong with a JSON body, then how it goes out all the same. A
    /// long type is cut: `jsonProblemHelp` has it whole. `sentType`: nil for a
    /// body that is not sent.
    public static func jsonProblem(_ problem: JSONProblem, sentType: String?) -> String {
        let what = switch problem {
        case .line(let line): t("\(line)번째 줄부터 JSON으로 읽을 수 없어요.", "This stops being JSON at line \(line).")
        case .endsEarly: t("JSON이 끝나기 전에 글이 끝나요.", "The text ends before the JSON does.")
        case .trailingComma(let line): t("\(line)번째 줄에 끝 쉼표가 있어요.", "There’s a trailing comma on line \(line).")
        case .sentAsText: t("JSON 문법은 맞지만 앱이 JSON으로 다루지 못하는 값이 있어요.", "This is valid JSON, but it holds a value the app can’t handle as JSON.")
        }
        guard let sentType else { return what }
        // As the engine compares: the type alone, its parameters aside.
        let type = elided(String(sentType.prefix { $0 != ";" }))
        if case .trailingComma = problem, BodyFormat(contentType: sentType) == .json {
            return what + " " + t("\(type) 형식으로 나가지만 브라우저는 읽지 못해요", "It goes out as \(type), but browsers can’t read it")
        }
        return what + " " + t("이대로 저장하면 \(type) 형식으로 나가요", "Saved as is, it goes out as \(type)")
    }
    /// The whole type under the pointer, where the line above cuts it.
    public static func jsonProblemHelp(sentType: String) -> String { "Content-Type: " + sentType }
    /// Why a form body is edited as text rather than as rows.
    public static var formBodyAsText: String {
        t("항목이 \(RewriteBody.fieldLimit)개를 넘거나 본문이 너무 길면 글로 고쳐요",
          "Over \(RewriteBody.fieldLimit) fields, or too long a body, is edited as text")
    }
    public static var graphQLQuery: String { t("쿼리", "Query") }
    public static var graphQLVariables: String { t("변수 (JSON)", "Variables (JSON)") }
    /// The two areas as VoiceOver names them.
    public static var graphQLQueryLabel: String { t("바꿀 요청 본문의 쿼리", "Replacement request body, query") }
    public static var graphQLVariablesLabel: String { t("바꿀 요청 본문의 변수", "Replacement request body, variables") }
    /// `jsonProblem`, for a body whose variables are the only part that can break it.
    public static func variablesProblem(_ problem: JSONProblem, sentType: String?) -> String {
        guard problem != .sentAsText else { return jsonProblem(problem, sentType: sentType) }
        return t("변수: ", "Variables: ") + jsonProblem(problem, sentType: sentType)
    }
    public static var variablesNoObject: String {
        t("변수가 JSON 객체가 아니에요. { }로 감싼 값이어야 서버가 받아요", "The variables aren’t a JSON object. Servers take only a value in { }")
    }
    /// Variables that end before their text does: `{}, "operationName": "A"`.
    public static var variablesBecomeKeys: String {
        t("변수 칸에 쓴 글의 뒷부분이 변수가 아니라 본문의 다른 키로 들어가요. 변수만 { } 하나로 써 주세요",
          "The end of this text goes into the body as other keys, not as variables. Keep to the variables, in one { }")
    }
    public static func strayOperationName(_ name: String) -> String {
        let shown = elidedOnOneLine(name)
        return t("본문의 operationName이 \(shown)인데, 쿼리에 그 이름의 operation이 없어요",
                 "The body’s operationName is \(shown), but the query has no operation with that name")
    }
    /// Under a GraphQL body of a rule without GraphQL names.
    public static var graphQLBodyTakesEveryRequest: String {
        t("이 규칙이 본문을 바꾸는 요청은 모두 이 쿼리로 나가요. 패턴 옆 메뉴의 “\(graphQLMenuItem)”으로 좁힐 수 있어요",
          "Every request whose body this rule replaces goes out with this query. Narrow it with “\(graphQLMenuItem)” in the menu by the pattern")
    }
    /// Why the menu's GraphQL left the body as it was.
    public static func graphQLRefused(_ refusal: GraphQLRefusal) -> String {
        let why = switch refusal {
        case .unreadable: t("본문을 GraphQL이나 JSON으로 읽을 수 없어요.", "The body doesn’t read as GraphQL or JSON.")
        case .noQuery: t("본문이 query 글을 담은 JSON 객체가 아니에요.", "The body isn’t a JSON object with a query text.")
        case .repeatedKey: t("본문에 같은 키가 두 번 있거나, 읽을 수 없는 키가 있어요.", "The body has the same key twice, or a key that can’t be read.")
        case .halfCharacter: t("query에 반쪽짜리 문자(\\ud800 같은 것)가 있어요.", "The query holds half a character, such as \\ud800.")
        case .tooLong: t("본문이 너무 길어요.", "The body is too long.")
        }
        return t("GraphQL로 바꾸지 않고 그대로 뒀어요. ", "Left as it is, not as GraphQL. ") + why
    }
    public static var addFieldAtLimit: String {
        t("칸으로는 항목을 \(RewriteBody.fieldLimit)개까지 고쳐요. 더 넣으려면 크게 보기에서 글로 적어 주세요",
          "Rows go up to \(RewriteBody.fieldLimit) fields. To add more, type them as text in Enlarge")
    }
    public static var addField: String { t("항목 추가", "Add field") }
    public static func fieldNameLabel(_ row: Int) -> String { t("본문 항목 \(row) 이름", "Name of body field \(row)") }
    public static func fieldValueLabel(_ row: Int) -> String { t("본문 항목 \(row) 값", "Value of body field \(row)") }
    public static func fieldDeleteRow(_ row: Int, name: String) -> String {
        let named = name.isEmpty ? "" : " (\(name))"
        return t("본문 항목 \(row)\(named) 줄 삭제", "Delete body field \(row)\(named)")
    }
    /// "12바이트 / 64KB": the body's size against `RuleBook.forcedBodyLimit`.
    /// Over it, how many bytes too many to the byte: the sizes are rounded, so
    /// a body one byte over reads "64KB / 64KB".
    public static func bodySizeOfLimit(_ bytes: Int) -> String {
        let limit = RuleBook.forcedBodyLimit
        let size = "\(bodySize(bytes)) / \(bodySize(limit))"
        guard bytes > limit else { return size }
        let over = (bytes - limit).formatted(.number.locale(Locale(identifier: "en_US")))
        return size + t(", \(over)바이트 넘음", bytes - limit == 1 ? ", 1 byte over" : ", \(over) bytes over")
    }
    /// The form row's words for what the editor changes, request side first.
    public static func rewriteSummary(request: RewriteCount, response: RewriteCount) -> String {
        var parts: [String] = []
        for (count, ko, en) in [(request, "요청", "request"), (response, "응답", "response")] {
            if count.answersDirectly { parts.append(t("규칙 응답", "Rule response")) }
            if count.delays { parts.append(t("지연", "delay")) }
            if count.headers > 0 { parts.append(t("\(ko) 헤더 \(count.headers)", counted(count.headers, "\(en) header"))) }
            if count.cookies > 0 { parts.append(t("\(ko) 쿠키 \(count.cookies)", counted(count.cookies, "\(en) cookie"))) }
            if count.body { parts.append(t("\(ko) 본문", "\(en) body")) }
        }
        return parts.isEmpty ? t("바꾸는 것 없음", "Nothing changed") : parts.joined(separator: " · ")
    }
    public static var rewriteHasErrors: String { t("고칠 곳이 있어요", "Needs a fix") }
    public static var rewriteSavedFromForm: String { t("저장은 규칙 화면에서 해요", "Save from the rule screen") }
    public static var done: String { t("완료", "Done") }
    public static var save: String { t("저장", "Save") }
    public static var cancel: String { t("취소", "Cancel") }
    public static var delete: String { t("규칙 삭제", "Delete rule") }
    public static var duplicate: String { t("복제", "Duplicate") }
    /// VoiceOver's name for the edit screen's "복제", which shows no object.
    public static var duplicateRule: String { t("규칙 복제", "Duplicate rule") }
    public static var duplicateHelp: String { t("이 규칙의 설정을 그대로 채운 새 규칙을 열어요", "Opens a new rule with this rule’s settings filled in") }
    public static var duplicateSamePattern: String {
        t("복제한 규칙과 패턴이 같아요. 다른 패턴을 넣거나, 메서드나 GraphQL 이름을 겹치지 않게 골라 주세요",
          "This is the pattern of the rule you duplicated. Enter a different one, or choose methods or GraphQL names it doesn’t take")
    }
    public static var matchTaken: String {
        t("같은 패턴에 이 메서드를 받는 규칙이 이미 있어요. 다른 패턴이나 메서드를 골라 주세요",
          "Another rule already takes this pattern with one of these methods. Choose another pattern or other methods")
    }
    /// As `matchTaken`, between two rules with GraphQL names.
    static var matchTakenGraphQL: String {
        t("같은 패턴에 이 GraphQL 이름을 받는 규칙이 이미 있어요. 다른 이름이나 패턴, 메서드를 골라 주세요",
          "Another rule already takes this pattern with one of these GraphQL names and methods. Choose other names, another pattern or other methods")
    }
    /// The form's own rule fits the saved rules' total; the project rules in force take it over.
    public static var bodiesTooLargeWithProject: String {
        t("켜진 프로젝트 규칙까지 합치면 규칙 응답 본문, 요청 본문, 응답 본문이 \(bodySize(RuleBook.forcedBodyTotalLimit))를 넘어요",
          "With the project rules in force, rule response, request and response bodies add up to more than \(bodySize(RuleBook.forcedBodyTotalLimit))")
    }
    public static var matchTakenInOtherGroup: String {
        t("다른 그룹에서 켜진 규칙이 같은 패턴과 메서드를 받고 있어요", "An on rule in another group already takes this pattern with one of these methods")
    }
    /// The rule an edit screen was opened on was deleted before its save.
    public static var editedRuleGone: String {
        t("편집하던 규칙이 그사이 지워져서 저장하지 않았어요. 필요하면 새 규칙으로 추가해 주세요",
          "The rule you were editing was deleted meanwhile, so nothing was saved. Add it as a new rule if you still need it")
    }
    public static var back: String { t("뒤로", "Back") }
    public static var ruleOn: String { t("이 규칙 켜기", "Turn on this rule") }

    // MARK: Field errors, from Core's checks

    public static func patternError(_ error: PatternError) -> String {
        switch error {
        case .empty: t("패턴을 적어 주세요", "Enter a pattern")
        case .surroundingWhitespace: t("앞뒤 공백을 지워 주세요", "Remove spaces at the start and end")
        case .notAURL: t("주소 모양이 아니에요. 예: app.example.com/api", "This isn’t an address. Example: app.example.com/api")
        case .unsupportedScheme(let scheme): t("\(scheme) 는 쓸 수 없어요. http, https, ws, wss 만 돼요", "\(scheme) isn’t supported. Use http, https, ws, or wss")
        case .hostInvalid(let host): t("호스트 이름이 올바르지 않아요: \(host)", "Invalid host name: \(host)")
        case .portOutOfRange: t("포트는 1부터 65535 사이여야 해요", "The port must be between 1 and 65535")
        case .userInfoNotAllowed: t("사용자 이름이나 암호는 넣을 수 없어요", "A user name or password isn’t allowed")
        case .queryNotAllowed: t("? 뒤의 쿼리는 넣을 수 없어요. 경로 아래 전부가 걸려요", "A query after ? isn’t allowed. Everything under the path matches")
        case .fragmentNotAllowed: t("# 뒤는 넣을 수 없어요", "Nothing is allowed after #")
        case .wildcardInPath: t("* 는 호스트 맨 앞에만 쓸 수 있어요", "* can only go at the start of the host")
        case .wildcardTooBroad(let host): t("\(host) 는 범위가 너무 넓어요. *. 뒤에 example.com 처럼 점이 들어간 도메인을 적어 주세요",
                                            "\(host) is too broad. After *., enter a domain with a dot, like example.com")
        case .hostHasNoASCIIForm(let host): t("호스트 이름을 xn-- 로 시작하는 영문 형태로 바꿀 수 없어요(라벨이 63자를 넘는 등): \(host)",
                                              "The host name can’t be converted to its xn-- ASCII form (for example, a label is over 63 characters): \(host)")
        }
    }

    public static var targetInvalid: String { t("포트, localhost:포트, http(s) 주소, passthrough 중 하나를 적어 주세요", "Enter a port, localhost:port, an http(s) address, or passthrough") }
    public static var nameInvalid: String { t("이름이 너무 길거나 쓸 수 없는 글자가 있어요", "The name is too long or has characters that aren’t allowed") }
    public static var nameDuplicate: String { t("같은 이름의 규칙이 이미 있어요", "A rule with this name already exists") }
    public static var noteInvalid: String { t("메모는 한 줄로, \(RuleBook.noteLimit)자까지 적어 주세요", "A note can be up to \(RuleBook.noteLimit) characters, on one line") }
    public static var regexDoesNotCompile: String { t("정규식을 읽지 못했어요", "The regex isn’t valid") }
    public static var regexHostsEmpty: String { t("정규식 규칙은 적용할 사이트를 하나 이상 적어야 해요", "A regex rule needs at least one site") }
    public static var stripPathWithoutPath: String { t("패턴에 빼고 보낼 경로가 없어요", "The pattern has no path to strip") }
    public static var stripPrefixInvalid: String { t("경로 앞부분은 / 로 시작하고 / 로 끝나지 않아야 해요", "The path prefix must start with / and not end with /") }
    public static var localPortOutOfRange: String { t("포트는 1부터 65535 사이여야 해요", "The port must be between 1 and 65535") }
    public static var remoteURLInvalid: String {
        t("경로 없는 http(s) 주소를 적어 주세요. 예: https://staging.example.com", "Enter an http(s) address without a path. Example: https://staging.example.com")
    }
    public static func headerNameInvalid(_ name: String) -> String { t("헤더 이름을 쓸 수 없어요: \(name)", "Invalid header name: \(name)") }
    public static func headerForbidden(_ name: String) -> String { t("\(name) 헤더는 바꿀 수 없어요", "The \(name) header can’t be changed") }
    public static func headerDuplicate(_ name: String) -> String { t("\(name) 헤더가 두 번 있어요", "The \(name) header appears twice") }
    public static func headerValueInvalid(_ name: String) -> String { t("\(name) 헤더 값에 줄바꿈을 넣을 수 없어요", "The \(name) header value can’t contain line breaks") }
    public static func headerValueMissing(_ name: String) -> String { t("\(name) 헤더 값을 채워 주세요", "Enter a value for the \(name) header") }
    public static var idProblem: String { t("규칙 ID 가 올바르지 않아요", "A rule ID isn’t valid") }
    public static func responseHeaderProblem(_ name: String, _ problem: ResponseHeaderProblem) -> String {
        switch problem {
        case .nameInvalid: t("응답 헤더 이름을 쓸 수 없어요: \(name)", "Invalid response header name: \(name)")
        case .forbidden: t("\(name) 응답 헤더는 바꿀 수 없어요", "The \(name) response header can’t be changed")
        case .duplicate: t("\(name) 응답 헤더가 두 번 있어요", "The \(name) response header appears twice")
        case .valueInvalid: t("\(name) 응답 헤더 값에 줄바꿈을 넣을 수 없어요", "The \(name) response header value can’t contain line breaks")
        case .valueTooLong:
            t("\(name) 응답 헤더 값은 \(RuleBook.responseHeaderValueLimit)바이트까지예요", "The \(name) response header value is limited to \(RuleBook.responseHeaderValueLimit) bytes")
        case .overridesCacheOff: t("캐시 끄기와 \(name) 응답 헤더는 함께 쓸 수 없어요", "Cache off and the \(name) response header can’t be used together")
        }
    }
    public static var responseHeadersTooMany: String {
        t("응답 헤더는 \(RuleBook.responseHeaderLimit)개까지예요", "A rule can set at most \(RuleBook.responseHeaderLimit) response headers")
    }
    public static var responseOptionsOnPassthrough: String {
        t("실서버 유지 규칙은 캐시 끄기·주소 그대로 두기를 쓸 수 없고, CORS는 규칙 응답일 때만 써요",
          "An Original server rule can’t use cache off or kept addresses, and takes CORS only with a rule response")
    }
    public static var delayOutOfRange: String {
        t("지연은 1부터 \(RuleBook.delayLimitMilliseconds)ms 까지예요", "The delay must be between 1 and \(RuleBook.delayLimitMilliseconds) ms")
    }
    public static var forcedStatusNotAllowed: String {
        let ranges = RuleBook.forcedStatusRanges.map { "\($0.lowerBound)~\($0.upperBound)" }.joined(separator: ", ")
        let excluded = RuleBook.forcedStatusExcluded.sorted().map(String.init).joined(separator: ", ")
        return t("규칙 응답의 상태 코드는 \(ranges) 예요 (\(excluded) 제외)",
                 "A rule response takes a status in \(ranges.replacingOccurrences(of: "~", with: "–")) (not \(excluded))")
    }
    public static func forcedStatusNeedsHeader(_ name: String) -> String {
        t("이 상태 코드로 답하려면 \(name) 응답 헤더가 필요해요", "Answering with this status needs a \(name) response header")
    }
    public static func forcedBodyProblem(_ problem: ForcedBodyProblem) -> String {
        switch problem {
        case .needsStatus: return t("응답 본문은 규칙 응답에만 붙여요", "A response body needs a rule response")
        case .empty: return t("응답 본문이 비어 있어요", "The response body is empty")
        case .tooLarge: return t("응답 본문은 \(bodySize(RuleBook.forcedBodyLimit))까지예요", "A response body can be at most \(bodySize(RuleBook.forcedBodyLimit))")
        case .statusHasNoBody:
            let statuses = RuleBook.forcedStatusesWithoutBody.sorted().map(String.init).joined(separator: ", ")
            return t("\(statuses) 응답에는 본문을 붙일 수 없어요", "A \(statuses) answer can’t have a body")
        }
    }

    // MARK: Settings

    public static var launchAtLogin: String { t("로그인할 때 열기", "Open at login") }
    public static var launchAtLoginNeedsApproval: String { t("시스템 설정 > 일반 > 로그인 항목에서 허용해 주세요", "Allow it in System Settings > General > Login Items") }
    public static var showRuleCount: String { t("메뉴 막대에 규칙 수 보이기", "Show rule count in the menu bar") }
    public static var language: String { t("언어", "Language") }
    /// Each language is named in itself, so it reads whichever is showing.
    public static func languageChoice(_ choice: LanguageChoice) -> String {
        switch choice {
        case .system: t("시스템 설정 따름", "Same as System")
        case .korean: "한국어"
        case .english: "English"
        }
    }
    public static var rulesSection: String { t("규칙", "Rules") }
    public static var importRules: String { t("가져오기…", "Import…") }
    public static var exportRules: String { t("내보내기…", "Export…") }
    public static var exportWarningTitle: String { t("요청 값도 함께 내보내요", "Request values are exported too") }
    public static var exportWarningBody: String {
        t("요청 헤더 값, 요청 쿠키 값, 요청 본문에 토큰 같은 값이 있으면 받는 사람이 볼 수 있어요. 요청 값을 빼도 응답 헤더·쿠키·본문은 남아요.",
          "Anyone who gets the file can see request header values, request cookie values and request bodies, tokens included. Leaving them out still keeps response headers, cookies and bodies.")
    }
    public static var exportWithValues: String { t("값 포함해서 내보내기", "Export with values") }
    public static var exportWithoutValues: String { t("요청 값 빼고 내보내기", "Export without request values") }
    public static var exportDone: String { t("내보냈어요", "Exported") }
    public static var certificateSection: String { t("인증서", "Certificate") }
    public static var certificateReady: String { t("설치됐어요", "Installed") }
    public static var certificateIncomplete: String { t("설치가 끝나지 않았어요", "Not fully installed") }
    public static func certificateUnreadable(_ reason: String) -> String { t("상태를 읽지 못했어요: \(reason)", "Couldn’t read the status: \(reason)") }
    public static var certificateSetUp: String { t("인증서 설치", "Install certificate") }
    public static var certificateRemove: String { t("인증서 제거", "Remove certificate") }
    public static var certificateRemoveConfirm: String {
        t("인증서를 제거하면 프록시가 꺼져요. 다시 켜려면 인증서를 새로 설치해야 해요.",
          "Removing the certificate turns off the proxy. To turn it on again, you’ll need to install a new certificate.")
    }
    public static var certificateRemoved: String { t("인증서를 제거했어요", "Certificate removed") }
    public static var certificateRenew: String { t("새로 만들기", "Renew") }
    /// The panel's notice for a release newer than this app. The version
    /// comes before "버전이" so the particle never depends on its last digit.
    public static func newVersion(_ version: String) -> String {
        t("\(version) 버전이 나왔어요", "Version \(version) is available")
    }
    public static var newVersionDownload: String { t("내려받기", "Download") }
    public static var newVersionSkip: String { t("건너뛰기", "Skip") }
    /// Says nothing of the relaunch: the confirmation and the restarting
    /// stage are where the panel tells it.
    public static var updateInstall: String { t("업데이트", "Update") }
    /// The new-version line's install button, which carries the version so
    /// the line needs no text of its own. No particle after the number: its
    /// form would depend on the last digit.
    public static func updateTo(_ version: String) -> String { t("\(version) 업데이트", "Update to \(version)") }
    /// The settings line with this app's version and the button that checks now.
    public static func appVersion(_ version: String) -> String { t("버전 \(version)", "Version \(version)") }
    public static var checkForUpdates: String { t("업데이트 확인", "Check for Updates") }
    public static var updateChecking: String { t("확인하는 중…", "Checking…") }
    public static var updateUpToDate: String { t("최신 버전이에요", "You’re up to date") }
    /// The settings note beside the install button, which names the version,
    /// so this one does not.
    public static var updateAvailable: String { t("새 버전이 나왔어요", "A new version is available") }
    public static var updateNotChecked: String { t("확인하지 못했어요", "Couldn’t check for updates") }
    /// The notice's text while an install runs, in place of `newVersion`.
    public static func updateStage(_ stage: UpdateStage, version: String) -> String {
        switch stage {
        case .downloading: t("\(version) 버전을 내려받는 중…", "Downloading version \(version)…")
        case .verifying: t("\(version) 버전을 확인하는 중…", "Checking version \(version)…")
        case .preparing: t("\(version) 버전 설치를 준비하는 중…", "Preparing version \(version)…")
        case .restarting: t("\(version) 버전으로 다시 여는 중…", "Relaunching with version \(version)…")
        }
    }
    /// Asked first only while routing or the phone connection is on; the
    /// relaunch ends both. The phone's allowed devices live in memory only,
    /// so a phone gets back in by opening a new QR code. The phone connection
    /// opens only while the proxy is on, hence the order.
    public static func updateConfirm(proxyOn: Bool, phoneOn: Bool) -> String {
        switch (proxyOn, phoneOn) {
        case (true, true):
            t("업데이트하면 앱이 다시 열리면서 프록시와 휴대폰 연결이 꺼져요. 끝나면 둘 다 다시 켜고, 휴대폰 카메라로 새 QR 코드를 열어 주세요.",
              "Updating relaunches the app and turns off the proxy and the phone connection. Afterwards, turn both on again and open the new QR code with your phone’s camera.")
        case (false, true):
            t("업데이트하면 앱이 다시 열리면서 휴대폰 연결이 꺼져요. 끝나면 프록시를 켠 뒤 휴대폰 연결을 다시 켜고, 휴대폰 카메라로 새 QR 코드를 열어 주세요.",
              "Updating relaunches the app and turns off the phone connection. Afterwards, turn on the proxy, then the phone connection, and open the new QR code with your phone’s camera.")
        default:
            t("업데이트하면 앱이 다시 열리면서 프록시가 꺼져요. 끝나면 다시 켜 주세요.",
              "Updating relaunches the app and turns off the proxy. Turn it on again afterwards.")
        }
    }
    /// Why an install did not happen; a Download button is the way on.
    public static func updateProblem(_ problem: UpdateProblem) -> String {
        switch problem {
        case .stopped(let failure): updateFailed(failure)
        case .notInstalled(let version): t("\(version) 버전을 설치하지 못했어요", "Couldn’t install version \(version)")
        }
    }

    private static func updateFailed(_ failure: SelfUpdateFailure) -> String {
        switch failure {
        case .place(.notAnApp): t("앱 번들로 실행하고 있지 않아서 설치하지 않았어요", "Not running as an app bundle, so nothing was installed")
        case .place(.translocated): t("앱을 응용 프로그램 폴더로 옮기고 다시 연 뒤 설치해 주세요", "Move the app to the Applications folder and open it again, then install")
        case .place(.folderNotWritable), .place(.appNotWritable):
            t("앱이 있는 폴더에 쓸 권한이 없어서 설치하지 않았어요", "No permission to change the app’s folder, so nothing was installed")
        case .download: t("업데이트를 내려받지 못했어요. 연결을 확인하고 다시 시도해 주세요", "Couldn’t download the update. Check your connection and try again")
        case .verify(.size), .verify(.digest), .codesign:
            t("내려받은 파일이 손상돼서 설치하지 않았어요", "The download was damaged, so it wasn’t installed")
        case .verify(.signatureUnreadable), .verify(.signatureInvalid):
            t("내려받은 파일의 서명이 맞지 않아서 설치하지 않았어요", "The download’s signature didn’t match, so it wasn’t installed")
        case .bundle: t("내려받은 앱이 이 버전이 아니라서 설치하지 않았어요", "The downloaded app isn’t this version, so it wasn’t installed")
        case .mount, .copy, .files, .waiter: t("설치를 준비하지 못했어요", "Couldn’t prepare the update")
        }
    }
    public static var certificateRenewConfirm: String {
        t("새 인증서를 만들고 지금 인증서는 지워요. 되돌릴 수 없어요. 이 인증서를 설치한 휴대폰에는 새 인증서를 다시 설치해야 해요. 바꾸는 동안 프록시가 꺼지니 끝나면 다시 켜 주세요.",
          "This makes a new certificate and deletes the current one. It can’t be undone. Phones that installed this certificate need the new one installed again. The proxy turns off while it changes, so turn it on again afterwards.")
    }
    public static func certificateRemoveFailed(_ reason: String) -> String {
        t("인증서를 다 제거하지 못했어요. 파일은 그대로 두었으니 다시 시도해 주세요: \(reason)",
          "Couldn’t fully remove the certificate. Its files were kept, so try again: \(reason)")
    }
    public static func certificateOldNotRemoved(_ detail: String) -> String {
        t("이전 인증서를 키체인에서 지우지 못해서 새로 만들지 않았어요. 다시 시도하고 암호 창에서 승인해 주세요: \(detail)",
          "Couldn’t delete the previous certificate from the keychain, so a new one wasn’t created. Try again and approve the password prompt: \(detail)")
    }
    public static let cliSection = "pxs CLI"
    public static func cliInstalled(_ folder: String) -> String { t("\(folder) 에 설치됨", "Installed in \(folder)") }
    public static var cliNotInstalled: String { t("설치 안 됨", "Not installed") }
    public static var cliInstall: String { t("설치", "Install") }
    public static var cliUninstall: String { t("제거", "Uninstall") }
    public static var cliInstalling: String { t("설치하는 중…", "Installing…") }
    public static var cliUninstalling: String { t("제거하는 중…", "Uninstalling…") }
    public static var cliInstallCanceled: String {
        t("암호 입력을 취소해서 설치하지 않았어요.", "You canceled the password prompt, so pxs wasn’t installed.")
    }
    public static var cliUninstallCanceled: String {
        t("암호 입력을 취소해서 pxs 를 그대로 두었어요.", "You canceled the password prompt, so pxs is still installed.")
    }
    /// The system password prompt's text. osascript asks for it, so the words name Proxy Switch.
    public static var cliInstallPasswordPrompt: String {
        t("Proxy Switch 가 pxs 명령을 \(CLIInstaller.passwordFolder) 에 설치하려고 해요.",
          "Proxy Switch wants to install the pxs command in \(CLIInstaller.passwordFolder).")
    }
    public static var cliUninstallPasswordPrompt: String {
        t("Proxy Switch 가 pxs 명령을 제거하려고 해요.",
          "Proxy Switch wants to remove the pxs command.")
    }
    public static var cliNoFolder: String {
        t("PATH 에 쓸 수 있는 폴더가 없어요. 아래 한 줄을 셸 설정 파일(~/.zshrc 등)에 넣어 주세요.",
          "There’s no writable folder on your PATH. Add the line below to your shell config file, such as ~/.zshrc.")
    }
    public static func cliNameTaken(_ path: String) -> String { t("\(path) 에 다른 파일이 있어서 건드리지 않았어요", "Another file is at \(path), so it was left alone") }
    public static var copy: String { t("복사", "Copy") }
    public static var copied: String { t("복사했어요", "Copied") }
    public static var quitApp: String { t("Proxy Switch 종료", "Quit Proxy Switch") }

    // MARK: Import preview

    public static var importTitle: String { t("가져오기 미리 보기", "Import preview") }
    public static func importAdds(_ count: Int) -> String { t("추가 \(count)개", "\(count) to add") }
    public static func importSkips(_ count: Int) -> String { t("같은 규칙이라 건너뜀 \(count)개", "\(count) skipped as duplicates") }
    public static func importConflicts(_ count: Int) -> String { t("충돌 \(count)개 (추가하지 않아요)", "\(count) in conflict (not added)") }
    public static var importConflictSameMatch: String { t("같은 패턴에 대상이나 옵션이 달라요", "Same pattern, different target or options") }
    public static var importConflictName: String { t("같은 이름의 규칙이 이미 있어요", "A rule with this name already exists") }
    /// `missing`: what the export left out of the rule, never empty.
    public static func importNeedsValues(_ missing: [MissingRequestValue]) -> String {
        t("\(missingValues(missing))이 빠져 있어서 꺼진 채로 추가돼요. ", "Missing \(missingValues(missing)), so it’s added turned off. ") + fillMissing(missing)
    }

    /// The kinds in `MissingRequestValue.allCases` order, each once.
    static func missingValues(_ missing: [MissingRequestValue]) -> String {
        let words = MissingRequestValue.allCases.filter(missing.contains).map { kind in
            switch kind {
            case .headerValue: t("요청 헤더 값", "request header values")
            case .cookieValue: t("요청 쿠키 값", "request cookie values")
            case .requestBody: t("요청 본문", "the request body")
            }
        }
        return words.joined(separator: ", ")
    }

    /// Where the left-out values are filled in: every kind has a field in
    /// the rule's request and response editor, and pxs rules set takes them too.
    static func fillMissing(_ missing: [MissingRequestValue]) -> String {
        t("규칙을 열어 요청·응답 수정에서 채우거나 pxs rules set 으로 채워요",
          "Fill them in under Modify request and response in the rule, or with pxs rules set")
    }
    /// Rules with GraphQL names below one that takes every name, in the list the import leads to.
    public static func importShadowed(_ count: Int) -> String {
        t("앞 규칙에 가려지는 규칙 \(count)개", count == 1 ? "1 rule below one that takes its requests first" : "\(count) rules below one that takes their requests first")
    }
    /// `methods`: the ones `other` takes first, nil for all of the rule's.
    public static func importShadowed(_ rule: String, by other: String, methods: String?) -> String {
        guard let methods else { return t("\(other)에 가려짐: \(rule)", "Below \(other), which takes its requests first: \(rule)") }
        return t("\(methods) 요청이 \(other)에 가려짐: \(rule)", "Below \(other), which takes its \(methods) requests first: \(rule)")
    }
    public static var importShadowedHint: String {
        t("가져온 뒤에 가려지는 규칙을 위로 옮기면 그 요청을 받아요", "After importing, move the rule up and it takes its requests")
    }
    public static var importNothing: String { t("추가할 규칙이 없어요", "No rules to add") }
    public static var importConfirm: String { t("추가하기", "Add rules") }
    public static func importUnreadable(_ detail: String) -> String { t("규칙 파일로 읽지 못했어요: \(detail)", "Couldn’t read this as a rules file: \(detail)") }
    public static var importCurrent: String { t("지금", "Current") }
    public static var importHosts: String { t("적용할 사이트", "Sites") }
    public static var importWildcard: String { t("와일드카드", "Wildcard") }
    public static var importOtherRemote: String { t("다른 서버로 보내요", "Sends to another server") }
    public static func importHeaders(_ names: [String]) -> String {
        t("요청 헤더 바꿈: ", "Sets request headers: ") + names.joined(separator: ", ") + t(" (값 숨김)", " (values hidden)")
    }
    public static var importRewritesOrigin: String { t("Origin 바꾸기", "Rewrites Origin") }
    public static func importStrips(_ path: String) -> String { t("앞부분 떼기 ", "Strips prefix ") + path }
    public static var importAllowsCors: String { t("CORS 허용", "Allows CORS") }
    public static var importDisablesCache: String { t("캐시 끄기", "Disables caching") }
    public static var importKeepsResponseAddresses: String { t("리다이렉트·쿠키 주소 그대로", "Keeps redirect and cookie addresses") }
    public static func importDelays(_ milliseconds: Int) -> String { t("\(delayLength(milliseconds)) 지연", "Delays \(delayLength(milliseconds))") }
    public static func importForcesStatus(_ status: Int) -> String { forcedStatusPhrase(status) }
    public static func importSetsBody(_ bytes: Int) -> String { t("응답 본문 \(bodySize(bytes))", "Answers with a body (\(bodySize(bytes)))") }
    public static func importDropsHeaders(_ names: [String]) -> String { t("요청 헤더 지움: ", "Removes request headers: ") + names.joined(separator: ", ") }
    /// `leftOut`: the export left the values out, so there is nothing to hide.
    /// `held`: cookies whose values the file has, not shown; `leftOut`:
    /// cookies an export left without one. Each group is marked on its own.
    public static func importSetsCookies(held: [String], leftOut: [String]) -> String {
        var groups: [String] = []
        if !held.isEmpty { groups.append(held.joined(separator: ", ") + t(" (값 숨김)", " (values hidden)")) }
        if !leftOut.isEmpty { groups.append(leftOut.joined(separator: ", ") + t(" (값 빠짐)", " (values left out)")) }
        return t("요청 쿠키 넣음: ", "Sets request cookies: ") + groups.joined(separator: "; ")
    }
    public static func importDropsCookies(_ names: [String]) -> String { t("요청 쿠키 뺌: ", "Removes request cookies: ") + names.joined(separator: ", ") }
    public static func importReplacesRequestBody(_ body: RuleScope.RequestBody) -> String {
        switch body {
        case .bytes(let bytes): t("요청 본문 교체 \(bodySize(bytes))", "Replaces the request body (\(bodySize(bytes)))")
        case .leftOut: t("요청 본문 교체(글 빠짐)", "Replaces the request body (text left out)")
        }
    }
    public static func importDropsResponseHeaders(_ names: [String]) -> String {
        t("응답 헤더 지움: ", "Removes response headers: ") + names.joined(separator: ", ")
    }
    public static func importSetsResponseCookies(_ names: [String]) -> String {
        t("응답 쿠키 넣음: ", "Sets response cookies: ") + names.joined(separator: ", ") + t(" (규칙을 꺼도 남아요)", " (they stay after the rule is off)")
    }
    public static func importDropsResponseCookies(_ names: [String]) -> String {
        t("응답 쿠키 뺌: ", "Removes response cookies: ") + names.joined(separator: ", ")
    }
    public static func importReplacesResponseBody(_ bytes: Int) -> String {
        t("응답 본문 교체 \(bodySize(bytes))", "Replaces the response body (\(bodySize(bytes)))")
    }
    public static func importResponseHeaders(_ names: [String]) -> String {
        t("응답 헤더 바꿈: ", "Sets response headers: ") + names.joined(separator: ", ") + t(" (값 숨김)", " (values hidden)")
    }
    /// Why the group menu's choice did not go through.
    /// `rules`: the list as it is now. The rules the error names (its
    /// detail holds their ids) say which request values are missing.
    public static func groupFailure(_ error: ControlError, rules: [Rule]) -> String {
        switch error.kind {
        case .invalidRule:
            let named = Set((error.detail?.array ?? []).compactMap(\.string))
            let missing = rules.filter { named.contains($0.id) }.flatMap(\.missingRequestValues)
            guard !missing.isEmpty else { return failure(error) }
            return t("\(missingValues(missing))이 빠진 규칙이 있어서 그룹을 켜지 못했어요. ",
                     "A rule in the group is missing \(missingValues(missing)), so the group stayed as it was. ") + fillMissing(missing)
        case .notFound: return t("그 그룹에 든 규칙이 없어요", "No rule is in that group")
        default: return failure(error)
        }
    }
    public static func importGroup(_ name: String) -> String { groupBadgeHelp(name) }
    public static var importAddsOn: String { t("켜진 채 추가돼요", "Added turned on") }
    public static var importAddsOff: String { t("꺼진 채 추가돼요", "Added turned off") }

    // MARK: Request log

    public static var logTitle: String { t("최근 요청", "Recent requests") }
    public static var logRefresh: String { t("새로 고침", "Refresh") }
    public static var logEmpty: String {
        t("아직 요청이 없어요. 브라우저에서 규칙에 적은 사이트를 열면 여기에 보여요.", "No requests yet. Open a site from your rules in the browser and it shows up here.")
    }
    public static var logEmptyOff: String { t("프록시가 꺼져 있어요. 켜면 그때부터 요청이 여기에 남아요.", "The proxy is off. Requests show up here once it’s on.") }
    public static var logNoRule: String { t("규칙 없음", "No rule") }
    public static func logDuration(_ milliseconds: Int) -> String { "\(milliseconds)ms" }
    public static var logFailed: String { t("실패", "Failed") }
    /// In the target's place for a rule's forced answer: nothing was sent.
    public static var logForcedTarget: String { t("규칙 응답", "Rule response") }
    /// As `logForcedTarget`, when the answer carried the rule's set body.
    public static var logForcedBodyTarget: String { t("규칙 응답·본문", "Rule response + body") }
    /// What the rule did to the bodies, beside where the request went; nil when it replaced neither.
    /// `responseNotReplaced`: the status whose answer carries no body, so the rule's body was not sent.
    public static func logBodies(requestReplaced: Bool, responseReplaced: Bool, responseNotReplaced: Int?) -> String? {
        var parts: [String] = []
        if requestReplaced { parts.append(t("요청 본문 바꿈", "Request body replaced")) }
        if responseReplaced { parts.append(t("응답 본문 바꿈", "Response body replaced")) }
        if let status = responseNotReplaced {
            parts.append(t("응답 본문 그대로: \(status) 응답에는 본문이 없어요", "Response body kept: a \(status) carries none"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    public static var logDetailBodies: String { t("본문", "Bodies") }

    public static var logFilterLabel: String { t("보기", "Show") }
    /// No counts here: the summary line counts what the list shows.
    public static func logFilter(_ filter: RequestFilter) -> String {
        switch filter {
        case .all: t("전체", "All")
        case .problems: t("문제만", "Problems")
        case .followedRule: t("규칙 탄 요청", "Matched a rule")
        }
    }
    /// A search or a rule narrows the list to nothing.
    public static var logQueryEmpty: String { t("조건에 맞는 요청이 없어요.", "No requests match.") }

    public static var logPause: String { t("일시 정지", "Pause") }
    public static var logResume: String { t("이어 보기", "Resume") }
    public static var logMore: String { t("더 보기", "More") }
    public static var logOrderLabel: String { t("정렬", "Sort") }
    public static func logOrder(_ order: RequestOrder) -> String {
        switch order {
        case .newest: t("최신순", "Newest first")
        case .slowest: t("느린 순", "Slowest first")
        }
    }
    public static var logClear: String { t("기록 지우기", "Clear log") }
    public static var logCleared: String { t("기록을 지웠어요. 새 요청이 오면 여기에 보여요.", "Log cleared. New requests show up here.") }
    public static var logSearchPlaceholder: String { t("주소로 찾기", "Find by address") }
    public static var logSearchClear: String { t("찾는 말 지우기", "Clear search") }
    public static func logRuleFilter(_ title: String) -> String { t("규칙: \(title)", "Rule: \(title)") }
    public static var logRuleFilterClear: String { t("규칙 거르기 풀기", "Show every rule") }
    public static var logShowRule: String { t("이 규칙만 보기", "Only this rule") }
    public static var logEditRule: String { t("이 규칙 편집", "Edit this rule") }
    public static var logAddRule: String { t("이 주소로 규칙 추가", "Add a rule for this address") }
    /// A project rule from `pxs on --config`: the panel lists it only in its header line.
    public static var logProjectRule: String { t("프로젝트 규칙은 그 파일에서 고쳐요", "Project rules are edited in their file") }
    public static func logNewRows(_ count: Int) -> String { t("새 요청 \(count)", "\(count) new") }
    public static var logNewRowsHint: String { t("누르면 맨 위에 보여요", "Shows them at the top") }
    /// The rows the list shows, under every filter.
    public static func logSummary(_ summary: RequestSummary, order: RequestOrder, paused: Bool) -> String {
        var parts = [t("요청 \(summary.count)", summary.count == 1 ? "1 request" : "\(summary.count) requests"),
                     t("문제 \(summary.problems)", summary.problems == 1 ? "1 problem" : "\(summary.problems) problems")]
        if let slowest = summary.slowest { parts.append(t("가장 느림 \(slowest)", "slowest \(slowest)")) }
        if order == .slowest { parts.append(logOrder(.slowest)) }
        if paused { parts.append(t("일시 정지됨", "Paused")) }
        return parts.joined(separator: " · ")
    }
    public static func logFilterEmpty(_ filter: RequestFilter) -> String {
        switch filter {
        case .all: logEmpty
        case .problems: t("실패하거나 오류로 끝난 요청이 없어요.", "No requests failed or ended in an error.")
        case .followedRule: t("규칙을 탄 요청이 없어요.", "No requests matched a rule.")
        }
    }

    /// What the destination column says; a local or remote target names itself.
    public static func logDestination(_ destination: RequestDestination) -> String {
        switch destination {
        case .local(let address), .remote(let address): address
        case .realServer: passthroughTarget
        case .unrouted: t("실서버", "Real server")
        case .forced: logForcedTarget
        case .forcedBody: logForcedBodyTarget
        case .preflight: t("CORS 확인에 바로 응답", "Answered CORS check")
        case .refused: t("프록시가 거절", "Refused by the proxy")
        }
    }

    public static func logRule(_ rule: RequestRuleLabel) -> String {
        switch rule {
        case .none: logNoRule
        case .rule(let name): name
        case .deleted(let name?): t("\(name) (지운 규칙)", "\(name) (deleted rule)")
        case .deleted(nil): t("지운 규칙", "Deleted rule")
        }
    }

    public static var logSlow: String { t("느림", "Slow") }

    public static func logOutcome(_ outcome: RequestOutcome, status: String) -> String {
        switch outcome {
        case .success: t("\(status) 성공", "\(status) OK")
        case .clientError: t("\(status) 요청 오류", "\(status) client error")
        case .serverError: t("\(status) 서버 오류", "\(status) server error")
        case .failed: logFailed
        }
    }

    public static var logDetailAddress: String { t("주소", "Address") }
    public static let logDetailGraphQL = "GraphQL"
    public static var logDetailResult: String { t("결과", "Result") }
    public static var logDetailTarget: String { t("보낸 곳", "Sent to") }
    public static var logDetailRule: String { t("규칙", "Rule") }
    public static var logDetailDuration: String { t("걸린 시간", "Took") }
    public static var logDetailTime: String { t("시각", "Time") }
    public static var logCopyAddress: String { t("주소 복사", "Copy address") }
    /// After the duration when the rule waits on purpose.
    public static func logIncludesDelay(_ delay: String) -> String { t("\(delay) 포함", "includes \(delay)") }
    public static var logExpandHint: String { t("누르면 자세히 보여요", "Shows the details") }

    /// One sentence a screen reader reads for a row.
    public static func logRowAccessibility(_ row: RequestRow) -> String {
        var parts = [[row.method, row.graphQL, row.host + row.path].compactMap(\.self).joined(separator: " "), logOutcome(row.outcome, status: row.status)]
        if let reason = row.reason { parts.append(reason) }
        parts.append(t("보낸 곳 ", "sent to ") + logDestination(row.destination))
        parts.append(row.rule == .none ? logNoRule : t("규칙 ", "rule ") + logRule(row.rule))
        if let delay = row.delay { parts.append(delay) }
        if let bodies = row.bodies { parts.append(bodies) }
        parts.append(row.duration + (row.slow ? " " + logSlow : ""))
        parts.append(row.time)
        return parts.joined(separator: ", ")
    }
    /// The engine's failure codes (`RequestFailure`) in words; a code with no
    /// entry is shown as it is.
    public static func logFailure(_ code: String) -> String {
        switch code {
        case "connectFailed": t("대상 서버에 연결하지 못했어요", "Couldn’t connect to the target server")
        case "tlsTimeout": t("대상 서버와 TLS 연결을 시간 안에 맺지 못했어요", "The TLS connection to the target server timed out")
        case "noResponse": t("대상 서버가 시간 안에 응답하지 않았어요", "The target server didn’t respond in time")
        case "tlsFailed": t("대상 서버의 인증서를 믿을 수 없어요", "The target server’s certificate isn’t trusted")
        case "closedWithoutResponse": t("대상 서버가 응답 없이 연결을 끊었어요", "The target server closed the connection without responding")
        case "badResponse": t("대상 서버의 응답을 읽지 못했어요", "Couldn’t read the target server’s response")
        case "clientClosed": t("브라우저가 먼저 연결을 끊었어요", "The browser closed the connection first")
        case "upstreamClosed": t("응답 도중 대상 서버가 연결을 끊었어요", "The target server closed the connection mid-response")
        case "tooManyInformational": t("대상 서버가 중간 응답만 너무 많이 보냈어요", "The target server sent too many interim responses")
        case "requestBodyTimeout": t("요청 본문이 오다가 멈췄어요", "The request body stopped arriving")
        case "badRequestBody": t("요청 본문이 HTTP 형식에 맞지 않아 400으로 답했어요", "The request body wasn’t valid HTTP, so it got a 400")
        case "urlTooLongForRegex": t("주소가 너무 길어 정규식 규칙을 판정하지 못했어요", "The address was too long to check against the regex rule")
        case "regexTimedOut": t("정규식 판정이 너무 오래 걸려 멈췄어요", "Checking the regex took too long, so it was stopped")
        case "graphqlBodyTooLarge": t("본문이 너무 커서 GraphQL 이름을 읽지 못해 보내지 않았어요",
                                      "Not sent: too large to read its GraphQL name")
        case "graphqlBodyEncoded": t("압축된 본문에서 GraphQL 이름을 읽지 못해 보내지 않았어요",
                                     "Not sent: compressed, so its GraphQL name is unreadable")
        case "unsupportedTransferCoding": t("요청 본문의 전송 방식(압축 등)을 처리할 수 없어 보내지 않았어요",
                                            "The request body’s transfer coding, such as compression, isn’t supported, so it wasn’t sent")
        case "targetOnThisMac": t("휴대폰 요청이 이 Mac 자신을 가리켜서 보내지 않았어요", "The phone’s request pointed at this Mac itself, so it wasn’t sent")
        default: code
        }
    }

    // MARK: Onboarding

    public static var onboardingWindowTitle: String { t("Proxy Switch 시작하기", "Get started with Proxy Switch") }
    public static var introTitle: String { t("사이트 요청을 원하는 서버로", "Send site requests where you want") }
    public static var introBody: String {
        t("규칙에 맞는 https 요청만 골라서 내 컴퓨터의 개발 서버나 다른 서버로 보내요. 나머지 요청은 그대로 지나가요.",
          "Only https requests that match your rules go to a dev server on your Mac or to another server. Everything else passes through as usual.")
    }
    public static var introPoints: [String] { [
        t("메뉴 막대에서 한 번에 켜고 꺼요", "Turn it on and off from the menu bar"),
        t("끄면 네트워크 설정을 원래대로 되돌려요", "Turning it off restores your network settings"),
        t("터미널과 AI 에이전트는 pxs CLI로 같은 일을 해요", "Terminals and AI agents do the same with the pxs CLI"),
    ] }
    public static var next: String { t("다음", "Next") }
    public static var certificateTitle: String { t("인증서 설치하기", "Install the certificate") }
    public static var certificateBody: String {
        t("https 요청을 받아서 다른 서버로 보내려면 이 Mac 전용 인증서가 필요해요. 인증서는 이 Mac 안에만 보관해요.",
          "To send https requests to another server, Proxy Switch needs a certificate made for this Mac. It stays on this Mac.")
    }
    public static var certificateRisk: String {
        t("인증서 키 파일이 유출되면 다른 사람이 이 Mac의 https 통신을 엿볼 수 있어요. 설정 폴더를 공유하거나 업로드하지 마세요.",
          "If the certificate’s key file leaks, others could read this Mac’s https traffic. Don’t share or upload the settings folder.")
    }
    public static var certificateButton: String { t("인증서 설치", "Install certificate") }
    public static var certificateWorking: String { t("설치하는 중이에요. 암호 창이 뜨면 승인해 주세요", "Installing. Approve the password prompt when it appears") }
    public static var certificateDone: String { t("인증서를 설치했어요", "Certificate installed") }
    public static var retry: String { t("다시 시도", "Try again") }
    public static var certificateDenied: String {
        t("암호 창에서 승인하지 않아 인증서를 설치하지 못했어요. 다시 시도해 주세요.", "The password prompt wasn’t approved, so the certificate wasn’t installed. Try again.")
    }
    public static func certificateCreateFailed(_ detail: String) -> String { t("인증서를 만들지 못했어요: \(detail)", "Couldn’t create the certificate: \(detail)") }
    public static var renewTitle: String { t("인증서 새로 만들기", "Renew the certificate") }
    public static var renewBody: String {
        t("지금 인증서를 지우고 이 Mac 전용 인증서를 새로 만들어요. 중간에 암호 창이 뜨면 승인해 주세요. 바꾸는 동안 프록시는 꺼져요.",
          "This deletes the current certificate and makes a new one for this Mac. Approve the password prompt when it appears. The proxy is off while it changes.")
    }
    public static var renewWorking: String { t("새로 만드는 중이에요. 암호 창이 뜨면 승인해 주세요", "Renewing. Approve the password prompt when it appears") }
    public static var renewDone: String { t("새 인증서를 만들었어요", "New certificate made") }
    public static var renewDoneNote: String {
        t("휴대폰에는 새 인증서를 다시 설치해 주세요. 프록시는 꺼져 있으니 쓸 때 다시 켜 주세요.",
          "Install the new certificate on your phones again. The proxy is off, so turn it on when you need it.")
    }
    public static var renewDenied: String {
        t("암호 창에서 승인하지 않아 새 인증서를 아직 쓸 수 없어요. 이전 인증서는 이미 지웠어요. 다시 시도해 주세요.",
          "The password prompt wasn’t approved, so the new certificate can’t be used yet. The previous one is already deleted. Try again.")
    }
    public static func certificateTrustFailed(_ detail: String) -> String { t("인증서를 신뢰 목록에 넣지 못했어요: \(detail)", "Couldn’t add the certificate to the trust settings: \(detail)") }
    public static func certificateStillIncomplete(_ gaps: String) -> String { t("설치했지만 아직 쓸 수 없어요: \(gaps)", "Installed, but not usable yet: \(gaps)") }
    public static func gap(_ gap: OnboardingGap) -> String {
        switch gap {
        case .caKeyMissing: t("키 파일 없음", "key file missing")
        case .caCertificateMissing: t("인증서 파일 없음", "certificate file missing")
        case .caExpired: t("인증서 기간이 끝남", "certificate expired")
        case .certificateNotInKeychain: t("키체인에 없음", "not in the keychain")
        case .sslTrustMissing: t("신뢰 설정 없음", "not trusted")
        }
    }
    public static var cliTitle: String { t("pxs CLI 설치하기", "Install the pxs CLI") }
    public static var cliBody: String {
        t("터미널이나 AI 에이전트에서 규칙을 추가하고 프록시를 켜고 꺼요. 보통은 암호 없이 설치돼요. 넣을 폴더가 없을 때만 관리자 암호를 한 번 묻고, 쓸 때는 암호가 필요 없어요.",
          "Add rules and turn the proxy on and off from Terminal or an AI agent. It usually installs without a password. Only when there’s no folder to put it in does it ask for your administrator password, once. Using it never needs one.")
    }
    public static let cliExample = "pxs map app.example.com localhost:3000"
    public static var cliExampleNote: String { t("예: app.example.com 요청을 localhost:3000 으로 보내기", "Example: send app.example.com requests to localhost:3000") }
    public static var skip: String { t("건너뛰기", "Skip") }
    public static var finish: String { t("끝내기", "Done") }
    public static var notificationsNote: String {
        t("끝내면 알림 권한을 요청해요. 프록시가 멈추거나 인증서를 못 쓰게 될 때만 알려요.",
          "When you’re done, Proxy Switch asks to send notifications. It only notifies you when the proxy stops or the certificate can’t be used.")
    }

    // MARK: Notifications

    public static var alertEngineExitedTitle: String { t("프록시가 멈췄어요", "The proxy stopped") }
    public static var alertEngineExitedBody: String {
        t("네트워크 설정을 원래대로 되돌렸어요. 메뉴 막대에서 다시 켜면 돼요.", "Network settings were restored. You can turn it on again from the menu bar.")
    }
    public static func alertEngineExitedIncompleteBody(_ remaining: [String]) -> String {
        t("네트워크 설정을 다 되돌리지 못했어요. 남은 곳: \(remaining.joined(separator: ", ")). 터미널에서 pxs restore 를 실행해 주세요.",
          "Couldn’t restore all network settings. Still changed: \(remaining.joined(separator: ", ")). Run pxs restore in Terminal.")
    }
    public static var alertLeftoverTitle: String { t("남아 있던 프록시 설정을 되돌렸어요", "Leftover proxy settings restored") }
    public static var alertLeftoverIncompleteTitle: String { t("남아 있던 프록시 설정을 다 되돌리지 못했어요", "Couldn’t restore all leftover proxy settings") }
    public static func alertLeftoverBody(_ services: [String]) -> String {
        t("지난번에 되돌리지 못한 설정이 있었어요: \(services.joined(separator: ", "))", "Some settings weren’t restored last time: \(services.joined(separator: ", "))")
    }
    public static func alertLeftoverIncompleteBody(restored: [String], remaining: [String]) -> String {
        let back = restored.isEmpty ? "" : t("되돌린 곳: \(restored.joined(separator: ", ")). ", "Restored: \(restored.joined(separator: ", ")). ")
        return back + t("아직 남은 곳: \(remaining.joined(separator: ", ")). 터미널에서 pxs restore 를 실행해 주세요.",
                        "Still changed: \(remaining.joined(separator: ", ")). Run pxs restore in Terminal.")
    }
    public static var alertTrustLostTitle: String { t("인증서 신뢰가 꺼졌어요", "The certificate is no longer trusted") }
    public static var alertTrustLostBody: String { t("https 요청을 보내려면 인증서를 다시 설치해 주세요.", "Reinstall the certificate to keep sending https requests.") }

    // MARK: Phone connection

    public static var phoneTitle: String { t("휴대폰 연결", "Phone Connection") }
    public static var phoneSettingsRow: String { t("휴대폰 연결", "Phone connection") }
    public static var phoneOpenScreen: String { t("열기", "Open") }
    public static var phoneToggle: String { t("같은 Wi-Fi의 휴대폰에서 이 규칙 쓰기", "Use these rules from a phone on this Wi-Fi") }
    public static var phoneIntro: String {
        t("켜 둔 동안만 이 Mac이 같은 Wi-Fi의 휴대폰을 받아요. Proxy Switch 를 끄거나 네트워크가 바뀌면 닫혀요.",
          "While this is on, the Mac accepts phones on the same Wi-Fi. It closes when Proxy Switch turns off or the network changes.")
    }
    public static var phoneWarning: String {
        t("공용 Wi-Fi에서는 켜지 마세요. 같은 네트워크의 누군가가 연결된 기기를 흉내 낼 수 있어요.",
          "Don’t turn this on over public Wi-Fi. Someone on the same network could pose as a connected phone.")
    }
    public static var phoneWaiting: String {
        t("보낼 규칙이 없어서 아직 기다리는 중이에요. 규칙을 켜면 열려요.", "No rule routes anything yet, so nothing is listening. Turn on a rule to open it.")
    }
    public static var phoneStepScan: String { t("휴대폰 카메라로 QR 코드를 열어요", "Open this QR code with the phone’s camera") }
    public static func phoneCodeNote(minutes: Int) -> String {
        t("한 번만 쓸 수 있고 \(minutes)분 뒤 만료돼요", "Works once and expires in \(minutes) minutes")
    }
    public static var phoneNewCode: String { t("새 코드", "New Code") }
    public static var phoneCodeExpired: String { t("코드가 만료됐거나 이미 쓰였어요", "The code expired or was already used") }
    public static var phoneStepCertificate: String { t("열린 페이지에서 인증서를 받아 설치해요", "Get the certificate on the page that opens and install it") }
    public static var phoneStepIOS: String {
        t("iPhone: 설정에서 프로필을 설치하고, 일반 → 정보 → 인증서 신뢰 설정에서 신뢰를 켜요",
          "iPhone: install the profile in Settings, then turn on trust in General → About → Certificate Trust Settings")
    }
    public static var phoneStepAndroid: String {
        t("Android: 보안 설정에서 CA 인증서로 설치해요. 브라우저 확인용이고, 앱은 그 앱이 사용자 인증서를 허용할 때만 돼요",
          "Android: install it as a CA certificate in the security settings. It’s for checking in a browser; an app works only if it allows user certificates")
    }
    public static var phoneStepProxy: String { t("Wi-Fi 프록시를 ‘자동’으로 두고 이 주소를 넣어요", "Set the Wi-Fi proxy to Automatic with this URL") }
    public static var phoneFirewall: String {
        t("Mac에서 방화벽 확인 창이 뜨면 허용해요. 다 쓰면 휴대폰에서 인증서 프로필을 지워 주세요.",
          "If the Mac asks about the firewall, allow it. When you’re done, remove the certificate profile from the phone.")
    }
    public static func phoneWildcardPassthrough(_ hosts: [String]) -> String {
        let list = hosts.joined(separator: ", ")
        return t("‘실서버 유지’ 와일드카드 규칙(\(list)) 때문에 휴대폰도 이 Mac을 거쳐 그 아래 모든 호스트에 닿아요",
                 "The ‘Original server’ wildcard rule (\(list)) lets the phone reach every host under it through this Mac")
    }
    public static var phoneDevices: String { t("연결된 기기", "Connected Devices") }
    public static var phoneNoDevices: String { t("아직 없어요", "None yet") }
    public static var phoneDisconnect: String { t("끊기", "Disconnect") }
    public static func phoneOnLine(devices: Int) -> String {
        t("휴대폰 연결 켜짐 · 기기 \(devices)대", "Phone connection on · " + (devices == 1 ? "1 device" : "\(devices) devices"))
    }
    public static func phoneSettingsState(on: Bool, devices: Int) -> String {
        on ? t("켜짐 · 기기 \(devices)대", "On · " + (devices == 1 ? "1 device" : "\(devices) devices")) : t("꺼짐", "Off")
    }
    public static func phoneEnded(_ end: PhoneEnd) -> String {
        switch end {
        case .networkChanged: t("네트워크가 바뀌어 휴대폰 연결을 닫았어요", "The network changed, so the phone connection closed")
        case .routerUnreadable: t("네트워크의 라우터를 확인하지 못해 휴대폰 연결을 닫았어요. 잠시 뒤 다시 켜 보세요",
                                  "Couldn’t identify the network’s router, so the phone connection closed. Turn it on again in a moment")
        case .reopenFailed: t("규칙을 바꾼 뒤 포트를 다시 열지 못해 휴대폰 연결을 닫았어요", "After the rule change the port couldn’t be opened again, so the phone connection closed")
        }
    }

    // MARK: Address test

    public static var addressTestTitle: String { t("주소 시험", "Test an Address") }
    public static var addressTestPlaceholder: String { "https://app.example.com/api" }
    public static var addressTestFieldLabel: String { t("시험할 주소", "Address to test") }
    public static var addressTestMethodLabel: String { t("메서드", "Method") }
    public static var addressTestRun: String { t("시험", "Test") }
    public static var addressTestNote: String {
        t("저장된 규칙(켜져 있으면 프로젝트 규칙까지)이 이 요청을 어떻게 다루는지 보여 줘요. 요청은 보내지 않아요",
          "Shows what the saved rules, and project rules while on, do with this request. Nothing is sent")
    }
    public static func addressTestInput(_ error: AddressInputError) -> String {
        switch error {
        case .noScheme: t("http:// 나 https:// 로 시작하는 주소를 넣어 주세요", "Enter an address starting with http:// or https://")
        case .schemeNotAllowed(let scheme): t("http, https 주소만 시험할 수 있어요(\(scheme) 아님)", "Only http and https addresses can be tested, not \(scheme)")
        case .invalid: t("주소를 읽지 못했어요. 호스트까지 넣어 주세요", "Couldn’t read the address. Include the host")
        }
    }
    public static var addressTestClash: String {
        t("저장된 규칙과 프로젝트 규칙이 서로 맞지 않아 시험하지 못했어요", "The saved rules and the project rules clash, so the test couldn’t run")
    }
    /// "2번 규칙(api.example.com/orders)", "프로젝트 규칙 1번(…)".
    public static func addressTestRule(_ place: AddressTestReport.Place) -> String {
        switch place.list {
        case .saved: return numberedRule(place.rule, position: place.position)
        case .project:
            let what = place.rule.note ?? RuleRows.matchText(place.rule)
            return t("프로젝트 규칙 \(place.position)번(\(what))", "Project rule \(place.position) (\(what))")
        }
    }
    static func numberedRule(_ rule: Rule, position: Int) -> String {
        let what = rule.note ?? RuleRows.matchText(rule)
        return t("\(position)번 규칙(\(what))", "Rule \(position) (\(what))")
    }
    public static func addressTestForward(_ rule: String, to target: String) -> String {
        t("\(rule)이 받아서 보내요 → \(target)", "\(rule) takes it and sends it to \(target)")
    }
    public static func addressTestForced(_ rule: String, status: Int, body: Bool) -> String {
        body ? t("\(rule)이 받아서 대상에 묻지 않고 정해 둔 본문을 담은 \(status) 응답을 만들어요", "\(rule) takes it and answers \(status) with its set body, without asking the target")
             : t("\(rule)이 받아서 대상에 묻지 않고 \(status) 응답을 만들어요", "\(rule) takes it and answers \(status) without asking the target")
    }
    public static func addressTestPassthrough(_ rule: String) -> String {
        t("\(rule)이 받아서 실서버로 그대로 보내요", "\(rule) takes it and sends it to the real server as is")
    }
    /// As `addressTestPassthrough`, for a rule that changes the request or the answer on the way.
    public static func addressTestPassthroughChanged(_ rule: String) -> String {
        t("\(rule)이 받아서 실서버로 보내고, 오가는 동안 아래 것을 바꿔요", "\(rule) takes it and sends it to the real server, changing what’s below on the way")
    }
    public static var addressTestNoRule: String { t("받는 규칙이 없어요. 실서버로 그대로 가요", "No rule takes it. It goes to the real server") }
    public static var addressTestNotRouted: String {
        t("이 호스트는 켜진 규칙에 없어서 브라우저가 프록시를 거치지 않고 바로 보내요", "No rule that’s on names this host, so the browser sends it straight to the server")
    }
    public static func addressTestNotRoutedMatch(_ rule: String) -> String {
        t("\(rule)과 맞지만 요청이 프록시까지 오지 않아요", "\(rule) matches, but the request never reaches the proxy")
    }
    public static func addressTestUndecidable(_ rule: String) -> String {
        t("\(rule)의 정규식을 이 주소에 돌리지 못해서 프록시가 요청을 막아요", "\(rule)’s regex couldn’t run on this address, so the proxy refuses the request")
    }
    public static var addressTestCORS: String { "CORS" }
    public static func addressTestHeaders(_ count: Int) -> String { t("요청 헤더 \(count)개", count == 1 ? "1 request header" : "\(count) request headers") }
    public static func addressTestOff(_ rules: String) -> String { t("꺼져 있음: \(rules)", "Off: \(rules)") }
    public static func addressTestOtherMethods(_ rules: String) -> String { t("다른 메서드만 받음: \(rules)", "Other methods only: \(rules)") }
    public static var addressTestGraphQLLabel: String { t("GraphQL 이름", "GraphQL name") }
    public static let addressTestGraphQLPlaceholder = "GetUser"
    /// The rule takes only some names and the request's is not known.
    public static func addressTestDependsOnGraphQL(_ rule: String, names: String) -> String {
        t("\(rule)은 GraphQL 이름이 \(names)일 때만 받아요. 요청의 이름을 넣고 다시 시험해 주세요",
          "\(rule) takes only the GraphQL names \(names). Enter the request’s name and test again")
    }
    public static func addressTestOtherGraphQL(_ rules: String) -> String { t("다른 GraphQL 이름만 받음: \(rules)", "Other GraphQL names only: \(rules)") }
    public static func addressTestHidden(_ rules: String, by rule: String) -> String {
        t("\(rule)에 가려짐: \(rules)", "Below \(rule), which takes it first: \(rules)")
    }
}
