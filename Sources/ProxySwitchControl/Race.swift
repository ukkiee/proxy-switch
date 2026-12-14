import Synchronization

/// The value of whichever closure finishes first. The other keeps running
/// unless it honors cancellation: a task group would wait for it, and a
/// process that never ends would hang the caller.
func firstOf<T: Sendable>(_ first: @escaping @Sendable () async -> T, _ second: @escaping @Sendable () async -> T) async -> T {
    let box = RaceBox<T>()
    let one = Task { box.finish(await first()) }
    let two = Task { box.finish(await second()) }
    let value = await box.value()
    one.cancel()
    two.cancel()
    return value
}

private final class RaceBox<T: Sendable>: Sendable {
    private struct State {
        var result: T?
        var waiter: CheckedContinuation<T, Never>?
    }

    private let state = Mutex(State())

    func finish(_ value: T) {
        let waiter: CheckedContinuation<T, Never>? = state.withLock { state in
            guard state.result == nil else { return nil }
            state.result = value
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(returning: value)
    }

    func value() async -> T {
        await withCheckedContinuation { continuation in
            let ready: T? = state.withLock { state in
                if let result = state.result { return result }
                state.waiter = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }
}
