import Foundation

/// Runs `action` once per burst: the first signal starts a wait of `settle`,
/// signals during the wait join it, and one after the action starts a new wait.
actor ChangeCoalescer {
    private let settle: Duration
    private let clock: any ControlClock
    private let action: @Sendable () async -> Void
    private var waiting = false

    init(settle: Duration, clock: any ControlClock, action: @escaping @Sendable () async -> Void) {
        self.settle = settle
        self.clock = clock
        self.action = action
    }

    func signal() {
        guard !waiting else { return }
        waiting = true
        let clock = clock
        let settle = settle
        Task {
            try? await clock.sleep(for: settle)
            await self.fire()
        }
    }

    private func fire() async {
        waiting = false
        await action()
    }
}
