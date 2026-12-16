import Darwin
import Foundation
import Testing
@testable import ProxySwitchShell

/// The update's waiter must outlive the app and must not hold its files.
@Suite struct DetachedLauncherTests {
    // The app holds owner.lock with flock; a waiter that inherited that
    // descriptor would keep the lock after the app quits, and the relaunched
    // app would give up waiting for it.
    @Test func theChildHoldsNoInheritedLockAndRunsInItsOwnSession() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("DetachedLauncherTests-\(UUID().uuidString).lock").path
        defer { unlink(path) }
        let held = open(path, O_RDWR | O_CREAT, 0o600)
        try #require(held >= 0)
        try #require(flock(held, LOCK_EX) == 0)

        let child = try DetachedLauncher.launch("/bin/sleep", ["2"])
        defer { kill(child, SIGKILL); var status: Int32 = 0; waitpid(child, &status, 0) }
        #expect(getsid(child) == child)
        close(held)

        let again = open(path, O_RDWR)
        defer { close(again) }
        #expect(flock(again, LOCK_EX | LOCK_NB) == 0)
    }
}
