import Foundation
import ProxySwitchCore

extension Controller {
    // MARK: Auto-off timer

    /// What turning on from off starts the timer with. While on it also
    /// replaces the running timer, counted from now. Does not wait for a
    /// change in progress: one that is turning on reads the new value when it
    /// gets there.
    public func setAutoOffDefault(_ setting: AutoOffSetting) {
        autoOffDefault = setting
        if power == .on || power == .turningOn { armAutoOff(setting) }
        publish()
    }

    /// Drops the current timer and starts `setting`'s, if any. One task
    /// sleeps until the deadline; nothing polls.
    func armAutoOff(_ setting: AutoOffSetting) {
        autoOff?.task.cancel()
        autoOff = nil
        guard case .after(let length) = setting else { return }
        autoOffCount += 1
        let id = autoOffCount
        let clock = env.clock
        let deadline = clock.now() + length.duration
        let task = Task { [weak self] in
            // Cancelled when the timer is replaced or dropped.
            guard (try? await clock.sleep(for: length.duration)) != nil else { return }
            await self?.autoOffDue(id)
        }
        autoOff = AutoOffTimer(id: id, length: length, deadline: deadline, task: task)
    }

    /// Takes its turn like any change, so it never cuts into one. By then the
    /// timer may be gone (turned off meanwhile) or another one (turned off and
    /// on again): only the same timer turns routing off.
    private func autoOffDue(_ id: Int) async {
        _ = await change { () async -> Result<Void, ControlError> in
            guard autoOff?.id == id else { return .success(()) }
            await turnOffByTimer()
            return .success(())
        }
    }

    /// The timer's deadline has passed without its task having run, as after sleep.
    var autoOffOverdue: Bool {
        guard let autoOff else { return false }
        return env.clock.now() >= autoOff.deadline
    }

    func turnOffByTimer() async {
        _ = await turnOffNow()
        // A restore that left services behind is the problem state, which speaks for itself.
        if power == .off { turnedOffByTimer = true }
    }
}
