import Darwin
import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchAdapters
@testable import ProxySwitchApplication

@Suite struct FileWatcherTests {
    /// The real watcher sees both an atomic save (rename into the folder) and an in-place write.
    @Test func seesRenameAndInPlaceWrites() async throws {
        let folder = shortTemporaryFolder()
        let file = folder + "/settings.json"
        let fs = LocalFileSystem()
        try fs.write(Data("{}".utf8), to: file)
        let count = Shared(0)
        let watch = DispatchFileWatcher().watch(directory: folder, file: file) { count.with { $0 += 1 } }
        defer { watch.cancel() }

        try fs.write(Data("{\"a\":1}".utf8), to: file + ".tmp")
        try fs.rename(file + ".tmp", to: file)
        for _ in 0..<100 where count.get == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(count.get > 0)

        let before = count.get
        let fd = open(file, O_WRONLY | O_APPEND)
        _ = write(fd, " ", 1)
        close(fd)
        for _ in 0..<100 where count.get == before { try await Task.sleep(for: .milliseconds(10)) }
        #expect(count.get > before)
    }
}
