import Foundation
import NIOCore
import NIOPosix
import NIOSSL
import ProxySwitchCore
import Synchronization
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
            _ = try await Self.get(port, PhoneLink.pacPath)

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
            // No download seen: the page sends this iPhone to get the certificate, then trust it.
            let failing = try Self.body(try await Self.get(port, PhoneLink.setupPath, agent: Self.iPhoneAgent))
            #expect(failing.contains("<div id=\"tls-failed\" class=\"trouble\">"))
            let order = try #require(PageTests.shown("<div data-certificate=\"unseen\"", in: failing))
            #expect(order.contains("Certificate Trust Settings") || order.contains("인증서 신뢰 설정"))

            let trusted = try await TestClient.connect(port: port)
            try await trusted.send("CONNECT secure.test:443 HTTP/1.1\r\nHost: secure.test:443\r\n\r\n")
            try await trusted.waitFor("\r\n\r\n")
            trusted.clear()
            try await trusted.startTLS(trusting: [harness.ca.root], serverName: "secure.test")
            try await trusted.send("GET / HTTP/1.1\r\nHost: secure.test\r\nConnection: close\r\n\r\n")
            try await trusted.waitFor("HTTP/1.1 ")
            await trusted.close()
            try await Self.waitFor(port) { $0["tls"] == "ok" && $0["proxied"] == "1" }
            let fixed = try Self.body(try await Self.get(port, PhoneLink.setupPath, agent: Self.iPhoneAgent))
            #expect(fixed.contains("<div id=\"tls-failed\" class=\"trouble\" hidden>"))
            #expect(fixed.contains("<div id=\"finished\" class=\"finished\">"))

            // An app on the same phone that refuses the certificate after the browser took it.
            let app = try await TestClient.connect(port: port)
            try await app.send("CONNECT secure.test:443 HTTP/1.1\r\nHost: secure.test:443\r\n\r\n")
            try await app.waitFor("\r\n\r\n")
            app.clear()
            try await app.startTLS(trusting: [stranger.root], serverName: "secure.test")
            try await app.waitClosed()
            #expect(try await Self.status(port)["tls"] == "ok")
            let stillDone = try Self.body(try await Self.get(port, PhoneLink.setupPath, agent: Self.iPhoneAgent))
            #expect(stillDone.contains("<div id=\"tls-failed\" class=\"trouble\" hidden>"))
            #expect(stillDone.contains("<div id=\"finished\" class=\"finished\">"))
        }
    }

    /// Apple's TLS stack refuses a certificate it does not trust by closing
    /// the connection after the server's first flight, with no alert. On a
    /// phone that has not had https work yet, that is a failure the page
    /// explains; once one handshake worked, a dropped connection changes
    /// nothing. Same handlers, same order as a phone's tunnel in the engine.
    @Test func aConnectionThatEndsMidHandshakeIsAnHTTPSFailureUntilOneWorks() async throws {
        let device = "127.0.0.1"
        let access = PhoneAccess()
        access.reset(devices: [device], labels: [:], token: nil, lifetime: nil)
        access.note(.pac, from: device)
        let ca = try TestCA.make()
        let tunnel = try await WatchedTunnel.start(access: access, device: device, tls: try ca.serverContext(for: "secure.test"))
        func page() -> String {
            PhonePage.setup(pacURL: PageTests.pac, platform: .iOS, progress: access.progress(of: device), nonce: "ab").html
        }

        try await HandshakeDropper.run(port: tunnel.port, serverName: "secure.test")
        try await tunnel.waitForCloses(1)
        #expect(access.progress(of: device).tls == .failed)
        #expect(page().contains("<div id=\"tls-failed\" class=\"trouble\">"))

        let trusting = try await TestClient.connect(port: tunnel.port)
        try await trusting.startTLS(trusting: [ca.root], serverName: "secure.test")
        let deadline = ContinuousClock.now + .seconds(5)
        while access.progress(of: device).tls != .ok, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(access.progress(of: device).tls == .ok)
        await trusting.close()
        try await tunnel.waitForCloses(2)

        try await HandshakeDropper.run(port: tunnel.port, serverName: "secure.test")
        try await tunnel.waitForCloses(3)
        #expect(access.progress(of: device).tls == .ok)
        #expect(page().contains("<div id=\"tls-failed\" class=\"trouble\" hidden>"))
        #expect(page().contains("<div id=\"finished\" class=\"finished\">"))
        await tunnel.stop()
    }

    @Test func anotherDevicesHTTPSFailureStaysOffThisDevicesPage() {
        let access = PhoneAccess()
        access.reset(devices: ["192.168.0.20", "192.168.0.21"], labels: [:], token: nil, lifetime: nil)
        access.note(.tlsFailed, from: "192.168.0.21")
        func page(_ device: String) -> String {
            PhonePage.setup(pacURL: PageTests.pac, platform: .iOS, progress: access.progress(of: device), nonce: "ab").html
        }
        #expect(page("192.168.0.20").contains("<div id=\"tls-failed\" class=\"trouble\" hidden>"))
        #expect(page("192.168.0.21").contains("<div id=\"tls-failed\" class=\"trouble\">"))
    }

    @Test func anIPhoneOpeningTheSetupPageOutsideSafariGetsTheAddressToOpenInSafari() async throws {
        let chrome = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/131.0.6778.73 Mobile/15E148 Safari/604.1"
        try await Harness.with([]) { harness in
            _ = try await PhoneTests.open(harness, devices: ["127.0.0.1"], token: nil)
            let port = try await PhoneTests.phonePort(harness)
            let outside = try Self.body(try await Self.get(port, PhoneLink.setupPath, agent: chrome))
            #expect(outside.contains(">http://127.0.0.1:\(port)/setup</code>"))
            let inSafari = try Self.body(try await Self.get(port, PhoneLink.setupPath, agent: Self.iPhoneAgent))
            #expect(!inSafari.contains("/setup</code>"))
            #expect(!outside.contains("CriOS"))
        }
    }

    @Test func onlyAnIOSBrowserOtherThanSafariCountsAsOutsideSafari() {
        let iOS = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko)"
        #expect(PhonePlatform.isOutsideSafari(userAgent: "\(iOS) CriOS/131.0 Mobile/15E148 Safari/604.1"))
        #expect(PhonePlatform.isOutsideSafari(userAgent: "\(iOS) FxiOS/133.0 Mobile/15E148 Safari/605.1.15"))
        // An app's built-in web view sends no Safari token at all.
        #expect(PhonePlatform.isOutsideSafari(userAgent: "\(iOS) Mobile/15E148 SomeApp/1.0"))
        #expect(!PhonePlatform.isOutsideSafari(userAgent: Self.iPhoneAgent))
        #expect(!PhonePlatform.isOutsideSafari(userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"))
        #expect(!PhonePlatform.isOutsideSafari(userAgent: "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36"))
        #expect(!PhonePlatform.isOutsideSafari(userAgent: nil))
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

    static let pixelAgent = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"

    @Test(arguments: [
        (iPhoneAgent, PhoneDeviceLabel(kind: .iPhone, model: nil)),
        ("Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/131.0.6778.73 Mobile/15E148 Safari/604.1",
         PhoneDeviceLabel(kind: .iPhone, model: nil)),
        ("Mozilla/5.0 (iPad; CPU OS 17_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.7 Mobile/15E148 Safari/604.1",
         PhoneDeviceLabel(kind: .iPad, model: nil)),
        // iPadOS Safari by default, or a Mac: no kind is claimed.
        ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
         PhoneDeviceLabel(kind: .other, model: nil)),
        // An iPod's agent says "CPU iPhone OS" too.
        ("Mozilla/5.0 (iPod touch; CPU iPhone OS 15_8 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.6 Mobile/15E148 Safari/604.1",
         PhoneDeviceLabel(kind: .other, model: nil)),
        (pixelAgent, PhoneDeviceLabel(kind: .android, model: "Pixel 8")),
        ("Mozilla/5.0 (Linux; Android 13; SM-S918N) AppleWebKit/537.36 (KHTML, like Gecko) SamsungBrowser/23.0 Chrome/115.0.0.0 Mobile Safari/537.36",
         PhoneDeviceLabel(kind: .android, model: "SM-S918N")),
        // A web view: " Build/..." and "wv" are not part of the model.
        ("Mozilla/5.0 (Linux; Android 13; SM-S918N Build/TP1A.220624.014; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/131.0 Mobile Safari/537.36",
         PhoneDeviceLabel(kind: .android, model: "SM-S918N")),
        ("Mozilla/5.0 (Linux; U; Android 4.0.3; ko-kr; LG-L160L Build/IML74K) AppleWebKit/534.30 (KHTML, like Gecko) Version/4.0 Mobile Safari/534.30",
         PhoneDeviceLabel(kind: .android, model: "LG-L160L")),
        // The reduced agent Chrome sends without client hints.
        ("Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36",
         PhoneDeviceLabel(kind: .android, model: nil)),
        ("Mozilla/5.0 (Android 14; Mobile; rv:133.0) Gecko/133.0 Firefox/133.0", PhoneDeviceLabel(kind: .android, model: nil)),
        ("Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36",
         PhoneDeviceLabel(kind: .android, model: nil)),
        ("Mozilla/5.0 (Linux; Android 14; <script>alert(1)</script>) AppleWebKit/537.36", PhoneDeviceLabel(kind: .android, model: nil)),
        ("Mozilla/5.0 (Linux; Android 14; Pixel 8\u{1B}[2J) AppleWebKit/537.36", PhoneDeviceLabel(kind: .android, model: nil)),
        ("Mozilla/5.0 (Linux; Android 14; \(String(repeating: "A", count: PhoneDeviceLabel.modelLimit + 1))) AppleWebKit/537.36",
         PhoneDeviceLabel(kind: .android, model: nil)),
        ("Android", PhoneDeviceLabel(kind: .android, model: nil)),
        ("curl/8.7.1", PhoneDeviceLabel(kind: .other, model: nil)),
    ] as [(String, PhoneDeviceLabel)])
    func aSetupPagesAgentGivesItsKindAndModel(agent: String, label: PhoneDeviceLabel) {
        #expect(PhoneDeviceLabel(userAgent: agent) == label)
    }

    @Test func noAgentIsOther() {
        #expect(PhoneDeviceLabel(userAgent: nil) == PhoneDeviceLabel(kind: .other, model: nil))
    }

    /// The kind follows `PhonePlatform`: the steps a page opens and the
    /// kind the panel shows never disagree.
    @Test func theKindAgreesWithThePlatform() {
        let agents = [Self.iPhoneAgent, Self.pixelAgent, "curl/8.7.1", "Mozilla/5.0 (iPad; CPU OS 17_7 like Mac OS X) Mobile/15E148 Safari/604.1",
                      "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Safari/605.1.15", "Mozilla/5.0 (Android 14; Mobile; rv:133.0) Firefox/133.0"]
        for agent in agents {
            let kind = PhoneDeviceLabel(userAgent: agent).kind
            switch PhonePlatform(userAgent: agent) {
            case .android: #expect(kind == .android, "\(agent)")
            case .iOS: #expect(kind != .android, "\(agent)")
            case .other: #expect(kind == .other, "\(agent)")
            }
        }
    }

    /// Opening the setup page is what labels a device. The label lives as
    /// long as its progress: gone on disconnect and on close. The agent
    /// itself never reaches the admin answer.
    @Test func theSetupPageLabelsTheDeviceWhileItIsLetIn() async throws {
        try await Harness.with([]) { harness in
            _ = try await PhoneTests.open(harness, devices: ["127.0.0.1"], token: nil)
            let port = try await PhoneTests.phonePort(harness)
            #expect(try await PhoneTests.state(harness).labels == [:])
            _ = try await Self.get(port, PhoneLink.setupStatusPath)
            #expect(try await PhoneTests.state(harness).labels == [:])

            _ = try await Self.get(port, PhoneLink.setupPath, agent: Self.pixelAgent)
            #expect(try await PhoneTests.state(harness).labels == ["127.0.0.1": PhoneDeviceLabel(kind: .android, model: "Pixel 8")])
            let answer = try await PhoneTests.admin(harness, "GET", harness.engine.identity.phonePath)
            for leak in ["Chrome", "AppleWebKit", "Android 14", "Mozilla"] {
                #expect(!answer.contains(leak), "\(leak)")
            }

            // The last visit wins.
            _ = try await Self.get(port, PhoneLink.setupPath, agent: Self.iPhoneAgent)
            #expect(try await PhoneTests.state(harness).labels == ["127.0.0.1": PhoneDeviceLabel(kind: .iPhone, model: nil)])

            _ = try await PhoneTests.admin(harness, "POST", harness.engine.identity.phoneRevokePath, body: #"{"device":"127.0.0.1"}"#)
            #expect(try await PhoneTests.state(harness).labels == [:])

            _ = try await PhoneTests.open(harness, devices: ["127.0.0.1"], token: nil)
            _ = try await Self.get(port, PhoneLink.setupPath, agent: Self.pixelAgent)
            _ = try await PhoneTests.admin(harness, "DELETE", harness.engine.identity.phonePath)
            #expect(try await PhoneTests.state(harness).labels == [:])
        }
    }

    @Test func aDeviceNotLetInLeavesNoLabel() async throws {
        try await Harness.with([]) { harness in
            _ = try await PhoneTests.open(harness)
            let port = try await PhoneTests.phonePort(harness)
            _ = try await Self.get(port, PhoneLink.setupPath, agent: Self.pixelAgent)
            #expect(try await PhoneTests.state(harness).labels == [:])
        }
    }

    /// How a label moves to a new engine: the open request carries it, for
    /// devices on its list only.
    @Test func anOpenRequestsLabelsAreKeptForItsDevicesOnly() async throws {
        try await Harness.with([]) { harness in
            let pixel = PhoneDeviceLabel(kind: .android, model: "Pixel 8")
            let request = PhoneOpenRequest(address: "127.0.0.1", port: 0, devices: ["127.0.0.1"],
                                           labels: ["127.0.0.1": pixel, "192.168.0.99": PhoneDeviceLabel(kind: .iPad, model: nil)])
            _ = try await PhoneTests.admin(harness, "PUT", harness.engine.identity.phonePath,
                                           body: String(decoding: try JSONEncoder().encode(request), as: UTF8.self))
            #expect(try await PhoneTests.state(harness).labels == ["127.0.0.1": pixel])
        }
    }

    @Test func aLabelTheEngineSawWinsOverAnOpenRequests() {
        let access = PhoneAccess()
        access.reset(devices: ["192.168.0.20"], labels: [:], token: nil, lifetime: nil)
        let seen = PhoneDeviceLabel(kind: .iPhone, model: nil)
        access.label(seen, for: "192.168.0.20")
        access.reset(devices: ["192.168.0.20"], labels: ["192.168.0.20": PhoneDeviceLabel(kind: .android, model: nil)], token: nil, lifetime: nil)
        #expect(access.labels == ["192.168.0.20": seen])
        access.reset(devices: [], labels: [:], token: nil, lifetime: nil)
        #expect(access.labels == [:])
    }
}

