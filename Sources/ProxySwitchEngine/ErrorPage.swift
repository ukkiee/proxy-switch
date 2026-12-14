import Foundation

/// The page a browser shows when the engine could not reach where a request
/// was going. It names the app, the address, and what to do, and is never
/// replaced by the real server's answer.
enum ErrorPage {
    static func cannotConnect(to address: String, tried: [String], local: Bool) -> String {
        let triedText = tried.isEmpty ? "" : " (" + tried.joined(separator: ", ") + ")"
        let advice = local
            ? "개발 서버가 켜져 있는지, 규칙의 포트가 맞는지 확인하세요. 실서버를 보려면 Proxy Switch 에서 이 규칙을 끄세요."
            : "네트워크 연결과 주소를 확인하세요. 계속되면 Proxy Switch 에서 이 규칙을 끄세요."
        return page(title: "연결하지 못했습니다", line: address + triedText + " 에 연결하지 못했습니다.", advice: advice)
    }

    static func certificateRejected(for address: String) -> String {
        page(title: "인증서를 확인하지 못했습니다",
             line: address + " 의 인증서를 이 Mac 이 신뢰하지 않아 연결을 끊었습니다.",
             advice: "주소가 맞는지 확인하세요. 검증을 건너뛰는 설정은 없습니다.")
    }

    static func badUpstream(_ address: String) -> String {
        page(title: "응답을 읽지 못했습니다", line: address + " 이 올바른 HTTP 응답을 보내지 않았습니다.",
             advice: "대상 서버의 로그를 확인하세요.")
    }

    static func urlTooLongForRegex(rule: String, limit: Int) -> String {
        page(title: "주소가 너무 길어 규칙을 판정하지 못했습니다",
             line: "정규식 규칙 \(rule) 은 \(limit) 바이트까지의 주소만 판정합니다. 이 요청은 그보다 길어 어디로도 보내지 않았습니다.",
             advice: "주소를 줄이거나, 이 호스트에는 간단 패턴 규칙을 쓰세요.")
    }

    static func regexTimedOut(rule: String) -> String {
        page(title: "규칙 판정이 너무 오래 걸렸습니다",
             line: "정규식 규칙 \(rule) 이 이 주소를 정해진 시간 안에 판정하지 못해 멈췄습니다. 이 요청은 어디로도 보내지 않았습니다.",
             advice: "정규식에서 (a|aa)+ 처럼 겹치는 반복을 없애거나, 이 호스트에는 간단 패턴 규칙을 쓰세요.")
    }

    static func noResponse(_ address: String, waitedMilliseconds: Int64) -> String {
        page(title: "응답이 오지 않았습니다", line: address + " 이 \(waitedMilliseconds)ms 안에 응답을 시작하지 않았습니다.",
             advice: "대상 서버가 멈췄는지 로그를 확인하세요.")
    }

    static func tlsTimedOut(_ address: String) -> String {
        page(title: "보안 연결을 맺지 못했습니다", line: address + " 과의 TLS 협상이 끝나지 않았습니다.",
             advice: "주소와 포트가 https 서버인지 확인하세요.")
    }

    private static func page(title: String, line: String, advice: String) -> String {
        """
        <!doctype html>
        <html lang="ko"><head><meta charset="utf-8"><title>Proxy Switch: \(escape(title))</title>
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
