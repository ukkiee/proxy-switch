import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication

/// rules enable, disable, move and set, through the socket's command layer.
@Suite struct RuleCommandTests {
    func run(_ service: ControlService, _ command: String, _ arguments: [String: JSONValue]) async -> ControlResponse {
        await service.handle(ControlRequest(command: command, arguments: arguments))
    }

    @Test func editsAreSavedAndReachTheEngine() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com", name: "first"), localRule("b", "b.example.com", port: 4000)])
        _ = await rig.controller.start()
        let service = ControlService(controller: rig.controller)
        _ = try await rig.controller.turnOn().get()

        guard case .success = await run(service, "rules.move", ["rule": .string("b.example.com"), "position": .int(1)]) else {
            Issue.record("move failed")
            return
        }
        #expect(await rig.controller.status().rules.map(\.id) == ["b", "a"])

        guard case .success = await run(service, "rules.set", ["rule": .string("first"), "target": .string("https://staging.example.com"),
                                                               "keepHost": .bool(true), "headers": .array([.string("X-Env=dev")])]) else {
            Issue.record("set failed")
            return
        }
        let edited = try #require(await rig.controller.status().rules.first { $0.id == "a" })
        #expect(edited.target == .remote("https://staging.example.com"))
        #expect(edited.keepHost)
        #expect(edited.headers == [HeaderSetting(name: "X-Env", value: "dev")])
        #expect(try ConfigFile.parse(try rig.fs.read(rig.paths.settings)).rules.first { $0.id == "a" } == edited)

        // Disabling one host restarts on the other; disabling both stops the
        // engine and stays on; enabling one routes it again.
        _ = await run(service, "rules.disable", ["rule": .string("a")])
        #expect(await rig.controller.status().engine?.hosts == ["b.example.com"])
        _ = await run(service, "rules.disable", ["rule": .string("b")])
        #expect(await rig.controller.status().power == .on)
        #expect(await rig.controller.status().engine == nil)
        _ = await run(service, "rules.enable", ["rule": .string("b")])
        #expect(await rig.controller.status().rules.first { $0.id == "b" }?.enabled == true)
        #expect(await rig.controller.status().engine?.hosts == ["b.example.com"])

        guard case .failure(let bad) = await run(service, "rules.set", ["rule": .string("a"), "target": .string("ftp://x")]) else {
            Issue.record("accepted a bad target")
            return
        }
        #expect(bad.kind == .usage)
        guard case .failure(let missing) = await run(service, "rules.enable", ["rule": .string("nope")]) else {
            Issue.record("enabled a missing rule")
            return
        }
        #expect(missing.kind == .notFound)
        guard case .failure(let range) = await run(service, "rules.move", ["rule": .string("a"), "position": .int(9)]) else {
            Issue.record("moved out of range")
            return
        }
        #expect(range.kind == .usage)
    }

    @Test func notesAreSetTrimmedAndCleared() async throws {
        let rig = Rig(rules: [localRule("a", "a.example.com", name: "first")])
        _ = await rig.controller.start()
        let service = ControlService(controller: rig.controller)
        func note() async -> String? { await rig.controller.status().rules.first?.note }

        guard case .success = await run(service, "rules.set", ["rule": .string("first"), "note": .string("  front end  ")]) else {
            Issue.record("set failed")
            return
        }
        #expect(await note() == "front end")
        #expect(try ConfigFile.parse(try rig.fs.read(rig.paths.settings)).rules.first?.note == "front end")

        guard case .failure(let both) = await run(service, "rules.set", ["rule": .string("first"), "note": .string("x"), "clearNote": .bool(true)]) else {
            Issue.record("accepted note and clearNote together")
            return
        }
        #expect(both.kind == .usage)
        guard case .failure(let long) = await run(service, "rules.set", ["rule": .string("first"),
                                                                         "note": .string(String(repeating: "x", count: RuleBook.noteLimit + 1))]) else {
            Issue.record("accepted a note over the limit")
            return
        }
        #expect(long.kind == .invalidRule)
        #expect(await note() == "front end")

        guard case .success = await run(service, "rules.set", ["rule": .string("first"), "clearNote": .bool(true)]) else {
            Issue.record("clearing failed")
            return
        }
        #expect(await note() == nil)
    }
}
