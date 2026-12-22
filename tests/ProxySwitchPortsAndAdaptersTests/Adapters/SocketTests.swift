import Darwin
import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication
@testable import ProxySwitchCLI

/// The folders the tests made under the temporary directory. Nothing that asks
/// for one says when it is done with it, so they are removed as the test
/// process exits.
final class TemporaryFolders: @unchecked Sendable {
    static let shared = TemporaryFolders()
    private let lock = NSLock()
    private var paths: [String] = []

    private init() {
        atexit { TemporaryFolders.shared.removeAll() }
    }

    func add(_ path: String) {
        lock.withLock { paths.append(path) }
    }

    private func removeAll() {
        let made = lock.withLock { () -> [String] in defer { paths = [] }; return paths }
        for path in made { try? FileManager.default.removeItem(atPath: path) }
    }
}

/// A fresh short folder, removed when the tests end: a socket path must fit in 104 bytes.
func shortTemporaryFolder(prefix: String = "pxs-") -> String {
    let base = FileManager.default.temporaryDirectory.path
    let root = base.utf8.count < 60 ? base : "/tmp"
    let path = root + "/" + prefix + UUID().uuidString.prefix(8)
    mkdir(path, 0o700)
    TemporaryFolders.shared.add(path)
    return path
}

@Suite struct SocketTests {
    /// The client blocks its thread until the answer comes, so it gets one of its own.
    func send(_ request: ControlRequest, to paths: ControlPaths) async throws(ControlClient.Failure) -> ControlResponse {
        let result: Result<ControlResponse, ControlClient.Failure> = await onOwnThread {
            do throws(ControlClient.Failure) { return .success(try ControlClient(socketPath: paths.socket).send(request)) } catch { return .failure(error) }
        }
        return try result.get()
    }

    @Test func roundTripAndPermissions() async throws {
        let paths = ControlPaths(directory: shortTemporaryFolder() + "/cfg")
        let server = try ControlSocketServer.start(paths: paths) { request in
            .success(.object(["echo": .string(request.command), "arguments": .object(request.arguments)]))
        }
        defer { server.stop() }
        let response = try await send(ControlRequest(command: "status", arguments: ["x": .int(1)]), to: paths)
        #expect(response == .success(.object(["echo": .string("status"), "arguments": .object(["x": .int(1)])])))

        var info = stat()
        #expect(stat(paths.socket, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
        #expect(stat(paths.directory, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o700)
    }

    @Test func secondOwnerIsRefusedAndAStaleSocketIsReplaced() async throws {
        let paths = ControlPaths(directory: shortTemporaryFolder())
        let first = try ControlSocketServer.start(paths: paths) { _ in .success(.string("first")) }
        #expect(throws: SocketError.ownerAlreadyRunning) {
            _ = try ControlSocketServer.start(paths: paths) { _ in .success(.string("second")) }
        }
        #expect(try await send(ControlRequest(command: "status"), to: paths) == .success(.string("first")))
        first.stop()
        #expect(!ControlClient(socketPath: paths.socket).ownerIsListening())

