import Darwin
import Foundation
import Testing
@testable import ProxySwitchCore

/// In-memory files with failures to order and a record of every change.
final class FakeFileSystem: FileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]
    private var directories: Set<String> = []
    private var log: [String] = []
    var readFailure: Int32?
    var writeFailure: Int32?
    var renameFailure: Int32?

    func file(_ path: String) -> Data? { lock.withLock { files[path] } }
    func put(_ text: String, at path: String) { lock.withLock { files[path] = Data(text.utf8) } }
    var paths: Set<String> { lock.withLock { Set(files.keys) } }
    var operations: [String] { lock.withLock { log } }

    func read(_ path: String) throws(FileReadFailure) -> Data {
        if let readFailure { throw .failed(code: readFailure) }
        guard let data = file(path) else { throw .notFound }
        return data
    }

    func write(_ data: Data, to path: String) throws(FileWriteFailure) {
        lock.lock()
        defer { lock.unlock() }
        log.append("write \(path)")
        if let writeFailure {
            // A write that fails part way leaves part of a file behind.
            files[path] = data.prefix(3)
            throw FileWriteFailure(path: path, code: writeFailure)
        }
        files[path] = data
    }

    func rename(_ path: String, to destination: String) throws(FileWriteFailure) {
        lock.lock()
        defer { lock.unlock() }
        log.append("rename \(path) \(destination)")
        if let renameFailure { throw FileWriteFailure(path: path, code: renameFailure) }
        guard let data = files.removeValue(forKey: path) else { throw FileWriteFailure(path: path, code: ENOENT) }
        files[destination] = data
    }

    func remove(_ path: String) {
        lock.withLock {
            log.append("remove \(path)")
            files[path] = nil
        }
    }

    func createDirectory(_ path: String) throws(FileWriteFailure) {
        lock.withLock {
            log.append("mkdir \(path)")
            _ = directories.insert(path)
        }
    }
}

@Suite struct ConfigStoreTests {
    let files = FakeFileSystem()
    let path = "/state/Proxy Switch/config.json"
    var store: ConfigStore { ConfigStore(fileSystem: files, path: path) }
    let config = ConfigFile(rules: [patternRule("a", "a.test/app", .local(port: 3000), name: "app")])

    @Test func tellsMissingUnreadableAndInvalidApart() {
        #expect(store.load() == .missing)

        files.put("{nope", at: path)
        #expect(store.load() == .invalid(.notJSON))

        files.put(#"{"version": 1, "rules": [{"id": "a", "enabled": true, "match": {"kind": "pattern", "pattern": ""}, "target": {"kind": "passthrough"}}]}"#, at: path)
        #expect(store.load() == .invalid(.invalidRules([RuleProblem(index: 0, id: "a", reason: .pattern(.empty))])))

        files.readFailure = EACCES
        #expect(store.load() == .unreadable(.failed(code: EACCES)))
    }

    /// The temporary file each save wrote, read back from the operations.
    func temporaries() -> [String] {
        files.operations.compactMap { $0.hasPrefix("write ") ? String($0.dropFirst("write ".count)) : nil }
    }

    @Test func savesThroughATemporaryFileRenamedIntoPlace() throws {
        try store.save(config)
        let temporary = try #require(temporaries().first)
        #expect((temporary as NSString).deletingLastPathComponent == "/state/Proxy Switch")
        #expect(temporary != path)
        #expect(files.operations == ["mkdir /state/Proxy Switch", "write \(temporary)", "rename \(temporary) \(path)"])
        #expect(files.paths == [path])
        #expect(store.load() == .loaded(config))
    }

    @Test func eachSaveWritesItsOwnTemporaryFile() throws {
        try store.save(config)
        try store.save(ConfigFile())
        let used = temporaries()
        #expect(used.count == 2)
        #expect(Set(used).count == 2)
    }

    @Test func aFailedWriteLeavesTheOldFileAndNoTemporary() throws {
        try store.save(config)
        let before = files.file(path)
        files.writeFailure = ENOSPC
        #expect(throws: ConfigSaveError.self) { try store.save(ConfigFile()) }
        #expect(files.file(path) == before)
        #expect(files.paths == [path])
    }

    @Test func aFailedRenameLeavesTheOldFileAndNoTemporary() throws {
        try store.save(config)
        let before = files.file(path)
        files.renameFailure = EXDEV
        #expect(throws: ConfigSaveError.self) { try store.save(ConfigFile()) }
        #expect(files.file(path) == before)
        #expect(files.paths == [path])
    }

    @Test func invalidRulesAreNeverWritten() {
        let bad = ConfigFile(rules: [patternRule("a", "a.test", .local(port: 0))])
        #expect(throws: ConfigSaveError.invalidRules([RuleProblem(index: 0, id: "a", reason: .localPortOutOfRange)])) {
            try store.save(bad)
        }
        #expect(files.operations.isEmpty)
    }

