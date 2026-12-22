import Foundation
import ProxySwitchCore

/// The page a browser shows when the engine could not reach where a request
/// was going, or would not send it. In order: what happened, that this Mac's
/// Proxy Switch sent the page and not the site, what to do, and a way to try
/// again. Never replaced by the real server's answer. Worded in
/// `Language.current`. Only the target address, the addresses tried and the
/// rule's name go in, never a header, the query or a path on this Mac.
enum ErrorPage {
    static func cannotConnect(to address: String, tried: [String], local: Bool) -> Page {
        let triedText = tried.isEmpty ? "" : " (" + tried.joined(separator: ", ") + ")"
        let advice = local
            ? t("개발 서버가 켜져 있는지, 규칙의 포트가 맞는지 확인해 주세요. 실서버를 보려면 Proxy Switch 에서 이 규칙을 꺼 주세요.",
                "Check that the dev server is running and the rule’s port is right. To see the real server, turn off this rule in Proxy Switch.")
            : t("네트워크 연결과 주소를 확인해 주세요. 계속되면 Proxy Switch 에서 이 규칙을 꺼 주세요.",
                "Check your network connection and the address. If this keeps happening, turn off this rule in Proxy Switch.")
        return page(title: t("연결하지 못했어요", "Couldn’t connect"),
                    line: t(address + triedText + " 에 연결하지 못했어요.", "Couldn’t connect to " + address + triedText + "."), advice: advice)
    }

    static func certificateRejected(for address: String) -> Page {
        page(title: t("인증서를 확인하지 못했어요", "Couldn’t verify the certificate"),
             line: t(address + " 의 인증서를 이 Mac 이 신뢰하지 않아 연결을 끊었어요.",
                     "This Mac doesn’t trust the certificate of " + address + ", so the connection was closed."),
             advice: t("주소가 맞는지 확인해 주세요. 이 확인을 건너뛰는 설정은 없어요.", "Check that the address is right. There’s no setting to skip this check."))
    }

    static func badUpstream(_ address: String) -> Page {
        page(title: t("응답을 읽지 못했어요", "Couldn’t read the response"),
             line: t(address + " 에서 올바른 HTTP 응답이 오지 않았어요.", address + " didn’t send a valid HTTP response."),
             advice: t("대상 서버의 로그를 확인해 주세요.", "Check the target server’s logs."))
    }

    static func urlTooLongForRegex(rule: String, limit: Int) -> Page {
        page(title: t("주소가 너무 길어 규칙을 판정하지 못했어요", "The address is too long to check against the rule"),
             line: t("‘\(rule)’ 정규식 규칙은 \(limit)바이트 이하인 주소만 판정해요. 이 요청은 그보다 길어서 어디로도 보내지 않았어요.",
                     "The regex rule ‘\(rule)’ only checks addresses up to \(limit) bytes. This request was longer, so it wasn’t sent anywhere."),
             advice: t("주소를 줄이거나, 이 호스트에는 간단 패턴 규칙을 써 주세요.", "Shorten the address, or use a simple pattern rule for this host."))
    }

    static func regexTimedOut(rule: String) -> Page {
        page(title: t("규칙 판정이 너무 오래 걸렸어요", "Checking the rule took too long"),
             line: t("‘\(rule)’ 정규식 규칙이 이 주소를 정해진 시간 안에 판정하지 못해 멈췄어요. 이 요청은 어디로도 보내지 않았어요.",
                     "The regex rule ‘\(rule)’ couldn’t check this address in time, so it was stopped. This request wasn’t sent anywhere."),
             advice: t("정규식에서 (a|aa)+ 처럼 겹치는 반복을 없애거나, 이 호스트에는 간단 패턴 규칙을 써 주세요.",
                       "Remove overlapping repetition like (a|aa)+ from the regex, or use a simple pattern rule for this host."))
    }