/// A loopback listener whose connections carry what a phone's TLS tunnel
/// does in the engine, TLS first and then `PhoneTLSWatcher`, with a last
/// handler that counts closes: a close counted has passed the watcher.
final class WatchedTunnel: Sendable {
    let port: Int
    private let server: Channel
    private let closes: CloseCount

    private init(port: Int, server: Channel, closes: CloseCount) {
        self.port = port
        self.server = server
        self.closes = closes
    }

    static func start(access: PhoneAccess, device: String, tls: NIOSSLContext) async throws -> WatchedTunnel {
        let closes = CloseCount()
        let server = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                do {
                    let operations = channel.pipeline.syncOperations
                    try operations.addHandler(NIOSSLServerHandler(context: tls))
                    try operations.addHandler(PhoneTLSWatcher(access: access, device: device))
                    try operations.addHandler(closes)
                    return channel.eventLoop.makeSucceededVoidFuture()
                } catch {
                    return channel.eventLoop.makeFailedFuture(error)
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
        return WatchedTunnel(port: try #require(server.localAddress?.port), server: server, closes: closes)
    }

    func waitForCloses(_ count: Int, timeout: Duration = .seconds(5)) async throws {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if closes.count >= count { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw TestFailure.timedOut("\(count) closes, saw \(closes.count)")
    }

    func stop() async {
        try? await server.close()
    }
}

/// A TLS client that starts a handshake and closes the TCP connection as
/// soon as the server's first flight arrives, without sending an alert.
enum HandshakeDropper {
    static func run(port: Int, serverName: String) async throws {
        let context = try NIOSSLContext(configuration: .makeClientConfiguration())
        let channel = try await ClientBootstrap(group: group)
            .channelInitializer { channel in
                do {
                    let operations = channel.pipeline.syncOperations
                    // First in the pipeline: it sees the server's bytes before
                    // TLS does, and its close never passes through TLS.
                    try operations.addHandler(CloseOnFirstRead())
                    try operations.addHandler(try NIOSSLClientHandler(context: context, serverHostname: serverName))
                    return channel.eventLoop.makeSucceededVoidFuture()
                } catch {
                    return channel.eventLoop.makeFailedFuture(error)
                }
            }
            .connect(host: "127.0.0.1", port: port).get()
        try await channel.closeFuture.get()
    }

    private final class CloseOnFirstRead: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            context.close(promise: nil)
        }

        func errorCaught(context: ChannelHandlerContext, error: Error) {
            context.close(promise: nil)
        }
    }
}

final class CloseCount: ChannelInboundHandler, Sendable {
    typealias InboundIn = ByteBuffer
    private let closed = Mutex(0)
    var count: Int { closed.withLock { $0 } }

    func channelInactive(context: ChannelHandlerContext) {
        closed.withLock { $0 += 1 }
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        context.close(promise: nil)
    }
}
