import Foundation
import ProxySwitchCore
@testable import ProxySwitchApplication

/// A value behind a lock, for fakes shared with tasks.
final class Shared<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func with<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
    var get: Value { with { $0 } }
}

/// Ordered record of what the fakes saw, across fakes.
final class EventLog: Sendable {
    private let events = Shared<[String]>([])
    func add(_ event: String) { events.with { $0.append(event) } }
    var all: [String] { events.get }
}

final class FakeFileSystem: FileSystem, Sendable {
    let files = Shared<[String: Data]>([:])
    let log: EventLog
    /// A write fails when its path starts with one of these, so a temporary
    /// file named after its target fails too.
    let failWrites = Shared<Set<String>>([])

    init(log: EventLog = EventLog()) { self.log = log }

    func read(_ path: String) throws(FileReadFailure) -> Data {
        guard let data = files.with({ $0[path] }) else { throw .notFound }
        return data
    }

    func write(_ data: Data, to path: String) throws(FileWriteFailure) {
        if failWrites.get.contains(where: { path.hasPrefix($0) }) { throw FileWriteFailure(path: path, code: EACCES) }
        files.with { $0[path] = data }
        log.add("write \((path as NSString).lastPathComponent)")
    }

    func rename(_ path: String, to destination: String) throws(FileWriteFailure) {
        let moved = files.with { files -> Bool in
            guard let data = files.removeValue(forKey: path) else { return false }
            files[destination] = data
            return true
        }
        guard moved else { throw FileWriteFailure(path: path, code: ENOENT) }
        log.add("rename \((destination as NSString).lastPathComponent)")
    }

    func remove(_ path: String) {
        files.with { $0[path] = nil }
        log.add("remove \((path as NSString).lastPathComponent)")
    }

    func createDirectory(_ path: String) throws(FileWriteFailure) {}

    func put(_ path: String, _ text: String) { files.with { $0[path] = Data(text.utf8) } }
    func text(_ path: String) -> String? { files.with { $0[path] }.map { String(decoding: $0, as: UTF8.self) } }
}

/// networksetup over an in-memory set of services.
final class FakeNetworkSetup: CommandRunner, Sendable {
    struct Service {
        var name: String
        var disabled: Bool
        var value: AutoProxy
        /// Stored values print as "URL: " plus blanks when empty, like the real tool after a reset.
        var blankURLText = false
    }

    let services: Shared<[Service]>
    let log: EventLog
    /// "<flag> <service>" pairs that fail with exit 4.
    let failing = Shared<Set<String>>([])
    /// Replaces the output of a whole "<flag> <service>" (or "<flag>") call.
    let overrides = Shared<[String: String]>([:])
    /// Whole calls ("<flag> <service> <value>") that run past the deadline, as a hung networksetup does.
    let hanging = Shared<Set<String>>([])
    /// "<flag> <service>" pairs that do not return for an hour, as a runner without a deadline would.
    let stalling = Shared<Set<String>>([])
    let calls = Shared<[[String]]>([])
    /// The deadline each call was given, in call order.
    let deadlines = Shared<[Duration]>([])
    /// "<flag> <service>" pairs held before they run until taken out of here;
    /// `reached` names those that got there.
    let paused = Shared<Set<String>>([])
    let reached = Shared<Set<String>>([])
    /// Runs right after a -set call took effect, with its arguments.
    let afterWrite = Shared<(@Sendable ([String]) -> Void)?>(nil)

    init(_ services: [Service], log: EventLog = EventLog()) {
        self.services = Shared(services)
        self.log = log
    }

    static func standard(log: EventLog = EventLog()) -> FakeNetworkSetup {
        FakeNetworkSetup([
            Service(name: "Ethernet", disabled: false, value: AutoProxy(url: nil, enabled: false)),
            Service(name: "Wi-Fi", disabled: false, value: AutoProxy(url: nil, enabled: false), blankURLText: true),
            Service(name: "Corp PAC", disabled: false, value: AutoProxy(url: "http://pac.corp.example/proxy.pac", enabled: true)),
            Service(name: "VPN A", disabled: false, value: AutoProxy(url: nil, enabled: false)),
            Service(name: "VPN B", disabled: true, value: AutoProxy(url: "http://old.example/p.pac", enabled: false)),
        ], log: log)
    }

