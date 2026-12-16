import Darwin
import Foundation
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication

/// The real ProcessCommandRunner on real programs. Each body runs against a
/// time limit, so a runner that waits forever fails here instead of hanging
/// the test run.
@Suite(.spawnsProcesses) struct CommandRunnerTests {
    static let limit = Duration.seconds(60)

    /// nil when `body` did not finish within `limit`.
    func within<T: Sendable>(_ limit: Duration = Self.limit, _ body: @escaping @Sendable () async -> T) async -> T? {
        await firstOf({ await body() }, {
            try? await Task.sleep(for: limit)
            return nil
        })
    }

    @Test func shortCommandsAllEndAtOnceAndInTurn() async {
        let runner = ProcessCommandRunner()
        let ended = await within {
            var codes: [Int32?] = []
            await withTaskGroup(of: Int32?.self) { group in
                for _ in 0..<64 { group.addTask { try? await runner.run("/usr/bin/true", [], deadline: .seconds(10)).exitCode } }
                for await code in group { codes.append(code) }
            }
            for _ in 0..<64 { codes.append(try? await runner.run("/usr/bin/true", [], deadline: .seconds(10)).exitCode) }
            return codes
        }
        #expect(ended == Array(repeating: 0, count: 128))
    }

    @Test func exitCodeAndOutputComeBack() async throws {
        let output = try #require(await within { try? await ProcessCommandRunner().run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"], deadline: .seconds(10)) } ?? nil)
        #expect(output == CommandOutput(exitCode: 3, stdout: "out\n", stderr: "err\n"))
    }

    @Test func outputPastThePipeBufferDoesNotBlock() async throws {
        let script = "head -c 1048576 /dev/zero | tr '\\0' a; head -c 300000 /dev/zero | tr '\\0' b >&2"
        let output = try #require(await within { try? await ProcessCommandRunner().run("/bin/sh", ["-c", script], deadline: .seconds(20)) } ?? nil)
        #expect(output.exitCode == 0)
        #expect(output.stdout.utf8.count == 1_048_576 && output.stdout.allSatisfy { $0 == "a" })
        #expect(output.stderr.utf8.count == 300_000 && output.stderr.allSatisfy { $0 == "b" })
    }

    @Test(arguments: [false, true])
    func hungCommandIsStoppedAtTheDeadline(ignoresTerm: Bool) async throws {
        let folder = shortTemporaryFolder()
        let pidFile = folder + "/pid"
        let trap = ignoresTerm ? "trap '' TERM; " : ""
        let arguments = ["-c", trap + "echo $$ > '\(pidFile)'; exec /bin/sleep 600"]
        let deadline = Duration.milliseconds(500)
        let started = ContinuousClock.now
        let outcome = await within { () -> Result<CommandOutput, CommandFailure> in
            do throws(CommandFailure) { return .success(try await ProcessCommandRunner().run("/bin/sh", arguments, deadline: deadline)) } catch { return .failure(error) }
        }
        let took = ContinuousClock.now - started
        #expect(outcome == .failure(.timedOut(executable: "/bin/sh", arguments: arguments, deadline: deadline)))
        #expect(took < deadline + ProcessCommandRunner.stopGrace * 2 + .seconds(2))
        // Not before the deadline; a program that ignores TERM gets the grace before KILL.
        #expect(took >= deadline + (ignoresTerm ? ProcessCommandRunner.stopGrace : .zero))
        let pid = try #require(Int32(String(decoding: try Data(contentsOf: URL(fileURLWithPath: pidFile)), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(pid, 0) == -1 && errno == ESRCH, "the program still runs as \(pid)")
        unlink(pidFile)
        rmdir(folder)
    }

    @Test func aCommandEndingShortlyBeforeItsDeadlineSucceeds() async throws {
        let output = try #require(await within { try? await ProcessCommandRunner().run("/bin/sh", ["-c", "sleep 0.6; echo done"], deadline: .milliseconds(1500)) } ?? nil)
        #expect(output == CommandOutput(exitCode: 0, stdout: "done\n", stderr: ""))
    }

    /// Each finished command lets go of its two pipes at once, not at its
    /// deadline. Counted over many calls so other tests' descriptors do not
    /// decide the outcome: kept pipes would add two per call.
    @Test func finishedCommandsLetGoOfTheirPipesBeforeTheDeadline() async {
        func openDescriptors() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0 }
        let calls = 128
        let before = openDescriptors()
        let codes = await within {
            var codes: [Int32?] = []
            for _ in 0..<calls { codes.append(try? await ProcessCommandRunner().run("/usr/bin/true", [], deadline: .seconds(120)).exitCode) }
            return codes
        }
        #expect(codes == Array(repeating: 0, count: calls))
        try? await Task.sleep(for: .milliseconds(200))
        let grown = openDescriptors() - before
        #expect(grown < calls, "\(grown) more descriptors open after \(calls) finished calls")
    }

    @Test func missingProgramIsALaunchFailure() async {
        let outcome = await within { () -> CommandFailure? in
            do throws(CommandFailure) { _ = try await ProcessCommandRunner().run("/nonexistent/tool", [], deadline: .seconds(5)); return nil } catch { return error }
        }
        guard case .launchFailed? = outcome ?? nil else { Issue.record("not a launch failure: \(String(describing: outcome))"); return }
    }

    /// The engine's owner-gone restore runs inside a main-queue handler and
    /// blocks the main queue until networksetup is done.
    @Test func endsWhileTheMainQueueIsBlocked() async {
        let code = await within(.seconds(20)) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Int32, Never>) in
                DispatchQueue.main.async {
                    continuation.resume(returning: blockingAwait {
                        (try? await ProcessCommandRunner().run("/usr/bin/true", [], deadline: .seconds(10)).exitCode) ?? -1
                    })
                }
            }
        }
        #expect(code == 0)
    }

    /// The engine's owner-gone restore and the socket's connections wait from
    /// a plain thread that holds no run loop of its own.
    @Test func endsWhenCalledFromABlockedPlainThread() async {
        let codes = await within {
            await withCheckedContinuation { (continuation: CheckedContinuation<[Int32], Never>) in
                Thread.detachNewThread {
                    let codes = (0..<16).map { _ in
                        blockingAwait { (try? await ProcessCommandRunner().run("/usr/bin/true", [], deadline: .seconds(10)).exitCode) ?? -1 }
                    }
                    continuation.resume(returning: codes)
                }
            }
        }
        #expect(codes == Array(repeating: 0, count: 16))
    }
}
