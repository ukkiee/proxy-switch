import Testing

/// Keeps tests that read other processes' descriptors through libproc apart
/// from tests that spawn processes, in this test process.
///
/// While a spawned child is between fork and exec it still holds the parent's
/// close-on-exec sockets. If a libproc scan reads that child's socket
/// descriptors (PROC_PIDFDSOCKETINFO) at that moment, a read on the same
/// socket in the parent can end in EBADF although the descriptor stays open,
/// so an unrelated socket test loses its answer. Tests of one kind still run
/// side by side; only the two kinds wait for each other.
///
/// Mark every suite or test that spawns a process (Process,
/// ProcessCommandRunner, FoundationProcessLauncher, a built binary) with
/// `.spawnsProcesses`, and every one that scans the process table with
/// `.scansProcessTable`.
struct ProcessTableUse: SuiteTrait, TestTrait, TestScoping {
    enum Kind: Sendable { case spawn, scan }
    let kind: Kind

    /// Each test case takes the gate on its own, so a long suite of one kind
    /// does not hold the other kind off for its whole run.
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        await ProcessTableGate.shared.enter(kind)
        do {
            try await function()
        } catch {
            await ProcessTableGate.shared.leave()
            throw error
        }
        await ProcessTableGate.shared.leave()
    }
}

extension Trait where Self == ProcessTableUse {
    static var spawnsProcesses: Self { ProcessTableUse(kind: .spawn) }
    static var scansProcessTable: Self { ProcessTableUse(kind: .scan) }
}

/// Holders of one kind share the gate; the other kind waits without holding
/// a thread. A waiter queues behind a different kind already waiting, so a
/// steady stream of one kind cannot starve the other.
actor ProcessTableGate {
    static let shared = ProcessTableGate()

    private var holding: ProcessTableUse.Kind?
    private var holders = 0
    private var waiting: [(kind: ProcessTableUse.Kind, resume: CheckedContinuation<Void, Never>)] = []

    func enter(_ kind: ProcessTableUse.Kind) async {
        if waiting.isEmpty && (holders == 0 || holding == kind) {
            holding = kind
            holders += 1
            return
        }
        await withCheckedContinuation { waiting.append((kind, $0)) }
    }

    func leave() {
        holders -= 1
        guard holders == 0, let next = waiting.first?.kind else {
            if holders == 0 { holding = nil }
            return
        }
        holding = next
        let admitted = waiting.filter { $0.kind == next }
        waiting.removeAll { $0.kind == next }
        holders = admitted.count
        for waiter in admitted { waiter.resume.resume() }
    }
}