    func value(_ name: String) -> AutoProxy? { services.with { $0.first { $0.name == name }?.value } }
    func set(_ name: String, _ value: AutoProxy) { services.with { list in if let i = list.firstIndex(where: { $0.name == name }) { list[i].value = value } } }
    var writes: [[String]] { calls.get.filter { $0.first?.hasPrefix("-set") == true } }

    func run(_ executable: String, _ arguments: [String], deadline: Duration) async throws(CommandFailure) -> CommandOutput {
        calls.with { $0.append(arguments) }
        deadlines.with { $0.append(deadline) }
        guard executable == NetworkSetup.executable else { throw .launchFailed("unexpected executable") }
        let key = arguments.count > 1 ? "\(arguments[0]) \(arguments[1])" : arguments[0]
        if paused.get.contains(key) {
            reached.with { _ = $0.insert(key) }
            while paused.get.contains(key) { try? await Task.sleep(for: .milliseconds(2)) }
        }
        if stalling.get.contains(key) { try? await Task.sleep(for: .seconds(3600)) }
        if hanging.get.contains(arguments.joined(separator: " ")) {
            if arguments.first?.hasPrefix("-set") == true { log.add("networksetup \(key) timed out") }
            throw .timedOut(executable: executable, arguments: arguments, deadline: deadline)
        }
        if arguments.first?.hasPrefix("-set") == true { log.add("networksetup \(key)") }
        if failing.get.contains(key) { return CommandOutput(exitCode: 4, stdout: "** Error: The parameters were not valid.") }
        if let text = overrides.get[key] { return CommandOutput(exitCode: 0, stdout: text) }
        switch arguments[0] {
        case "-listallnetworkservices":
            let lines = services.get.map { ($0.disabled ? "*" : "") + $0.name }
            return CommandOutput(exitCode: 0, stdout: ([NetworkSetupOutput.disabledNote] + lines).joined(separator: "\n") + "\n")
        case "-getautoproxyurl":
            guard let service = services.get.first(where: { $0.name == arguments[1] }) else {
                return CommandOutput(exitCode: 4, stdout: "** Error: The parameters were not valid.")
            }
            let url = service.value.url ?? (service.blankURLText ? " " : "(null)")
            return CommandOutput(exitCode: 0, stdout: "URL: \(url)\nEnabled: \(service.value.enabled ? "Yes" : "No")\n")
        case "-setautoproxyurl":
            services.with { list in
                if let i = list.firstIndex(where: { $0.name == arguments[1] }) { list[i].value = AutoProxy(url: arguments[2], enabled: true) }
            }
            afterWrite.get?(arguments)
            return CommandOutput(exitCode: 0, stdout: "")
        case "-setautoproxystate":
            services.with { list in
                if let i = list.firstIndex(where: { $0.name == arguments[1] }) { list[i].value.enabled = arguments[2] == "on" }
            }
            afterWrite.get?(arguments)
            return CommandOutput(exitCode: 0, stdout: "")
        default:
            return CommandOutput(exitCode: 4, stdout: "** Error: unknown")
        }
    }
}

/// Time moves only when someone sleeps; each sleep also waits 1/1000 of its
/// length for real, so a sleeping timeout loses a race to work already done.
final class ScaledClock: ControlClock, Sendable {
    let elapsed = Shared<Duration>(.zero)
    func now() -> Duration { elapsed.get }
    func sleep(for duration: Duration) async throws {
        elapsed.with { $0 += duration }
        try await Task.sleep(for: duration / 1000)
    }
}

/// Time moves only when the test moves it. A sleep returns once `advance`
/// passes its end, and throws when its task is cancelled. `jump` moves time
/// without waking anyone, as a Mac asleep whose timers have not fired yet.
final class ManualClock: ControlClock, Sendable {
    private struct Sleeper {
        let id: Int
        let wake: Duration
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now = Duration.zero
        var sleepers: [Sleeper] = []
        /// Cancelled before their sleep was registered.
        var cancelled: Set<Int> = []
        var nextID = 0
    }

    private let state = Shared(State())

    func now() -> Duration { state.get.now }

    /// When each sleep still waiting ends.
    var wakes: [Duration] { state.get.sleepers.map(\.wake) }