    static func graphQLBodyTooLarge(rule: String, limit: Int) -> Page {
        page(title: t("본문이 너무 커서 규칙을 판정하지 못했어요", "The request body is too large to check against the rule"),
             line: t("‘\(rule)’ 규칙은 GraphQL 이름을 \(limit)바이트 이하인 본문에서만 읽어요. 이 요청은 그보다 커서 어디로도 보내지 않았어요.",
                     "The rule ‘\(rule)’ reads the GraphQL name only from bodies up to \(limit) bytes. This request was larger, so it wasn’t sent anywhere."),
             advice: t("요청의 변수를 줄이거나, Proxy Switch 에서 이 규칙의 GraphQL 이름을 비우거나 규칙을 꺼 주세요.",
                       "Send smaller variables, or clear this rule’s GraphQL names or turn it off in Proxy Switch."))
    }

    static func graphQLBodyEncoded(rule: String) -> Page {
        page(title: t("압축된 본문이라 규칙을 판정하지 못했어요", "The request body is compressed, so the rule couldn’t be checked"),
             line: t("‘\(rule)’ 규칙은 본문에서 GraphQL 이름을 읽는데, 이 요청은 Content-Encoding 이 붙어 읽을 수 없어서 어디로도 보내지 않았어요.",
                     "The rule ‘\(rule)’ reads the GraphQL name from the body, but this request has a Content-Encoding and can’t be read, so it wasn’t sent anywhere."),
             advice: t("앱에서 요청 압축을 끄거나, Proxy Switch 에서 이 규칙의 GraphQL 이름을 비우거나 규칙을 꺼 주세요.",
                       "Turn off request compression in the app, or clear this rule’s GraphQL names or turn it off in Proxy Switch."))
    }

    static func noResponse(_ address: String, waitedMilliseconds: Int64) -> Page {
        page(title: t("응답이 오지 않았어요", "No response"),
             line: t(address + " 에서 \(waitedMilliseconds)ms 안에 응답이 시작되지 않았어요.", address + " didn’t start responding within \(waitedMilliseconds)ms."),
             advice: t("대상 서버가 멈췄는지 로그를 확인해 주세요.", "Check the target server’s logs to see whether it’s stuck."))
    }

    static func tlsTimedOut(_ address: String) -> Page {
        page(title: t("보안 연결을 맺지 못했어요", "Couldn’t make a secure connection"),
             line: t(address + " 쪽 TLS 협상이 끝나지 않았어요.", "The TLS handshake with " + address + " didn’t finish."),
             advice: t("주소와 포트가 https 서버인지 확인해 주세요.", "Check that the address and port belong to an https server."))
    }

    /// A phone's request whose own host turned out to be this Mac. The
    /// target is left out: it is the name the phone asked for.
    static func targetOnThisMac() -> Page {
        page(title: t("이 Mac 으로는 보내지 않았어요", "This wasn’t sent to the Mac itself"),
             line: t("휴대폰의 요청이 이 Mac 자신을 가리켜서 보내지 않았어요.", "The phone’s request pointed at this Mac itself, so it wasn’t sent."),
             advice: t("이 Mac 의 개발 서버를 휴대폰에서 보려면 규칙의 대상을 그 서버의 포트로 정해 주세요.",
                       "To reach a dev server on this Mac from the phone, set the rule’s target to that server’s port."))
    }

    private static func t(_ korean: String, _ english: String) -> String {
        Language.current.text(korean, english)
    }

    private static func page(title: String, line: String, advice: String) -> Page {
        PageFrame.page(title: title + " · Proxy Switch", kind: .noScript, body: """
        <h1>\(title)</h1>
        <p>\(line)</p>
        <p class="sender">\(t("이 페이지는 사이트가 아니라 이 Mac 의 Proxy Switch 가 보냈어요.", "This page came from Proxy Switch on this Mac, not from the site."))</p>
        <h2>\(t("할 일", "What to do"))</h2>
        <p>\(advice)</p>
        <p class="actions"><a class="button" href="">\(t("다시 시도", "Try Again"))</a></p>
        """)
    }
}
