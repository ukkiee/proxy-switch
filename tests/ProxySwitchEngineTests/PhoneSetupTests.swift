import Foundation
import NIOCore
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// The setup page a paired phone lands on and the progress it reads. The
/// listener's guarantees hold for these paths too: a device not let in gets
/// nothing from them, they answer only to the listener's own Host, and the
/// progress is the asking device's own, kept in memory and dropped with it.
@Suite struct PhoneSetupTests {
    static let iPhoneAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    static func get(_ port: Int, _ path: String, agent: String? = nil) async throws -> String {
        let agentLine = agent.map { "User-Agent: \($0)\r\n" } ?? ""
        return try await PhoneTests.exchange(port: port, "GET \(path) HTTP/1.1\r\n\(PhoneTests.own(port))\(agentLine)Connection: close\r\n\r\n")
    }

    static func body(_ answer: String) throws -> String {
        String(answer[try #require(answer.range(of: "\r\n\r\n")).upperBound...])
    }

    static func status(_ port: Int) async throws -> [String: String] {
        let answer = try await Self.get(port, PhoneLink.setupStatusPath)
        #expect(answer.hasPrefix("HTTP/1.1 200"))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(try body(answer).utf8)) as? [String: Any])
        return object.mapValues { "\($0)" }
    }

    @Test func pairingRedirectsToTheSetupPageAndAUsedCodeExplainsItself() async throws {
        try await Harness.with([]) { harness in
            _ = try await PhoneTests.open(harness)
            let port = try await PhoneTests.phonePort(harness)
            let paired = try await PhoneTests.exchange(port: port, "GET /pair/\(PhoneTests.token) HTTP/1.1\r\n\(PhoneTests.own(port))\r\n")
            #expect(paired.hasPrefix("HTTP/1.1 303"))
            #expect(paired.contains("\r\nLocation: /setup\r\n"))
            #expect(paired.contains("\r\nContent-Length: 0\r\n"))
            #expect(!paired.contains(PhoneTests.token))

            // Reloading the old pairing URL: the code is used, and this device is let in.
            let again = try await Self.get(port, "/pair/\(PhoneTests.token)")
            #expect(again.hasPrefix("HTTP/1.1 404"))
            #expect(again.contains("Content-Type: text/html"))
            #expect(again.contains("href=\"/setup\""))
            #expect(!again.contains("<script"))
        }
    }

    @Test func anUnpairedDevicesUnusableCodePageNamesNeitherTheAppNorThisMac() async throws {
        try await Harness.with([]) { harness in
            _ = try await PhoneTests.open(harness)
            let port = try await PhoneTests.phonePort(harness)
            let wrong = String(repeating: "cd", count: PhoneLink.tokenBytes)
            let answer = try await Self.get(port, "/pair/\(wrong)")
            #expect(answer.hasPrefix("HTTP/1.1 404"))
            #expect(answer.contains("Content-Type: text/html"))
            for secret in ["Proxy Switch", "Local CA", "127.0.0.1", "\(port)", "/setup", harness.engine.identity.engineID, wrong] {
                #expect(!answer.contains(secret), "\(secret)")
            }
            #expect(!answer.contains("<script"))
            #expect(answer.contains("Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"))
        }
    }

    @Test func theSetupPageHasTheCertificatePACAndUndoStepsAndOneNoncedScript() async throws {
        try await Harness.with([rule("a", "internal.acme.test", .local(port: 3000))]) { harness in
            _ = try await PhoneTests.open(harness, devices: ["127.0.0.1"], token: nil)
            let port = try await PhoneTests.phonePort(harness)
            let answer = try await Self.get(port, PhoneLink.setupPath, agent: Self.iPhoneAgent)
            #expect(answer.hasPrefix("HTTP/1.1 200"))
            let page = try Self.body(answer)
            #expect(page.contains("href=\"/proxy-switch-ca.cer\""))
            #expect(page.contains(">http://127.0.0.1:\(port)/proxy.pac</code>"))
            // The phone's own steps open first; the other's stay folded.
            let iPhone = try #require(page.range(of: "<details open><summary>iPhone"))
            let android = try #require(page.range(of: "<details><summary>Android"))
            #expect(iPhone.lowerBound < android.lowerBound)
            // The User-Agent picks the steps and never comes back.
            #expect(!page.contains("15E148"))
            #expect(!page.contains("internal.acme.test"))
            #expect(!page.contains("PRIVATE KEY"))

            let policy = try #require(answer.split(separator: "\r\n").first { $0.hasPrefix("Content-Security-Policy: ") })
            let nonceStart = try #require(policy.range(of: "script-src 'nonce-")).upperBound
            let nonce = String(policy[nonceStart...].prefix(32))
            #expect(nonce.count == 32 && nonce.allSatisfy(\.isHexDigit))
            #expect(policy.contains("connect-src 'self'"))
            #expect(!policy.contains("script-src 'unsafe-inline'"))
            #expect(page.components(separatedBy: "<script").count == 2)
            #expect(page.contains("<script nonce=\"\(nonce)\">"))
            #expect(answer.contains("X-Content-Type-Options: nosniff"))
        }
    }

    @Test func progressIsWhatTheEngineSawThisDeviceDoAndNothingElse() async throws {
        let target = try await FakeServer.start(reply: .text("local"))
        try await Harness.with([rule("a", "plain.test", .local(port: target.port))]) { harness in
            _ = try await PhoneTests.open(harness, devices: ["127.0.0.1"], token: nil)
            let port = try await PhoneTests.phonePort(harness)
            #expect(try await Self.status(port) == ["certificate": "0", "pac": "0", "proxied": "0", "tls": "none"])

            _ = try await Self.get(port, PhoneLink.certificatePath)
            _ = try await Self.get(port, PhoneLink.pacPath)
            #expect(try await Self.status(port) == ["certificate": "1", "pac": "1", "proxied": "0", "tls": "none"])
            let proxied = try await PhoneTests.exchange(port: port, "GET http://plain.test/x?q=secret HTTP/1.1\r\nHost: plain.test\r\nConnection: close\r\n\r\n")
            #expect(proxied.hasPrefix("HTTP/1.1 200"))
            let answer = try await Self.get(port, PhoneLink.setupStatusPath)
            #expect(try Self.body(answer).contains("\"proxied\":true"))
            for leak in ["plain.test", "secret", "127.0.0.1", "\(target.port)"] {
                #expect(!(try Self.body(answer)).contains(leak), "\(leak)")
            }
            let page = try await Self.get(port, PhoneLink.setupPath)
            #expect(page.contains("<div id=\"finished\" class=\"finished\"><p class=\"status\">"))

            // Disconnecting forgets it; pairing again starts over.
            _ = try await PhoneTests.admin(harness, "POST", harness.engine.identity.phoneRevokePath, body: #"{"device":"127.0.0.1"}"#)
            #expect(try await Self.get(port, PhoneLink.setupStatusPath) == "")
            _ = try await PhoneTests.open(harness, devices: ["127.0.0.1"], token: nil)
            #expect(try await Self.status(port) == ["certificate": "0", "pac": "0", "proxied": "0", "tls": "none"])

            // Closing the phone connection forgets it too.
            _ = try await Self.get(port, PhoneLink.pacPath)
            _ = try await PhoneTests.admin(harness, "DELETE", harness.engine.identity.phonePath)
            _ = try await PhoneTests.open(harness, devices: ["127.0.0.1"], token: nil)
            let reopened = try await PhoneTests.phonePort(harness)
            #expect(try await Self.status(reopened)["pac"] == "0")
        }
        await target.stop()
    }

    @Test func aTLSHandshakeInsideThePhonesTunnelIsNotedEitherWay() async throws {
        try await Harness.with([rule("a", "secure.test", .local(port: 3000))]) { harness in
            _ = try await PhoneTests.open(harness, devices: ["127.0.0.1"], token: nil)
            let port = try await PhoneTests.phonePort(harness)

            // A phone that does not trust the engine's CA rejects its certificate.
            let stranger = try TestCA.make()
            let refused = try await TestClient.connect(port: port)
            try await refused.send("CONNECT secure.test:443 HTTP/1.1\r\nHost: secure.test:443\r\n\r\n")
            try await refused.waitFor("\r\n\r\n")
            refused.clear()
            try await refused.startTLS(trusting: [stranger.root], serverName: "secure.test")
            try await refused.waitClosed()
            try await Self.waitFor(port) { $0["tls"] == "failed" }
            #expect(try await Self.status(port)["proxied"] == "0")

            let trusted = try await TestClient.connect(port: port)
            try await trusted.send("CONNECT secure.test:443 HTTP/1.1\r\nHost: secure.test:443\r\n\r\n")
            try await trusted.waitFor("\r\n\r\n")
            trusted.clear()
            try await trusted.startTLS(trusting: [harness.ca.root], serverName: "secure.test")
            try await trusted.send("GET / HTTP/1.1\r\nHost: secure.test\r\nConnection: close\r\n\r\n")
            try await trusted.waitFor("HTTP/1.1 ")
            await trusted.close()
            try await Self.waitFor(port) { $0["tls"] == "ok" && $0["proxied"] == "1" }
        }
    }

    static func waitFor(_ port: Int, _ condition: ([String: String]) -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if condition(try await status(port)) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("progress never reached the expected state: \(try await status(port))")
    }

    @Test func aPhoneTellsItsPlatformByItsAgentOnly() {
        #expect(PhonePlatform(userAgent: Self.iPhoneAgent) == .iOS)
        #expect(PhonePlatform(userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15") == .iOS)
        #expect(PhonePlatform(userAgent: "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36") == .android)
        #expect(PhonePlatform(userAgent: "curl/8.7.1") == .other)
        #expect(PhonePlatform(userAgent: nil) == .other)
    }
}