    func sleep(for duration: Duration) async throws {
        let id = state.with { state in
            state.nextID += 1
            return state.nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancelled: Bool? = state.with { state in
                    if state.cancelled.remove(id) != nil { return true }
                    guard duration > .zero else { return false }
                    state.sleepers.append(Sleeper(id: id, wake: state.now + duration, continuation: continuation))
                    return nil
                }
                switch cancelled {
                case true?: continuation.resume(throwing: CancellationError())
                case false?: continuation.resume()
                case nil: break
                }
            }
        } onCancel: {
            let sleeper: Sleeper? = state.with { state in
                if let index = state.sleepers.firstIndex(where: { $0.id == id }) { return state.sleepers.remove(at: index) }
                state.cancelled.insert(id)
                return nil
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by duration: Duration) {
        let due: [Sleeper] = state.with { state in
            state.now += duration
            let now = state.now
            let due = state.sleepers.filter { $0.wake <= now }
            state.sleepers.removeAll { $0.wake <= now }
            return due
        }
        for sleeper in due { sleeper.continuation.resume() }
    }

    func jump(by duration: Duration) {
        state.with { $0.now += duration }
    }
}

final class FakeProcess: RunningProcess, Sendable {
    let pid: Int32
    private let lines: Shared<AsyncStream<String>.Iterator?>
    private let feed: AsyncStream<String>.Continuation
    private let end = Shared<(ProcessEnd?, [CheckedContinuation<ProcessEnd, Never>])>((nil, []))
    let stderr: String
    let terminated = Shared(false)

    init(pid: Int32, stderr: String = "") {
        self.pid = pid
        self.stderr = stderr
        let (stream, continuation) = AsyncStream<String>.makeStream()
        lines = Shared(stream.makeAsyncIterator())
        feed = continuation
    }

    func say(_ line: String) { feed.yield(line) }

    func finish(_ how: ProcessEnd) {
        feed.finish()
        let waiters = end.with { state -> [CheckedContinuation<ProcessEnd, Never>] in
            guard state.0 == nil else { return [] }
            state.0 = how
            defer { state.1 = [] }
            return state.1
        }
        for waiter in waiters { waiter.resume(returning: how) }
    }

    func nextLine() async -> String? {
        guard var iterator = lines.with({ value in defer { value = nil }; return value }) else { return nil }
        let line = await iterator.next()
        lines.with { $0 = iterator }
        return line
    }

    func wait() async -> ProcessEnd {
        await withCheckedContinuation { continuation in
            let done: ProcessEnd? = end.with { state in
                if let finished = state.0 { return finished }
                state.1.append(continuation)
                return nil
            }
            if let done { continuation.resume(returning: done) }
        }
    }

    var hasEnded: Bool { end.with { $0.0 != nil } }
    func errorOutput() -> String { stderr }

    func terminate() {
        terminated.with { $0 = true }
        finish(.exited(0))
    }
}

/// Launches FakeProcesses that print a ready line, unless told otherwise.
final class FakeLauncher: ProcessLauncher, Sendable {
    enum Next: Sendable {
        case ready
        case exitBeforeReady(ProcessEnd, stderr: String)
        case silent
        case garbage(String)
    }

    let launched = Shared<[(arguments: [String], process: FakeProcess, ready: EngineReady?)]>([])
    let plan = Shared<[Next]>([])
    private let counter = Shared(0)

    func launch(_ executable: String, _ arguments: [String]) throws(LaunchFailure) -> any RunningProcess {
        let number = counter.with { $0 += 1; return $0 }
        let next = plan.with { $0.isEmpty ? Next.ready : $0.removeFirst() }
        let port = 50_000 + number
        let token = String(format: "%032x", number)
        let id = String(format: "e%031x", number)
        switch next {
        case .ready:
            let process = FakeProcess(pid: Int32(9000 + number))
            let ready = EngineReady(pid: process.pid, port: port, pacURL: "http://127.0.0.1:\(port)/\(token).pac", engineID: id,
                                    verifyPath: "/.well-known/proxy-switch/" + id, requestsURL: "http://127.0.0.1:\(port)/admin/requests",
                                    reloadURL: "http://127.0.0.1:\(port)/admin/reload", phoneURL: "http://127.0.0.1:\(port)/admin/phone",
                                    ruleHitsURL: "http://127.0.0.1:\(port)/admin/rule-hits")
            process.say(String(decoding: try! JSONEncoder().encode(ready), as: UTF8.self))
            launched.with { $0.append((arguments, process, ready)) }
            return process
        case .exitBeforeReady(let end, let stderr):
            let process = FakeProcess(pid: Int32(9000 + number), stderr: stderr)
            process.finish(end)
            launched.with { $0.append((arguments, process, nil)) }
            return process
        case .silent:
            let process = FakeProcess(pid: Int32(9000 + number))
            launched.with { $0.append((arguments, process, nil)) }
            return process
        case .garbage(let line):
            let process = FakeProcess(pid: Int32(9000 + number))
            process.say(line)
            launched.with { $0.append((arguments, process, nil)) }
            return process
        }
    }

