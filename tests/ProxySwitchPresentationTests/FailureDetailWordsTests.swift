import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

@Suite struct FailureDetailWordsTests {
    @Test func aTimedOutWriteNamesWhatItLeftBehind() {
        let left = RestoreSummary(outcome: .incomplete, restored: ["Wi-Fi"], remaining: ["Ethernet"], services: [:], error: nil)
        let error = ControlError(.systemProxyTimedOut, "x", detail: .object(["restore": left.json]))
        // The words checked are the Korean ones.
        let words = Language.$current.withValue(.korean) { Copy.failure(error) }
        #expect(!words.contains("되돌렸어요"))
        #expect(words.contains("Ethernet"))
        #expect(words.contains("pxs restore"))
        let back = RestoreSummary(outcome: .complete, restored: ["Wi-Fi"], remaining: [], services: [:], error: nil)
        #expect(Copy.failure(ControlError(.systemProxyTimedOut, "x", detail: .object(["restore": back.json]))) == Copy.failure(.systemProxyTimedOut))
    }
}
