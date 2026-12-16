import Darwin
import Foundation
import Testing
import ProxySwitchApplication
@testable import ProxySwitchShell

/// The download and staging folders come from makeUniqueFolder; the path it
/// returns is where the update's files are written and later removed.
@Suite struct LocalUpdateFilesTests {
    private func makeParent() throws -> String {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("LocalUpdateFilesTests-\(UUID().uuidString)").path
        try #require(mkdir(path, 0o700) == 0)
        return path
    }

    @Test func theReturnedPathIsTheNewPrivateFolderUnderTheParent() throws {
        let parent = try makeParent()
        defer { try? FileManager.default.removeItem(atPath: parent) }
        let prefix = "proxy-switch-test."

        let made = try LocalUpdateFiles().makeUniqueFolder(in: parent, prefix: prefix)

        // The parent was empty, so the one entry is the folder mkdtemp made.
        let entries = try FileManager.default.contentsOfDirectory(atPath: parent)
        try #require(entries.count == 1)
        #expect(made == (parent as NSString).appendingPathComponent(entries[0]))
        #expect(entries[0].hasPrefix(prefix))
        #expect(entries[0].count > prefix.count)
        var info = stat()
        try #require(lstat(made, &info) == 0)
        #expect(info.st_mode & S_IFMT == S_IFDIR)
        #expect(info.st_mode & 0o7777 == 0o700)
    }

    @Test func twoCallsMakeTwoFolders() throws {
        let parent = try makeParent()
        defer { try? FileManager.default.removeItem(atPath: parent) }
        let files = LocalUpdateFiles()

        let first = try files.makeUniqueFolder(in: parent, prefix: "p.")
        let second = try files.makeUniqueFolder(in: parent, prefix: "p.")

        #expect(first != second)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: parent).map { (parent as NSString).appendingPathComponent($0) }) == [first, second])
    }

    @Test func aMissingParentFailsWithTheParentAndTheSystemReason() throws {
        let parent = try makeParent()
        defer { try? FileManager.default.removeItem(atPath: parent) }
        let missing = (parent as NSString).appendingPathComponent("missing")

        #expect(throws: UpdateFilesFailure(path: missing, reason: String(cString: strerror(ENOENT)))) {
            try LocalUpdateFiles().makeUniqueFolder(in: missing, prefix: "p.")
        }
    }
}