    var last: (arguments: [String], process: FakeProcess, ready: EngineReady?)? { launched.get.last }
    var count: Int { launched.get.count }
}

/// HTTP as the system would route it: a request through the system proxy
/// reaches an engine only while a service holds that engine's PAC URL, on.
final class FakeHTTP: HTTPClient, Sendable {
    let network: FakeNetworkSetup
    let launcher: FakeLauncher
    let reachable = Shared(true)
    let requests = Shared<[HTTPRequest]>([])
    let reloadStatus = Shared(200)
    /// Each engine's requests per rule by engine port, as that engine counts them.
    let ruleHits = Shared<[Int: [String: RuleHit]]>([:])
    /// Each engine's phone listener by engine port, as the engine keeps it.
    let phones = Shared<[Int: FakePhone]>([:])
    /// Phone ports some other process holds: opening one fails as portInUse.
    let takenPhonePorts = Shared<Set<Int>>([])
    /// Runs with the engine port after a phone state read was answered, as
    /// a phone acting right after it would.
    let afterPhoneRead = Shared<(@Sendable (Int) -> Void)?>(nil)

    struct FakePhone: Equatable {
        var address: String
        var port: Int
        var devices: [String]
        var labels: [String: PhoneDeviceLabel] = [:]
        var token: String?
    }

    init(network: FakeNetworkSetup, launcher: FakeLauncher) {
        self.network = network
        self.launcher = launcher
    }

    /// The phone at `device` opens its setup page on the engine at `enginePort`.
    func label(enginePort: Int, device: String, _ label: PhoneDeviceLabel) {
        phones.with { phones in
            guard phones[enginePort]?.devices.contains(device) == true else { return }
            phones[enginePort]?.labels[device] = label
        }
    }

    var reloads: Int { requests.get.filter { $0.method == "POST" && $0.url.path.hasSuffix("/reload") }.count }

    /// A phone tries the QR code's token on the engine at `enginePort`.
    func pair(enginePort: Int, token: String, device: String) -> Bool {
        phones.with { phones in
            guard var phone = phones[enginePort], phone.token == token else { return false }
            phone.token = nil
            phone.devices.append(device)
            phones[enginePort] = phone
            return true
        }
    }

