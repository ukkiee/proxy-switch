import Foundation
import ProxySwitchApplication
import ProxySwitchCore

/// Every sentence the app shows, in one place. Screen text is Korean only;
/// kinds and log lines stay in English elsewhere.
public enum Copy {
    public static let appName = "Proxy Switch"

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
            ProblemText(cause: "프록시가 갑자기 멈춰서 네트워크 설정을 되돌렸어요", action: "다시 켜 보세요. 또 멈추면 최근 요청 기록을 확인해 주세요")
        case .engineStartFailed:
            ProblemText(cause: "프록시를 시작하지 못했어요", action: "설정에서 인증서 상태를 확인하고 다시 켜 보세요")
        case .reachCheckFailed:
            ProblemText(cause: "요청이 프록시를 거치지 않아서 켜지 않았어요", action: "VPN이나 다른 프록시 앱을 끄고 다시 켜 보세요")
        case .systemProxyFailed:
            ProblemText(cause: "네트워크 프록시 설정을 바꾸지 못했어요", action: "잠시 뒤 다시 켜 보세요")
        case .systemProxyChanged:
            ProblemText(cause: "네트워크 프록시 설정이 다른 곳에서 바뀌어서 껐어요", action: "다시 켜 보세요. 또 꺼지면 VPN이나 다른 프록시 앱을 확인해 주세요")
        case .restoreIncomplete:
            ProblemText(cause: "네트워크 프록시 설정을 다 되돌리지 못했어요", action: "터미널에서 pxs restore 를 실행해 주세요")
        }
    }

    /// The kind's words, except where the restore that came with it left
    /// services behind: then the words say which, and what to do.
    public static func problem(_ problem: Problem) -> ProblemText {
        guard let restore = problem.restore, !restore.isComplete else { return self.problem(problem.kind) }
        let cause: String
        switch problem.kind {
        case .engineExited: cause = "프록시가 갑자기 멈췄는데 네트워크 설정을 다 되돌리지 못했어요"
        case .restoreIncomplete: cause = self.problem(problem.kind).cause
        default: cause = self.problem(problem.kind).cause + ". 네트워크 설정도 다 되돌리지 못했어요"
        }
        return ProblemText(cause: cause + remainingSuffix(restore), action: restoreAction)
    }

    static func remainingSuffix(_ restore: RestoreSummary) -> String {
        restore.remaining.isEmpty ? "" : ": " + restore.remaining.joined(separator: ", ")
    }

    public static let restoreAction = "터미널에서 pxs restore 를 실행해 주세요"

    /// The kind's words, except a timed-out write whose restore left
    /// services behind: then the words say which, and what to do.
    public static func failure(_ error: ControlError) -> String {
        if error.kind == .systemProxyTimedOut, let restore = error.detail?["restore"]?.decoded(as: RestoreSummary.self), !restore.isComplete {
            return "네트워크 설정 명령이 끝나지 않아서 켜지 않았는데, 네트워크 설정도 다 되돌리지 못했어요" + remainingSuffix(restore) + ". " + restoreAction
        }
        return failure(error.kind)
    }

    // MARK: Accessibility names

    public static let powerSwitchLabel = "Proxy Switch 켜기"
    public static func ruleSwitchLabel(_ pattern: String, note: String?) -> String {
        note.map { "\($0), \(pattern) 규칙 켜기" } ?? "\(pattern) 규칙 켜기"
    }

    public static let trustLost = ProblemText(cause: "인증서 신뢰가 사라졌어요", action: "인증서를 다시 설치해 주세요")
    public static func localServerDown(_ targets: [String]) -> ProblemText {
        // Which ones is told by the red dots on their rows.
        ProblemText(cause: targets.count == 1 ? "\(targets[0]) 이 응답하지 않아요" : "서버 \(targets.count)곳이 응답하지 않아요",
                    action: nil)
    }
    public static func projectRules(count: Int, path: String) -> String { "프로젝트 규칙 \(count)개가 끌 때까지 함께 동작해요 · \(path)" }
    public static let caExpired = ProblemText(cause: "인증서 기간이 끝났어요", action: "설정에서 인증서를 다시 만들어 주세요")

    public static func configIssue(_ kind: ConfigIssue.Kind) -> String {
        switch kind {
        case .setAside: "설정 파일을 읽지 못해서 옆에 두고 새로 시작했어요"
        case .couldNotSetAside: "설정 파일을 읽지 못해서 지금은 바꾼 내용을 저장할 수 없어요"
        case .rejectedEdit: "설정 파일에 잘못된 내용이 있어서 이전 규칙을 그대로 쓰고 있어요"
        case .fileMissing: "설정 파일이 사라졌어요. 지금 규칙은 그대로 쓰고 있어요"
        }
    }

    /// The kind's sentence, then where the file went and what was refused.
    public static func configIssue(_ issue: ConfigIssue) -> String {
        var text = configIssue(issue.kind)
        if let movedTo = issue.movedTo { text += "\n옮긴 파일: \(movedTo)" }
        if let error = issue.fileError { text += "\n이유: " + configFileError(error) }
        for problem in issue.ruleProblems { text += "\n규칙 \(problem.id): " + ruleProblem(problem.reason) }
        return text
    }

    public static func configFileError(_ error: ConfigFileError) -> String {
        switch error {
        case .notJSON: "JSON 으로 읽히지 않아요"
        case .missingField(let at): "\(at) 칸이 없어요"
        case .wrongType(let at): "\(at) 칸의 형식이 맞지 않아요"
        case .unknownValue(let at, let value): "\(at) 칸의 값 \(value) 는 쓸 수 없어요"
        case .unsupportedVersion(let version): "버전 \(version) 파일은 읽을 수 없어요"
        case .invalidRules(let problems): problems.map { "규칙 \($0.id): " + ruleProblem($0.reason) }.joined(separator: ", ")
        }
    }

    public static func ruleProblem(_ reason: RuleProblem.Reason) -> String {
        switch reason {
        case .idEmpty, .idDuplicate: idProblem
        case .nameInvalid: nameInvalid
        case .nameDuplicate: nameDuplicate
        case .noteInvalid: noteInvalid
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
        }
    }

    /// Why an action from the panel did not go through.
    public static func failure(_ kind: ControlErrorKind) -> String {
        switch kind {
        case .usage, .invalidRule: "규칙 내용을 확인해 주세요"
        case .ambiguousRule: "같은 패턴의 규칙이 여러 개예요"
        case .notFound: "그 규칙을 찾지 못했어요"
        case .ruleConflict: "같은 패턴에 다른 대상을 가진 규칙이 있어요"
        case .projectNeedsApproval: "프로젝트 규칙이 다른 서버로 보내거나 헤더를 바꿔요. 허용 옵션을 붙여 다시 켜 주세요"
        case .onboardingIncomplete: "인증서를 먼저 설치해 주세요"
        case .reachCheckFailed: "요청이 프록시를 거치지 않아서 켜지 않았어요"
        case .engineFailed: "프록시를 시작하지 못했어요"
        case .systemProxyFailed: "네트워크 프록시 설정을 바꾸지 못했어요"
        case .systemProxyTimedOut: "네트워크 설정 명령이 끝나지 않아서 켜지 않고 되돌렸어요. 잠시 뒤 다시 켜 보세요"
        case .settingsWriteFailed: "설정 파일을 저장하지 못했어요"
        case .settingsUnavailable: "설정 파일을 읽지 못해서 저장할 수 없어요"
        case .appUnreachable, .ownerAlreadyRunning: "다른 Proxy Switch 가 이미 실행 중이에요"
        case .restoreIncomplete: "네트워크 프록시 설정을 다 되돌리지 못했어요. " + restoreAction
        case .shuttingDown: "Proxy Switch 를 끄는 중이라 바꿀 수 없어요"
        case .changedSincePreview: "미리 본 뒤 규칙이 바뀌었어요. 바뀐 내용으로 다시 확인해 주세요"
        case .certificateChanging: "인증서를 바꾸는 중이라 지금은 켤 수 없어요"
        case .protocolError, .internalFailure: "알 수 없는 문제가 생겼어요"
        }
    }

    // MARK: Main screen

    public static let emptyTitle = "아직 규칙이 없어요"
    public static let emptyExamplePattern = "app.example.com"
    public static let emptyExampleTarget = "localhost:3000"
    public static let addRule = "규칙 추가"
    public static let cliBadge = "CLI"
    public static let cliBadgeHelp = "CLI로 추가됨"
    public static let passthroughTarget = "실서버 유지"
    public static let recentRequests = "최근 요청"
    public static let settings = "설정"
    public static let quit = "종료"
    public static let turnOn = "켜기"
    public static let turnOff = "끄기"
    public static let reachUnknown = "확인 중"
    public static let reachUp = "대상 서버가 응답해요"
    public static let reachDown = "대상 서버가 응답하지 않아요"
    public static let dragToReorder = "끌어서 순서 바꾸기"

    // MARK: Rule form

    public static let addTitle = "규칙 추가"
    public static let editTitle = "규칙 편집"
    public static let patternLabel = "패턴"
    public static let patternPlaceholder = "app.example.com/api"
    public static let regexLabel = "정규식"
    public static let regexPlaceholder = "https://app\\.example\\.com/v[0-9]+/.*"
    public static let targetLabel = "대상"
    public static let targetPlaceholder = "localhost:3000"
    public static let targetHint = "포트, localhost:포트 또는 https:// 주소"
    public static let targetModeLabel = "보낼 곳"
    public static let targetModeServer = "다른 서버"
    public static let targetModePassthrough = passthroughTarget
    public static let passthroughExplained = "요청을 원래 서버로 그대로 보내요. 고급에서 헤더를 바꿀 수 있어요"
    public static let noteLabel = "메모"
    public static let notePlaceholder = "이 규칙이 무엇인지 적어 두세요 (선택)"
    public static let advanced = "고급"
    public static let savingRule = "저장하는 중"
    public static let moveUp = "위로 옮기기"
    public static let moveDown = "아래로 옮기기"
    public static let patternModeLabel = "패턴 종류"
    public static let patternModeAddress = "주소"
    public static let patternModeRegex = "정규식"
    public static let regexHostsLabel = "적용할 사이트"
    public static let regexHostsHint = "이 사이트로 가는 요청만 정규식으로 검사해요"
    public static let regexHostsPlaceholder = "app.example.com, *.example.com"
    public static let keepHost = "Host 헤더를 원래 사이트 이름으로 보내기"
    public static let rewriteOrigin = "Origin·Referer 를 대상 주소로 바꾸기"
    public static let rewriteOriginHint = "대상 서버가 요청이나 HMR을 막을 때 켜세요"
    public static let headersLabel = "요청 헤더"
    public static let headerNamePlaceholder = "이름"
    public static let headerValuePlaceholder = "값"
    public static let addHeader = "헤더 추가"
    public static let save = "저장"
    public static let cancel = "취소"
    public static let delete = "규칙 삭제"
    public static let back = "뒤로"
    public static let ruleOn = "이 규칙 켜기"

    // MARK: Field errors, from Core's checks

    public static func patternError(_ error: PatternError) -> String {
        switch error {
        case .empty: "패턴을 적어 주세요"
        case .surroundingWhitespace: "앞뒤 공백을 지워 주세요"
        case .notAURL: "주소 모양이 아니에요. 예: app.example.com/api"
        case .unsupportedScheme(let scheme): "\(scheme) 는 쓸 수 없어요. http, https, ws, wss 만 돼요"
        case .hostInvalid(let host): "호스트 이름이 올바르지 않아요: \(host)"
        case .portOutOfRange: "포트는 1부터 65535 사이여야 해요"
        case .userInfoNotAllowed: "사용자 이름이나 암호는 넣을 수 없어요"
        case .queryNotAllowed: "? 뒤의 쿼리는 넣을 수 없어요. 경로 아래 전부가 걸려요"
        case .fragmentNotAllowed: "# 뒤는 넣을 수 없어요"
        case .wildcardInPath: "* 는 호스트 맨 앞에만 쓸 수 있어요"
        case .wildcardTooBroad(let host): "\(host) 는 범위가 너무 넓어요. *. 뒤에 example.com 처럼 점이 들어간 도메인을 적어 주세요"
        case .hostHasNoASCIIForm(let host): "호스트 이름을 xn-- 로 시작하는 영문 형태로 바꿀 수 없어요(라벨이 63자를 넘는 등): \(host)"
        }
    }

    public static let targetInvalid = "포트, localhost:포트, http(s) 주소, passthrough 중 하나를 적어 주세요"
    public static let nameInvalid = "이름이 너무 길거나 쓸 수 없는 글자가 있어요"
    public static let nameDuplicate = "같은 이름의 규칙이 이미 있어요"
    public static let noteInvalid = "메모는 줄바꿈 없이 \(RuleBook.noteLimit)자까지 적을 수 있어요"
    public static let regexDoesNotCompile = "정규식을 읽지 못했어요"
    public static let regexHostsEmpty = "정규식 규칙은 적용할 사이트를 하나 이상 적어야 해요"
    public static let stripPathWithoutPath = "패턴에 빼고 보낼 경로가 없어요"
    public static let stripPrefixInvalid = "경로 앞부분은 / 로 시작하고 / 로 끝나지 않아야 해요"
    public static let localPortOutOfRange = "포트는 1부터 65535 사이여야 해요"
    public static let remoteURLInvalid = "경로 없는 http(s) 주소를 적어 주세요. 예: https://staging.example.com"
    public static func headerNameInvalid(_ name: String) -> String { "헤더 이름을 쓸 수 없어요: \(name)" }
    public static func headerForbidden(_ name: String) -> String { "\(name) 헤더는 바꿀 수 없어요" }
    public static func headerDuplicate(_ name: String) -> String { "\(name) 헤더가 두 번 있어요" }
    public static func headerValueInvalid(_ name: String) -> String { "\(name) 헤더 값에 줄바꿈을 넣을 수 없어요" }
    public static func headerValueMissing(_ name: String) -> String { "\(name) 헤더 값을 채워 주세요" }
    public static let idProblem = "규칙 식별자에 문제가 있어요"

    // MARK: Settings

    public static let launchAtLogin = "로그인할 때 열기"
    public static let launchAtLoginNeedsApproval = "시스템 설정 > 일반 > 로그인 항목에서 허용해 주세요"
    public static let showRuleCount = "메뉴 막대에 규칙 수 보이기"
    public static let rulesSection = "규칙"
    public static let importRules = "가져오기…"
    public static let exportRules = "내보내기…"
    public static let exportWarningTitle = "헤더 값도 함께 내보내져요"
    public static let exportWarningBody = "규칙의 요청 헤더에 토큰 같은 값이 있으면 받는 사람이 볼 수 있어요."
    public static let exportWithValues = "값 포함해서 내보내기"
    public static let exportWithoutValues = "헤더 값 빼고 내보내기"
    public static let exportDone = "내보냈어요"
    public static let certificateSection = "인증서"
    public static let certificateReady = "설치됐어요"
    public static let certificateIncomplete = "설치가 끝나지 않았어요"
    public static func certificateUnreadable(_ reason: String) -> String { "상태를 읽지 못했어요: \(reason)" }
    public static let certificateSetUp = "인증서 설치"
    public static let certificateRemove = "인증서 제거"
    public static let certificateRemoveConfirm = "인증서를 제거하면 프록시가 꺼져요. 다시 켜려면 인증서를 새로 설치해야 해요."
    public static let certificateRemoved = "인증서를 제거했어요"
    public static func certificateRemoveFailed(_ reason: String) -> String { "인증서를 다 제거하지 못했어요. 파일은 그대로 두었으니 다시 시도해 주세요: \(reason)" }
    public static func certificateOldNotRemoved(_ detail: String) -> String {
        "이전 인증서를 키체인에서 지우지 못해서 새로 만들지 않았어요. 다시 시도하고 암호 창에서 승인해 주세요: \(detail)"
    }
    public static let cliSection = "pxs CLI"
    public static func cliInstalled(_ folder: String) -> String { "\(folder) 에 설치됨" }
    public static let cliNotInstalled = "설치 안 됨"
    public static let cliInstall = "설치"
    public static let cliUninstall = "제거"
    public static let cliNoFolder = "PATH 에 쓸 수 있는 폴더가 없어요. 아래 한 줄을 셸 설정 파일(~/.zshrc 등)에 넣어 주세요."
    public static func cliNameTaken(_ path: String) -> String { "\(path) 에 다른 파일이 있어서 건드리지 않았어요" }
    public static let copy = "복사"
    public static let copied = "복사했어요"
    public static let quitApp = "Proxy Switch 종료"

    // MARK: Import preview

    public static let importTitle = "가져오기 미리 보기"
    public static func importAdds(_ count: Int) -> String { "추가 \(count)개" }
    public static func importSkips(_ count: Int) -> String { "같은 규칙이라 건너뜀 \(count)개" }
    public static func importConflicts(_ count: Int) -> String { "충돌 \(count)개 (추가하지 않아요)" }
    public static let importConflictSameMatch = "같은 패턴에 대상이나 옵션이 달라요"
    public static let importConflictName = "같은 이름의 규칙이 이미 있어요"
    public static let importNeedsHeaderValues = "헤더 값이 빠져 있어서 꺼진 채로 추가돼요"
    public static let importNothing = "추가할 규칙이 없어요"
    public static let importConfirm = "추가하기"
    public static func importUnreadable(_ detail: String) -> String { "규칙 파일로 읽지 못했어요: \(detail)" }
    public static let importCurrent = "지금"
    public static let importHosts = "적용할 사이트"
    public static let importWildcard = "와일드카드"
    public static let importOtherRemote = "다른 서버로 보내요"
    public static func importHeaders(_ names: [String]) -> String { "헤더 바꿈: " + names.joined(separator: ", ") + " (값 숨김)" }
    public static let importRewritesOrigin = "Origin 바꾸기"
    public static func importStrips(_ path: String) -> String { "앞부분 떼기 " + path }
    public static let importAddsOn = "켜진 채 추가돼요"
    public static let importAddsOff = "꺼진 채 추가돼요"

    // MARK: Request log

    public static let logTitle = "최근 요청"
    public static let logEmpty = "아직 기록이 없어요. 켜져 있는 동안의 요청만 남아요."
    public static let logNoRule = "규칙 없음"
    public static func logDuration(_ milliseconds: Int) -> String { "\(milliseconds)ms" }
    public static let logFailed = "실패"
    /// The engine's failure codes (`RequestFailure`) in words; a code with no
    /// entry is shown as it is.
    public static func logFailure(_ code: String) -> String {
        switch code {
        case "connectFailed": "대상 서버에 연결하지 못했어요"
        case "tlsTimeout": "대상 서버와의 TLS 연결이 시간 안에 끝나지 않았어요"
        case "noResponse": "대상 서버가 시간 안에 응답하지 않았어요"
        case "tlsFailed": "대상 서버의 인증서를 믿을 수 없어요"
        case "closedWithoutResponse": "대상 서버가 응답 없이 연결을 끊었어요"
        case "badResponse": "대상 서버의 응답을 읽지 못했어요"
        case "clientClosed": "브라우저가 먼저 연결을 끊었어요"
        case "upstreamClosed": "응답 도중 대상 서버가 연결을 끊었어요"
        case "tooManyInformational": "대상 서버가 중간 응답만 너무 많이 보냈어요"
        case "requestBodyTimeout": "요청 본문이 오다가 멈췄어요"
        case "urlTooLongForRegex": "주소가 너무 길어 정규식 규칙을 판정하지 못했어요"
        case "regexTimedOut": "정규식 판정이 너무 오래 걸려 멈췄어요"
        case "unsupportedTransferCoding": "요청 본문의 전송 방식(압축 등)을 처리할 수 없어 보내지 않았어요"
        default: code
        }
    }

    // MARK: Onboarding

    public static let onboardingWindowTitle = "Proxy Switch 시작하기"
    public static let introTitle = "사이트 요청을 원하는 서버로"
    public static let introBody = "규칙에 맞는 https 요청만 골라서 내 컴퓨터의 개발 서버나 다른 서버로 보내요. 나머지 요청은 그대로 지나가요."
    public static let introPoints = [
        "메뉴 막대에서 한 번에 켜고 꺼요",
        "끄면 네트워크 설정을 원래대로 되돌려요",
        "터미널과 AI 에이전트는 pxs CLI로 같은 일을 해요",
    ]
    public static let next = "다음"
    public static let certificateTitle = "인증서 설치하기"
    public static let certificateBody = "https 요청을 받아서 다른 서버로 보내려면 이 Mac 전용 인증서가 필요해요. 인증서는 이 Mac 안에만 보관해요."
    public static let certificateRisk = "인증서 키 파일이 유출되면 다른 사람이 이 Mac의 https 통신을 엿볼 수 있어요. 설정 폴더를 공유하거나 업로드하지 마세요."
    public static let certificateButton = "인증서 설치"
    public static let certificateWorking = "설치하는 중이에요. 암호 창이 뜨면 승인해 주세요"
    public static let certificateDone = "인증서를 설치했어요"
    public static let retry = "다시 시도"
    public static let certificateDenied = "암호 창에서 승인하지 않아 인증서를 설치하지 못했어요. 다시 시도해 주세요."
    public static func certificateCreateFailed(_ detail: String) -> String { "인증서를 만들지 못했어요: \(detail)" }
    public static func certificateTrustFailed(_ detail: String) -> String { "인증서를 신뢰 목록에 넣지 못했어요: \(detail)" }
    public static func certificateStillIncomplete(_ gaps: String) -> String { "설치했지만 아직 쓸 수 없어요: \(gaps)" }
    public static func gap(_ gap: OnboardingGap) -> String {
        switch gap {
        case .caKeyMissing: "키 파일 없음"
        case .caCertificateMissing: "인증서 파일 없음"
        case .caExpired: "인증서 기간이 끝남"
        case .certificateNotInKeychain: "키체인에 없음"
        case .sslTrustMissing: "신뢰 설정 없음"
        }
    }
    public static let cliTitle = "pxs CLI 설치하기"
    public static let cliBody = "터미널이나 AI 에이전트에서 규칙을 추가하고 프록시를 켜고 끌 수 있어요. 관리자 암호 없이 설치돼요."
    public static let cliExample = "pxs map app.example.com localhost:3000"
    public static let cliExampleNote = "예: app.example.com 요청을 localhost:3000 으로 보내기"
    public static let skip = "건너뛰기"
    public static let finish = "끝내기"
    public static let notificationsNote = "끝내면 알림 권한을 요청해요. 프록시가 멈추거나 인증서를 못 쓰게 될 때만 알려요."

    // MARK: Notifications

    public static let alertEngineExitedTitle = "프록시가 멈췄어요"
    public static let alertEngineExitedBody = "네트워크 설정을 원래대로 되돌렸어요. 메뉴 막대에서 다시 켤 수 있어요."
    public static func alertEngineExitedIncompleteBody(_ remaining: [String]) -> String {
        "네트워크 설정을 다 되돌리지 못했어요. 남은 곳: \(remaining.joined(separator: ", ")). 터미널에서 pxs restore 를 실행해 주세요."
    }
    public static let alertLeftoverTitle = "남아 있던 프록시 설정을 되돌렸어요"
    public static let alertLeftoverIncompleteTitle = "남아 있던 프록시 설정을 다 되돌리지 못했어요"
    public static func alertLeftoverBody(_ services: [String]) -> String { "지난번에 되돌리지 못한 설정이 있었어요: \(services.joined(separator: ", "))" }
    public static func alertLeftoverIncompleteBody(restored: [String], remaining: [String]) -> String {
        let back = restored.isEmpty ? "" : "되돌린 곳: \(restored.joined(separator: ", ")). "
        return back + "아직 남은 곳: \(remaining.joined(separator: ", ")). 터미널에서 pxs restore 를 실행해 주세요."
    }
    public static let alertTrustLostTitle = "인증서 신뢰가 사라졌어요"
    public static let alertTrustLostBody = "https 요청을 보내려면 인증서를 다시 설치해 주세요."
}
