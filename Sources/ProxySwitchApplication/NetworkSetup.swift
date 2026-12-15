import Foundation

public enum NetworkSetupError: Error, Equatable, Sendable {
    case launchFailed(String)
    /// Did not finish within `NetworkSetup.deadline` and was stopped. What
    /// it was doing may or may not have taken effect.
    case timedOut(arguments: [String])
    /// A non-zero exit, or an "** Error" line on a zero exit.
    case failed(arguments: [String], exitCode: Int32, output: String)
    /// Output in a shape this code does not know. Never read as an empty value.
    case unexpectedOutput(arguments: [String], output: String)
}

public struct NetworkService: Equatable, Sendable {
    public let name: String
    /// Listed with a leading "*". Its settings can still be read and written.
    public let isDisabled: Bool

    public init(name: String, isDisabled: Bool) {
        self.name = name
        self.isDisabled = isDisabled
    }
}

/// A service's automatic proxy configuration (PAC) fields.
public struct AutoProxy: Equatable, Codable, Sendable {
    /// nil when networksetup shows "(null)" or nothing.
    public var url: String?
    public var enabled: Bool

    public init(url: String?, enabled: Bool) {
        self.url = url
        self.enabled = enabled
    }
}

/// `/usr/sbin/networksetup`, run with the user's rights.
public struct NetworkSetup: Sendable {
    public static let executable = "/usr/sbin/networksetup"
    /// One call's limit. A call normally takes well under a second; one that
    /// hangs must not hold the Controller, and so quitting, behind it.
    public static let deadline = Duration.seconds(10)
    let runner: any CommandRunner

    public init(runner: any CommandRunner) {
        self.runner = runner
    }

    public func services() async throws(NetworkSetupError) -> [NetworkService] {
        let arguments = ["-listallnetworkservices"]
        let output = try await run(arguments)
        guard let services = NetworkSetupOutput.serviceList(output) else {
            throw .unexpectedOutput(arguments: arguments, output: output)
        }
        return services
    }

    public func autoProxy(of service: String) async throws(NetworkSetupError) -> AutoProxy {
        let arguments = ["-getautoproxyurl", service]
        let output = try await run(arguments)
        guard let value = NetworkSetupOutput.autoProxy(output) else {
            throw .unexpectedOutput(arguments: arguments, output: output)
        }
        return value
    }

    public func setAutoProxyURL(_ url: String, of service: String) async throws(NetworkSetupError) {
        _ = try await run(["-setautoproxyurl", service, url])
    }

    public func setAutoProxyState(_ on: Bool, of service: String) async throws(NetworkSetupError) {
        _ = try await run(["-setautoproxystate", service, on ? "on" : "off"])
    }

    private func run(_ arguments: [String]) async throws(NetworkSetupError) -> String {
        let output: CommandOutput
        do {
            output = try await runner.run(Self.executable, arguments, deadline: Self.deadline)
        } catch {
            switch error {
            case .launchFailed(let detail): throw .launchFailed(detail)
            case .timedOut: throw .timedOut(arguments: arguments)
            }
        }
        let text = output.stdout + output.stderr
        // networksetup reports some failures with exit 0 and an "** Error" line.
        guard output.exitCode == 0, !NetworkSetupOutput.reportsError(text) else {
            throw .failed(arguments: arguments, exitCode: output.exitCode, output: text)
        }
        return output.stdout
    }
}

/// Every reading of networksetup's text output lives here.
enum NetworkSetupOutput {
    static let disabledNote = "An asterisk (*) denotes that a network service is disabled."

    /// The note line, then one service per line; "*" in front marks a disabled one.
    static func serviceList(_ text: String) -> [NetworkService]? {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while lines.last?.isEmpty == true { lines.removeLast() }
        guard let first = lines.first, first == disabledNote else { return nil }
        var services: [NetworkService] = []
        for line in lines.dropFirst() {
            guard !line.isEmpty else { return nil }
            if line.hasPrefix("*") {
                let name = String(line.dropFirst())
                guard !name.isEmpty else { return nil }
                services.append(NetworkService(name: name, isDisabled: true))
            } else {
                services.append(NetworkService(name: line, isDisabled: false))
            }
        }
        return services
    }

    /// Exactly "URL: <value>" then "Enabled: Yes|No". An empty field prints as
    /// "(null)" or as blanks.
    static func autoProxy(_ text: String) -> AutoProxy? {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while lines.last?.isEmpty == true { lines.removeLast() }
        guard lines.count == 2, lines[0].hasPrefix("URL:"), lines[1].hasPrefix("Enabled:") else { return nil }
        let rawURL = lines[0].dropFirst("URL:".count).trimmingCharacters(in: .whitespaces)
        let url: String? = rawURL.isEmpty || rawURL == "(null)" ? nil : rawURL
        switch lines[1].dropFirst("Enabled:".count).trimmingCharacters(in: .whitespaces) {
        case "Yes": return AutoProxy(url: url, enabled: true)
        case "No": return AutoProxy(url: url, enabled: false)
        default: return nil
        }
    }

    static func reportsError(_ text: String) -> Bool {
        text.split(separator: "\n").contains { $0.hasPrefix("** Error") }
    }
}
