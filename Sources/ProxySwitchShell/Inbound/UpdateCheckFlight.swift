import Foundation
import ProxySwitchApplication

/// The one release check in flight. A start, a panel opening and the
/// settings button share it, so they never send two requests between them;
/// a press while a scheduled check runs takes that check's answer as its own.
@MainActor
final class UpdateCheckFlight {
    private let checker: UpdateChecker
    private let record: UpdateCheckDefaults
    private let now: () -> Date
    private var task: Task<Void, Never>?
    /// The button was pressed since the check in flight began, or for it.
    private var asked = false
    /// After each check's record is saved. The answer is there when the
    /// button waits on it, nil for a scheduled check nobody asked about.
    var finished: ((UpdateCheckAnswer?) -> Void)?

    init(checker: UpdateChecker, record: UpdateCheckDefaults, now: @escaping () -> Date = Date.init) {
        self.checker = checker
        self.record = record
        self.now = now
    }

    var isRunning: Bool { task != nil }

    func check(_ trigger: UpdateCheckTrigger) {
        if trigger == .asked { asked = true }
        guard task == nil else { return }
        let start = record.load()
        guard UpdateSchedule.allows(trigger, start, now: now()) else {
            if trigger == .asked { finish(.notDue) }
            return
        }
        let checker = checker
        let now = now
        task = Task { [weak self] in
            let run = await checker.run(start, now: now(), trigger: trigger)
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            self.finish(run)
        }
    }

    func cancel() {
        task?.cancel()
    }

    private func finish(_ run: UpdateCheckRun) {
        let trigger: UpdateCheckTrigger = asked ? .asked : .scheduled
        asked = false
        // Read again: a version may have been skipped meanwhile.
        if case .ran(let outcome) = run { record.save(record.load().after(outcome, at: now(), trigger: trigger)) }
        finished?(trigger == .asked ? UpdateCheckAnswer(run) : nil)
    }
}
