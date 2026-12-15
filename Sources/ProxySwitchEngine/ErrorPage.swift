import Foundation
import ProxySwitchCore

/// The page a browser shows when the engine could not reach where a request
/// was going. It names the app, the address, and what to do, and is never
/// replaced by the real server's answer. Worded in `Language.current`.
enum ErrorPage {
    static func cannotConnect(to address: String, tried: [String], local: Bool) -> String {
        let triedText = tried.isEmpty ? "" : " (" + tried.joined(separator: ", ") + ")"
        let advice = local
            ? t("개발 서버가 켜져 있는지, 규칙의 포트가 맞는지 확인하세요. 실서버를 보려면 Proxy Switch 에서 이 규칙을 끄세요.",
                "Check that the dev server is running and the rule’s port is right. To see the real server, turn off this rule in Proxy Switch.")
            : t("네트워크 연결과 주소를 확인하세요. 계속되면 Proxy Switch 에서 이 규칙을 끄세요.",
                "Check your network connection and the address. If this keeps happening, turn off this rule in Proxy Switch.")
        return page(title: t("연결하지 못했습니다", "Couldn’t connect"),
                    line: t(address + triedText + " 에 연결하지 못했습니다.", "Couldn’t connect to " + address + triedText + "."), advice: advice)
    }

    static func certificateRejected(for address: String) -> String {
        page(title: t("인증서를 확인하지 못했습니다", "Couldn’t verify the certificate"),
             line: t(address + " 의 인증서를 이 Mac 이 신뢰하지 않아 연결을 끊었습니다.",
                     "This Mac doesn’t trust the certificate of " + address + ", so the connection was closed."),
             advice: t("주소가 맞는지 확인하세요. 검증을 건너뛰는 설정은 없습니다.", "Check that the address is right. There’s no setting to skip this check."))
    }

    static func badUpstream(_ address: String) -> String {
        page(title: t("응답을 읽지 못했습니다", "Couldn’t read the response"),
             line: t(address + " 이 올바른 HTTP 응답을 보내지 않았습니다.", address + " didn’t send a valid HTTP response."),
             advice: t("대상 서버의 로그를 확인하세요.", "Check the target server’s logs."))
    }

    static func urlTooLongForRegex(rule: String, limit: Int) -> String {
        page(title: t("주소가 너무 길어 규칙을 판정하지 못했습니다", "The address is too long to check against the rule"),
             line: t("정규식 규칙 \(rule) 은 \(limit) 바이트까지의 주소만 판정합니다. 이 요청은 그보다 길어 어디로도 보내지 않았습니다.",
                     "Regex rule \(rule) only checks addresses up to \(limit) bytes. This request was longer, so it wasn’t sent anywhere."),
             advice: t("주소를 줄이거나, 이 호스트에는 간단 패턴 규칙을 쓰세요.", "Shorten the address, or use a simple pattern rule for this host."))
    }

    static func regexTimedOut(rule: String) -> String {
        page(title: t("규칙 판정이 너무 오래 걸렸습니다", "Checking the rule took too long"),
             line: t("정규식 규칙 \(rule) 이 이 주소를 정해진 시간 안에 판정하지 못해 멈췄습니다. 이 요청은 어디로도 보내지 않았습니다.",
                     "Regex rule \(rule) couldn’t check this address in time, so it was stopped. This request wasn’t sent anywhere."),
             advice: t("정규식에서 (a|aa)+ 처럼 겹치는 반복을 없애거나, 이 호스트에는 간단 패턴 규칙을 쓰세요.",
                       "Remove overlapping repetition like (a|aa)+ from the regex, or use a simple pattern rule for this host."))
    }

    static func noResponse(_ address: String, waitedMilliseconds: Int64) -> String {
        page(title: t("응답이 오지 않았습니다", "No response"),
             line: t(address + " 이 \(waitedMilliseconds)ms 안에 응답을 시작하지 않았습니다.", address + " didn’t start responding within \(waitedMilliseconds)ms."),
             advice: t("대상 서버가 멈췄는지 로그를 확인하세요.", "Check the target server’s logs to see whether it’s stuck."))
    }

    static func tlsTimedOut(_ address: String) -> String {
        page(title: t("보안 연결을 맺지 못했습니다", "Couldn’t make a secure connection"),
             line: t(address + " 과의 TLS 협상이 끝나지 않았습니다.", "The TLS handshake with " + address + " didn’t finish."),
             advice: t("주소와 포트가 https 서버인지 확인하세요.", "Check that the address and port belong to an https server."))
    }

    private static func t(_ korean: String, _ english: String) -> String {
        Language.current.text(korean, english)
    }

    private static func page(title: String, line: String, advice: String) -> String {
        """
        <!doctype html>
        <html lang="\(Language.current.rawValue)"><head><meta charset="utf-8"><title>Proxy Switch: \(escape(title))</title>
        <style>body{font:15px -apple-system,sans-serif;max-width:36em;margin:4em auto;padding:0 1em;color:#222}h1{font-size:1.3em}p.app{color:#888}</style>
        </head><body>
        <p class="app">Proxy Switch</p>
        <h1>\(escape(title))</h1>
        <p>\(escape(line))</p>
        <p>\(escape(advice))</p>
        </body></html>

        """
    }

    static func escape(_ text: String) -> String {
        var out = ""
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(character)
            }
        }
        return out
    }
}
