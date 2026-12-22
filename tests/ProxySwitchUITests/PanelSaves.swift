import Foundation
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import ProxySwitchUI

/// The panel's store over a real Controller and a settings file in memory,
/// routing off: a save goes the way the app's does, from the form to the file.
@MainActor
final class PanelSaves {
    enum Answer {
        case saved
        /// The form's own check, before the Controller was asked.
        case form(FormErrors)
        case refused(ControlError)
    }

    let store: PanelStore
    let controller: Controller
    private let files = MemoryFiles()
    private let paths = ControlPaths(directory: "/fake/Proxy Switch")

    init(_ rules: [Rule]) async {
        try? files.write(ConfigFile(rules: rules).encoded(), to: paths.settings)
        controller = Controller(environment: ControllerEnvironment(
            paths: paths, fileSystem: files, commands: Unused(), launcher: Unused(), engineExecutable: "/fake/pxs", http: Unused(), clock: Unused(),
            trust: Unused(), watcher: nil, parentPID: 1))
        store = PanelStore(situation: AppSituation(status: ControllerStatus(power: .off, rules: rules), certificate: nil))
        _ = await controller.start()
        await receive()
    }

    /// The Controller's state reaches the panel.
    func receive() async { store.situation = AppSituation(status: await controller.status(), certificate: nil) }

    var file: Data { get throws { try files.read(paths.settings) } }
    func saved(_ id: String = "r") throws -> Rule? { try ConfigFile.parse(file).rules.first { $0.id == id } }

    /// The rule changed by another program; the panel hears of it only by `receive`.
    func elsewhere(_ id: String = "r", _ change: (inout Rule) -> Void) async throws {
        guard var rule = try saved(id) else { return }
        change(&rule)
        _ = try await controller.replace(id: id, with: rule).get()
    }

    /// The save button, as the app answers it.
    func save() async -> Answer {
        switch store.checkForm(newID: { "new" }) {
        case .failure(let errors):
            store.showFormErrors(errors)
            return .form(errors)
        case .success(let save):
            let handed = store.handOverForm()
            let result = switch save {
            case .add(let rule, let duplicate): await controller.add(rule, duplicate: duplicate)
            case .replace(let id, let rule, let opened, let told): await controller.replace(id: id, with: rule, opened: opened, told: told)
            }
            await receive()
            guard case .failure(let error) = result else { return .saved }
            store.saveRefused(save, error, handed: handed)
            return .refused(error)
        }
    }
}

private final class MemoryFiles: FileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]

    func read(_ path: String) throws(FileReadFailure) -> Data {
        guard let data = lock.withLock({ files[path] }) else { throw .notFound }
        return data
    }
    func write(_ data: Data, to path: String) throws(FileWriteFailure) { lock.withLock { files[path] = data } }
    func rename(_ path: String, to destination: String) throws(FileWriteFailure) {
        lock.withLock { files[destination] = files.removeValue(forKey: path) }
    }
    func remove(_ path: String) { lock.withLock { files[path] = nil } }
    func createDirectory(_ path: String) throws(FileWriteFailure) {}
}

/// What only routing needs; none of it answers.
private struct Unused: CommandRunner, ProcessLauncher, HTTPClient, ControlClock, TrustReader {
    func run(_ executable: String, _ arguments: [String], deadline: Duration) async throws(CommandFailure) -> CommandOutput { throw .launchFailed("unused") }
    func launch(_ executable: String, _ arguments: [String]) throws(LaunchFailure) -> any RunningProcess { throw LaunchFailure(detail: "unused") }
    func send(_ request: HTTPRequest) async -> Result<HTTPReply, HTTPFailure> { .failure(HTTPFailure(detail: "unused")) }
    func now() -> Duration { .zero }
    func sleep(for duration: Duration) async throws { try await Task.sleep(for: .milliseconds(1)) }
    func lookup(certificateDER: Data) -> TrustLookup { .notInKeychain }
}
