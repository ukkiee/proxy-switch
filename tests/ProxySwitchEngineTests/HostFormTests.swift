import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchEngine

/// Finding 12: a host the PAC file lists in its xn-- form is let in by
/// CONNECT and by a plain proxy request alike.
@Suite struct EngineHostFormTests {
    @Test func aCONNECTAndTheReachCheckForAnXNHostGetThrough() async throws {
        let regex = Rule(id: "r", match: .regex("https?://.*", hosts: ["xn--bcher-kva.test"], stripPrefix: nil), target: .local(port: 1))
        try await Harness.with([regex]) { harness in
            #expect(connectAuthority("xn--bcher-kva.test:443")?.host == "xn--bcher-kva.test")
            let tunnel = try await harness.client()
            try await tunnel.send("CONNECT xn--bcher-kva.test:443 HTTP/1.1\r\nHost: xn--bcher-kva.test:443\r\n\r\n")
            let answer = try await tunnel.waitFor("\r\n\r\n")
            #expect(answer.hasPrefix("HTTP/1.1 200"))
            await tunnel.close()
            let reach = try await harness.client()
            try await reach.send("GET http://xn--bcher-kva.test\(harness.engine.identity.verifyPath) HTTP/1.1\r\nHost: xn--bcher-kva.test\r\n\r\n")
            try await reach.waitFor(harness.engine.identity.engineID)
            #expect(reach.text.hasPrefix("HTTP/1.1 200"))
            await reach.close()
        }
    }
}