    @Test func startupOnAMissingFileWritesNothing() {
        #expect(store.loadOrSetAside() == ConfigStartup(config: ConfigFile(), outcome: .missing))
        #expect(files.operations.isEmpty)
    }

    @Test func startupSetsAnInvalidFileAsideAsItWas() {
        files.put("{nope", at: path)
        #expect(store.loadOrSetAside() == ConfigStartup(config: ConfigFile(), outcome: .setAside(because: .invalid(.notJSON), movedTo: path + ".bad")))
        #expect(files.paths == [path + ".bad"])
        #expect(files.file(path + ".bad") == Data("{nope".utf8))
    }

    @Test func aSecondBadFileKeepsTheFirstBackup() {
        files.put("{first", at: path)
        _ = store.loadOrSetAside()
        files.put("{second", at: path)
        _ = store.loadOrSetAside()
        #expect(files.file(path + ".bad") == Data("{first".utf8))
        let others = files.paths.filter { $0.hasPrefix(path + ".bad") && $0 != path + ".bad" }
        #expect(others.count == 1)
        #expect(others.first.flatMap(files.file) == Data("{second".utf8))
    }

    @Test func startupSetsAnUnreadableFileAsideToo() {
        files.put("{}", at: path)
        files.readFailure = EACCES
        guard case .setAside(.unreadable(.failed(code: EACCES)), let movedTo) = store.loadOrSetAside().outcome else {
            Issue.record("not set aside")
            return
        }
        // Whether a backup exists does not read either, so a new name is made.
        #expect(movedTo.hasPrefix(path + ".bad-"))
        #expect(files.paths == [movedTo])
    }

    @Test func startupSaysSoWhenTheFileCannotBeMoved() {
        files.put("{nope", at: path)
        files.renameFailure = EPERM
        let startup = store.loadOrSetAside()
        #expect(startup.outcome == .couldNotSetAside(because: .invalid(.notJSON), moveFailure: FileWriteFailure(path: path, code: EPERM)))
        #expect(startup.config == ConfigFile())
        #expect(files.file(path) == Data("{nope".utf8))
    }

    @Test func startupLoadsAGoodFile() throws {
        try store.save(config)
        #expect(store.loadOrSetAside() == ConfigStartup(config: config, outcome: .loaded))
    }
}

/// The real file system in a fresh temporary folder.
@Suite struct LocalFileSystemTests {
    @Test func savesLoadsAndKeepsTheFileOwnerOnly() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pxs-test-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let store = ConfigStore(fileSystem: LocalFileSystem(), path: folder + "/nested/config.json")
        let config = ConfigFile(rules: [patternRule("a", "a.test", .local(port: 3000), headers: [HeaderSetting(name: "Authorization", value: "Bearer secret")])])

        #expect(store.load() == .missing)
        try store.save(config)
        #expect(store.load() == .loaded(config))
        let mode = try FileManager.default.attributesOfItem(atPath: store.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder + "/nested") == ["config.json"])

        try FileManager.default.removeItem(atPath: store.path)
        try FileManager.default.createDirectory(atPath: store.path, withIntermediateDirectories: false)
        #expect(store.load() == .unreadable(.failed(code: EISDIR)))
    }
}