    private func phoneAnswer(_ request: HTTPRequest) -> HTTPReply {
        let enginePort = request.url.port ?? 0
        func state() -> HTTPReply {
            let phone = phones.get[enginePort]
            let body = PhoneState(open: phone != nil, address: phone?.address, port: phone?.port, devices: phone?.devices ?? [],
                                  labels: phone?.labels ?? [:], pairingPending: phone?.token != nil)
            return HTTPReply(status: 200, body: try! JSONEncoder().encode(body))
        }
        switch (request.method, request.url.lastPathComponent) {
        case ("GET", "phone"):
            let answer = state()
            afterPhoneRead.get?(enginePort)
            return answer
        case ("PUT", "phone"):
            let open = try! JSONDecoder().decode(PhoneOpenRequest.self, from: request.body ?? Data())
            let alive = Set(launcher.launched.get.filter { !$0.process.hasEnded }.compactMap { $0.ready?.port })
            let heldByOtherEngine = phones.get.contains { $0.key != enginePort && alive.contains($0.key) && $0.value.port == open.port }
            if takenPhonePorts.get.contains(open.port) || heldByOtherEngine {
                return HTTPReply(status: 409, body: Data(#"{"error":"portInUse"}"#.utf8))
            }
            phones.with { $0[enginePort] = FakePhone(address: open.address, port: open.port, devices: open.devices,
                                                   labels: open.labels.filter { open.devices.contains($0.key) }, token: open.pairingToken) }
            return state()
        case ("DELETE", "phone"):
            phones.with { $0[enginePort] = nil }
            return state()
        case ("POST", PhoneLink.adminPairingComponent):
            let pairing = try! JSONDecoder().decode(PhonePairingRequest.self, from: request.body ?? Data())
            phones.with { $0[enginePort]?.token = pairing.token }
            return state()
        case ("POST", PhoneLink.adminRevokeComponent):
            let revoke = try! JSONDecoder().decode(PhoneRevokeRequest.self, from: request.body ?? Data())
            phones.with {
                $0[enginePort]?.devices.removeAll { $0 == revoke.device }
                $0[enginePort]?.labels[revoke.device] = nil
            }
            return state()
        default:
            return HTTPReply(status: 404, body: Data())
        }
    }

    func send(_ request: HTTPRequest) async -> Result<HTTPReply, HTTPFailure> {
        requests.with { $0.append(request) }
        switch request.route {
        case .direct:
            if request.url.path.contains("/admin/phone") {
                let engine = launcher.launched.get.first { $0.ready?.port == request.url.port }
                guard let engine, !engine.process.hasEnded else { return .failure(HTTPFailure(detail: "connection refused")) }
                return .success(phoneAnswer(request))
            }
            if request.url.path.hasSuffix("/admin/rule-hits"), request.method == "GET" {
                let engine = launcher.launched.get.first { $0.ready?.port == request.url.port }
                guard let engine, !engine.process.hasEnded, let port = request.url.port else { return .failure(HTTPFailure(detail: "connection refused")) }
                return .success(HTTPReply(status: 200, body: RuleHits.encode(ruleHits.get[port] ?? [:])))
            }
            if request.method == "POST" { return .success(HTTPReply(status: reloadStatus.get, body: Data(#"{"reloaded":true}"#.utf8))) }
            if request.url.path.hasSuffix("/requests"), request.method == "GET" || request.method == "DELETE" {
                return .success(HTTPReply(status: 200, body: Data(#"{"requests":[]}"#.utf8)))
            }
            return .failure(HTTPFailure(detail: "connection refused"))
        case .systemProxy:
            guard reachable.get else { return .failure(HTTPFailure(detail: "timed out")) }
            let urls = Set(network.services.get.filter { $0.value.enabled }.compactMap(\.value.url))
            guard let engine = launcher.launched.get.first(where: { $0.ready.map { urls.contains($0.pacURL) } == true && !$0.process.hasEnded }),
                  let ready = engine.ready, request.url.path == ready.verifyPath
            else { return .failure(HTTPFailure(detail: "could not resolve host")) }
            return .success(HTTPReply(status: 200, body: Data(#"{"app":"Proxy Switch","engineID":"\#(ready.engineID)"}"#.utf8)))
        }
    }
}

struct FakeTrust: TrustReader {
    let answer: TrustLookup
    func lookup(certificateDER: Data) -> TrustLookup { answer }
}

final class FakeWatcher: FileWatcher, Sendable {
    let callback = Shared<(@Sendable () -> Void)?>(nil)
    func watch(directory: String, file: String, onChange: @escaping @Sendable () -> Void) -> any FileWatch {
        callback.with { $0 = onChange }
        return NoWatch()
    }
    func fire() { callback.get?() }
    struct NoWatch: FileWatch { func cancel() {} }
}

/// A real self-signed CA certificate, valid until 2126: the inspector parses
/// it for its expiry date as it does the one `pxs ca create` writes.
let testCertificatePEM = """
-----BEGIN CERTIFICATE-----
MIIBhDCCASqgAwIBAgIUHE5CcWwP4pybwTcrtRRSvpK5TvIwCgYIKoZIzj0EAwIw
JzElMCMGA1UEAwwcUHJveHkgU3dpdGNoIFRlc3QgRml4dHVyZSBDQTAgFw0yNjEy
MTQxMDQ0NTlaGA8yMTI2MTEyMDEwNDQ1OVowJzElMCMGA1UEAwwcUHJveHkgU3dp
dGNoIFRlc3QgRml4dHVyZSBDQTBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABHr5
BqvZWMeFzZWBA6Y6JO6u8poyW+JMgC5/395nWbJfRnJ/vgc/TCL1hJkoUkB6m2aZ
npl6YKMtE29a0Qsfm8ijMjAwMB0GA1UdDgQWBBSSjE1em9++gOhWGnDjFHfocPp1
zTAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0gAMEUCIEzkyeb+0oSF5skN
3FMXFjSXrz22hYP6QCwNaHMkrbZfAiEAj6SszmOmTTvwlt7cc/OnE3LWUaoOhJUI
+6FHNai4Ezg=
-----END CERTIFICATE-----
"""

/// A Controller over fakes, CA files in place and trusted.
struct Rig {
    let paths = ControlPaths(directory: "/fake/Proxy Switch")
    let log = EventLog()
    let fs: FakeFileSystem
    let network: FakeNetworkSetup
    let launcher = FakeLauncher()
    let http: FakeHTTP
    let clock = ScaledClock()
    let watcher = FakeWatcher()
    let lan = FakeLAN("192.168.1.20")
    let controller: Controller

    /// `clock`: the Controller's, when not `self.clock`.
    init(trust: TrustLookup = .trustedForSSL, rules: [Rule] = [], caFiles: Bool = true, networkMonitor: (any NetworkChangeMonitor)? = nil,
         clock: (any ControlClock)? = nil, listening: [ListeningSocket] = []) {
        fs = FakeFileSystem(log: log)
        network = FakeNetworkSetup.standard(log: log)
        http = FakeHTTP(network: network, launcher: launcher)
        if caFiles {
            fs.put(paths.caKey, "key")
            fs.put(paths.caCertificate, testCertificatePEM)
        }
        if !rules.isEmpty {
            let settings = paths.settings
            fs.files.with { $0[settings] = ConfigFile(rules: rules).encoded() }
        }
        let ids = Shared(0)
        let environment = ControllerEnvironment(
            paths: paths, fileSystem: fs, commands: network, launcher: launcher, engineExecutable: "/fake/pxs",
            http: http, clock: clock ?? self.clock, trust: FakeTrust(answer: trust), watcher: watcher, parentPID: 4242,
            newID: { "id-\(ids.with { $0 += 1; return $0 })" }, reachLabel: { "probe" }, networkMonitor: networkMonitor,
            lanAddress: lan, listeningPorts: FakeListeningPorts(.success(listening)), pairingToken: { String(format: "%032x", ids.with { $0 += 1; return $0 }) })
        controller = Controller(environment: environment)
    }

    var pacURLsInSystem: Set<String> {
        Set(network.services.get.filter { $0.value.enabled }.compactMap(\.value.url).filter(OwnedPACURL.matches))
    }
}

func localRule(_ id: String, _ pattern: String, port: Int = 3000, name: String? = nil, enabled: Bool = true) -> Rule {
    Rule(id: id, name: name, enabled: enabled, match: .pattern(pattern, stripPath: false), target: .local(port: port))
}

func mapRequest(_ pattern: String, _ target: String, name: String? = nil) -> MapRequest {
    var request = MapRequest(pattern: pattern, target: target)
    request.name = name
    return request
}

/// Runs blocking work on a thread of its own. A test body runs on the
/// concurrency pool, and a blocked pool thread is one fewer for the work it
/// waits on: enough of them at once and nothing can run.
func onOwnThread<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        Thread.detachNewThread { continuation.resume(returning: body()) }
    }
}

/// Answers every scan with the same result and counts the scans.
final class FakeListeningPorts: ListeningPorts, Sendable {
    let result: Result<[ListeningSocket], ListeningScanFailure>
    let scans = Shared(0)

    init(_ result: Result<[ListeningSocket], ListeningScanFailure>) { self.result = result }

    func scan() -> Result<[ListeningSocket], ListeningScanFailure> {
        scans.with { $0 += 1 }
        return result
    }
}

/// The Mac's primary IPv4 address and its router, changed by the test.
final class FakeLAN: LANAddressReader, Sendable {
    static let homeRouter = LANRouter(address: "192.168.1.1", hardwareAddress: "02:00:00:00:00:01")
    let address: Shared<String?>
    let router = Shared(RouterReading.found(FakeLAN.homeRouter))
    init(_ address: String?) { self.address = Shared(address) }
    func primaryNetwork() -> LANNetwork? { address.get.map { LANNetwork(address: $0, router: router.get) } }
    func set(_ value: String?) { address.with { $0 = value } }
    func setRouter(_ value: RouterReading) { router.with { $0 = value } }
}
