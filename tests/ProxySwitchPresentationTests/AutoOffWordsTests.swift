import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import Testing

/// The panel's timer line counts whole minutes, rounded up, and words them
/// in either language.
@Suite struct AutoOffWordsTests {
    let end = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func minutesLeftRoundUpAndNeverReachZero() {
        #expect(AutoOffClock.minutesLeft(until: end, now: end.addingTimeInterval(-72 * 60)) == 72)
        #expect(AutoOffClock.minutesLeft(until: end, now: end.addingTimeInterval(-(71 * 60 + 1))) == 72)
        #expect(AutoOffClock.minutesLeft(until: end, now: end.addingTimeInterval(-20)) == 1)
        #expect(AutoOffClock.minutesLeft(until: end, now: end) == 1)
        #expect(AutoOffClock.minutesLeft(until: end, now: end.addingTimeInterval(30)) == 1)
    }

    @Test func remainingTimeIsWordedInBothLanguages() {
        let words = { (minutes: Int) in
            (Language.$current.withValue(.korean) { Copy.autoOffRemaining(minutes: minutes, at: "T") },
             Language.$current.withValue(.english) { Copy.autoOffRemaining(minutes: minutes, at: "T") })
        }
        #expect(words(72) == ("1시간 12분 뒤 꺼져요 · T", "Turns off in 1 hr 12 min · T"))
        #expect(words(60) == ("1시간 뒤 꺼져요 · T", "Turns off in 1 hr · T"))
        #expect(words(30) == ("30분 뒤 꺼져요 · T", "Turns off in 30 min · T"))
        #expect(words(1) == ("1분 뒤 꺼져요 · T", "Turns off in 1 min · T"))
    }

    @Test func choicesAreWordedInBothLanguages() {
        let korean = Language.$current.withValue(.korean) { AutoOffSetting.choices.map(Copy.autoOffChoice) }
        let english = Language.$current.withValue(.english) { AutoOffSetting.choices.map(Copy.autoOffChoice) }
        #expect(korean == ["끄지 않음", "30분 뒤", "1시간 뒤", "2시간 뒤", "4시간 뒤", "8시간 뒤"])
        #expect(english == ["Never", "After 30 minutes", "After 1 hour", "After 2 hours", "After 4 hours", "After 8 hours"])
        #expect(Language.$current.withValue(.english) { Copy.autoOffDone(at: "T") } == "Turned off automatically at T")
        #expect(Language.$current.withValue(.korean) { Copy.autoOffDone(at: "T") } == "T에 자동으로 꺼졌어요")
    }
}