        // A socket file nobody listens on, as a crashed owner leaves it.
        let stale = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in paths.socket.utf8.enumerated() { buffer[index] = byte }
        }
        _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(stale, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        close(stale)
        #expect(access(paths.socket, F_OK) == 0)
        await #expect(throws: ControlClient.Failure.noOwner) { _ = try await send(ControlRequest(command: "status"), to: paths) }

        // A process another test is spawning at this instant still shares the
        // first owner's lock file until its exec closes it, so the lock is
        // asked for with a short wait rather than once.
        let second = try ControlSocketServer.start(paths: paths, lockWait: .seconds(2)) { _ in .success(.string("second")) }
        defer { second.stop() }
        #expect(try await send(ControlRequest(command: "status"), to: paths) == .success(.string("second")))
    }

    @Test func badRequestsAreRefused() throws {
        let paths = ControlPaths(directory: shortTemporaryFolder())
        let server = try ControlSocketServer.start(paths: paths) { _ in .success(.null) }
        defer { server.stop() }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in paths.socket.utf8.enumerated() { buffer[index] = byte }
        }
        let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        #expect(connected == 0)
        let lines = ["not json", #"{"version":1,"command":"status"}"#, #"{"version":2,"command":"status","extra":1}"#]
        let payload = Array((lines.joined(separator: "\n") + "\n").utf8)
        _ = payload.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while received.filter({ $0 == 0x0A }).count < 3 {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            guard count > 0 else { break }
            received.append(contentsOf: buffer[0..<count])
        }
        let answers = received.split(separator: 0x0A).map { ControlResponse.parse(Data($0)) }
        #expect(answers.count == 3)
        for answer in answers {
            guard case .failure(let error)? = answer else { Issue.record("accepted"); continue }
            #expect(error.kind == .protocolError)
        }
    }

    @Test func requestsFromSeveralClientsRunOneAtATime() async throws {
        let paths = ControlPaths(directory: shortTemporaryFolder())
        let inside = Shared(0)
        let overlap = Shared(false)
        let server = try ControlSocketServer.start(paths: paths) { _ in
            if inside.with({ $0 += 1; return $0 }) > 1 { overlap.with { $0 = true } }
            try? await Task.sleep(for: .milliseconds(20))
            inside.with { $0 -= 1 }
            return .success(.null)
        }
        defer { server.stop() }
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    _ = try? await send(ControlRequest(command: "status"), to: paths)
                }
            }
        }
        #expect(!overlap.get)
    }

    /// Close to the longest answer the socket carries: one that does not
    /// arrive reads as a failure, after the rules were replaced.
    @Test func anImportOfManyShadowedRulesIsAnswered() async throws {
        let address = "api.example.com/graphql"
        func named(_ count: Int, _ stem: String) -> [Rule] {
            (0..<count).map { index in
                var rule = localRule("\(stem)\(index)", address)
                rule.graphQLOperations = Set((0..<32).map { "Op\(index)_\($0)".padding(toLength: 128, withPad: "x", startingAt: 0) })
                return rule
            }
        }
        let rig = Rig(rules: named(430, "old"))
        _ = await rig.controller.start()
        let service = ControlService(controller: rig.controller)
        let paths = ControlPaths(directory: shortTemporaryFolder())
        let server = try ControlSocketServer.start(paths: paths) { await service.handle($0) }
        defer { server.stop() }
        let file = String(decoding: ConfigFile(rules: [localRule("rest", address, port: 4000)] + named(420, "new")).encoded(), as: UTF8.self)
        let request = ControlRequest(command: "import", arguments: ["contents": .string(file), "replace": .bool(true), "apply": .bool(true)])
        guard case .success(let answer) = try await send(request, to: paths) else { Issue.record("refused"); return }
        let shadowed = try #require(answer["shadowed"]?.array)
        #expect(shadowed.count == 1 && shadowed.first?["rules"]?.array?.count == 420)
        #expect(shadowed.first?["by"]?["position"] == .int(1))
        #expect(try ConfigFile.parse(try rig.fs.read(rig.paths.settings)).rules.count == 421)
    }

    /// An answer that is as long as may be without it goes as it is, and pxs says what is missing.
    @Test func whatIsShadowedNeverMakesAnImportsAnswerTooLong() throws {
        var user = localRule("user", "api.example.com/graphql")
        user.graphQLOperations = ["GetUser"]
        let shadowed = RuleBook.shadowed(in: [localRule("rest", "api.example.com/graphql"), user])
        let answer: [String: JSONValue] = ["applied": .bool(true)]
        func length(_ value: JSONValue) -> Int { ControlResponse.success(value).json.line().utf8.count }
        let whole = ControlService.importJSON(answer, shadowed: shadowed)
        #expect(whole["shadowed"]?.array?.count == 1)
        #expect(ControlService.importJSON(answer, shadowed: shadowed, limit: length(whole)) == whole)
        let short = ControlService.importJSON(answer, shadowed: shadowed, limit: length(whole) - 1)
        #expect(short == .object(answer))
        #expect(PXSCLI.importText(short).contains("shadowed: not known"))
        #expect(!PXSCLI.importText(ControlService.importJSON(answer, shadowed: [])).contains("shadowed"))
    }

    @Test func serviceRejectsUnknownCommandsAndArguments() async {
        let rig = Rig()
        let service = ControlService(controller: rig.controller)
        guard case .failure(let unknown) = await service.handle(ControlRequest(command: "explode")) else { Issue.record("ran"); return }
        #expect(unknown.kind == .usage)
        guard case .failure(let extra) = await service.handle(ControlRequest(command: "map", arguments: [
            "pattern": .string("a.example.com"), "target": .string("3000"), "colour": .string("red"),
        ])) else { Issue.record("ran"); return }
        #expect(extra.kind == .usage)
        #expect(extra.message.contains("colour"))
        guard case .failure(let typed) = await service.handle(ControlRequest(command: "map", arguments: [
            "pattern": .string("a.example.com"), "target": .int(3000),
        ])) else { Issue.record("ran"); return }
        #expect(typed.kind == .usage)
        #expect(rig.launcher.count == 0)
    }
}
