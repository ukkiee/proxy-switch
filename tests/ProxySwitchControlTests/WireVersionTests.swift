import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication

/// Finding 6: both sides name the protocol version, and a different one is
/// refused before anything runs.
@Suite struct WireVersionTests {
    @Test func aRequestOfTheEarlierVersionIsRefused() {
        let line = Data(#"{"version":1,"command":"import","arguments":{"contents":"{}","replace":true}}"#.utf8)
        guard case .failure(let error) = ControlRequest.parse(line) else { Issue.record("accepted version 1"); return }
        #expect(error.kind == .protocolError)
        #expect(ControlRequest(command: "status").version == 2)
    }

    @Test func anAnswerWithoutTheCurrentVersionDoesNotRead() {
        #expect(ControlResponse.parse(Data(#"{"ok":true,"result":{"applied":true}}"#.utf8)) == nil)
        #expect(ControlResponse.parse(Data(#"{"ok":true,"version":1,"result":{}}"#.utf8)) == nil)
        let current = ControlResponse.success(.object(["applied": .bool(false)]))
        #expect(ControlResponse.parse(Data(current.json.line().utf8)) == current)
    }
}
