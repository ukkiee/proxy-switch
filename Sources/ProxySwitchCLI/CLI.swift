import Foundation
import ProxySwitchAdapters
import ProxySwitchApplication
import ProxySwitchCore

/// `pxs` exit codes, one per failure an agent acts on differently. Kept
/// clear of the engine's codes (`EngineExitCode`).
public enum CLIExitCode: Int32, CaseIterable, Sendable {
    case ok = 0
    case usage = 40
    case onboardingIncomplete = 41
    case reachCheckFailed = 42
    case ruleConflict = 43
    case appUnreachable = 44
    case notFound = 45
    /// `on --config` with project rules that send requests to another
    /// remote or set headers, without the flag that allows it.
    case projectNeedsApproval = 47
    /// `restore` left some network services on Proxy Switch settings.
    case restoreIncomplete = 48
    case failure = 49
    /// `phone on` while routing is off.
    case phoneNeedsRouting = 46
    /// `phone on` without a private IPv4 address to listen on.
    case phoneNoNetwork = 50
    /// `phone on` on a port another process listens on.
    case phonePortInUse = 51
    /// `phone on` before the network's router could be read; try again soon.
    case phoneRouterUnreadable = 52
    /// `test`: no rule takes the request, because none matches it or its
    /// host never reaches the proxy. Not a failure of pxs: the answer was given.
    case testNotTaken = 53
    /// `test`: there is no telling which rule takes the request. A regex rule
    /// could not be run on the URL, so the proxy refuses it, or a rule takes
    /// only some GraphQL names and none was given.
    case testUndecidable = 54

    public static func of(_ kind: ControlErrorKind) -> CLIExitCode {
        switch kind {
        case .usage, .invalidRule, .ambiguousRule, .protocolError: .usage
        case .onboardingIncomplete, .certificateChanging: .onboardingIncomplete
        case .reachCheckFailed: .reachCheckFailed
        case .ruleConflict: .ruleConflict
        case .appUnreachable, .ownerAlreadyRunning, .shuttingDown: .appUnreachable
        case .restoreIncomplete: .restoreIncomplete
        case .changedSincePreview: .ruleConflict
        case .notFound: .notFound
        case .projectNeedsApproval: .projectNeedsApproval
        case .phoneNeedsRouting: .phoneNeedsRouting
        case .phoneNoNetwork: .phoneNoNetwork
        case .phonePortInUse: .phonePortInUse
        case .phoneRouterUnreadable: .phoneRouterUnreadable
        case .engineFailed, .systemProxyFailed, .systemProxyTimedOut, .settingsWriteFailed, .settingsUnavailable, .internalFailure: .failure
        }
    }
}

public enum CLICommand: Equatable, Sendable {
    /// Sent to the owner as it is.
    case request(ControlRequest)
    /// `test`, with `--config`'s project rules file read here and sent as text.
    case test(url: String, method: String?, preflight: Bool, graphQL: String? = nil, projectFile: String?)
    /// `on`, with the project rules file read here and sent as text, and
    /// the allowances its flags give.
    case on(projectFile: String?, allowed: Set<ProjectConsent> = [])
    /// `map` or `rules set` with a body file option: each file is read
    /// here, where its path means what the person typed, and goes to the
    /// owner as its option's text.
    case requestWithBodyFiles(ControlRequest, files: [BodyFile])
    /// A preview unless `apply` (`--yes`).
    case importRules(file: String, replace: Bool, apply: Bool)
    /// Through the owner when one runs, else straight on the system settings.
    case restore
    /// The hidden `host --foreground`: the Controller and socket without the app.
    case host(configDirectory: String?)
    /// Read here, not by the owner: it changes nothing and needs no app.
    case ports(all: Bool)
    case help
}

/// The options that give a rule a body, each as text or from a file. The
/// raw value is the socket argument both fill.
public enum BodyOption: String, CaseIterable, Sendable {
    case forcedBody, replaceRequestBody, replaceResponseBody

    public var flag: String {
        switch self {
        case .forcedBody: "--response-body"
        case .replaceRequestBody: "--replace-request-body"
        case .replaceResponseBody: "--replace-response-body"
        }
    }

    public var fileFlag: String { flag + "-file" }
    /// `rules set`'s flag that takes the body off.
    public var clearFlag: String { "--no-" + flag.dropFirst(2) }
}

/// A body option given as a file, read before the app is asked.
public struct BodyFile: Equatable, Sendable {
    public var option: BodyOption
    public var path: String

    public init(_ option: BodyOption, _ path: String) {
        self.option = option
        self.path = path
    }
}

extension RewriteList {
    /// The repeated `map` and `rules set` option that fills this list.
    var flag: String {
        switch self {
        case .dropHeaders: "--drop-header"
        case .dropResponseHeaders: "--drop-response-header"
        case .cookies: "--cookie"
        case .dropCookies: "--drop-cookie"
        case .responseCookies: "--response-cookie"
        case .dropResponseCookies: "--drop-response-cookie"
        }
    }

    /// `rules set`'s flag that empties the list, as "--no-drop-headers".
    var clearFlag: String { "--no-" + flag.dropFirst(2) + "s" }
}

public struct CLIInvocation: Equatable, Sendable {
    public var command: CLICommand
    public var json: Bool
}

public enum CLIParser {
    public static let usage = """
    usage: pxs map <pattern> <target> [--name N] [--note TEXT] [--strip] [--keep-host] [--rewrite-origin] [--header K=V ...]
                   [--cors] [--cache-off] [--response-header K=V ...] [--keep-addresses] [--delay MS] [--status CODE]
                   [--response-body TEXT | --response-body-file PATH] [--regex --host H ... [--strip-prefix /p]] [--group G]
                   [--method M ...] [--graphql NAME ...] [--drop-header N ...] [--cookie N=V ...] [--drop-cookie N ...]
                   [--replace-request-body TEXT | --replace-request-body-file PATH] [--drop-response-header N ...]
                   [--response-cookie 'SET-COOKIE VALUE' ...] [--drop-response-cookie N ...]
                   [--replace-response-body TEXT | --replace-response-body-file PATH]
           pxs unmap <pattern|name|id>
           pxs on [--config <project rules file> [--allow-remote] [--allow-headers] [--allow-body] [--allow-request-body]
                  [--allow-response-cookies]]
           pxs off | pxs status | pxs log [clear] | pxs doctor | pxs restore
           pxs rules list | enable <rule> | disable <rule> | move <rule> <position>
           pxs rules copy <rule> <pattern> [--name N] [--method M ...] [--graphql NAME ...]
           pxs rules set <rule> [--target T] [--name N | --no-name] [--note TEXT | --no-note] [--strip | --no-strip]
                                [--keep-host | --no-keep-host] [--rewrite-origin | --no-rewrite-origin] [--header K=V ... | --no-headers]
                                [--cors | --no-cors] [--cache-off | --no-cache-off] [--response-header K=V ... | --no-response-headers]
                                [--keep-addresses | --no-keep-addresses] [--delay MS | --no-delay] [--status CODE | --no-status]
                                [--response-body TEXT | --response-body-file PATH | --no-response-body] [--group G | --no-group]
                                [--method M ... | --no-method] [--graphql NAME ... | --no-graphql] [--drop-header N ... | --no-drop-headers]
                                [--cookie N=V ... | --no-cookies] [--drop-cookie N ... | --no-drop-cookies]
                                [--replace-request-body TEXT | --replace-request-body-file PATH | --no-replace-request-body]
                                [--drop-response-header N ... | --no-drop-response-headers]
                                [--response-cookie 'SET-COOKIE VALUE' ... | --no-response-cookies]
                                [--drop-response-cookie N ... | --no-drop-response-cookies]
                                [--replace-response-body TEXT | --replace-response-body-file PATH | --no-replace-response-body]
           pxs group list | use <group> | off <group>
           pxs phone on [--port N] | phone off | phone status
           pxs export [--omit-header-values] | pxs import <file> [--replace] [--yes]
           pxs ports [--all]
           pxs test <url> [--method M] [--graphql NAME] [--preflight] [--config <project rules file>]
    import only previews without --yes. every command takes --json. target: <port> | localhost:<port> | http(s)://origin | passthrough
    --cors answers CORS for pages on the rule hosts and localhost; --cache-off and --keep-addresses need a non-passthrough target,
    and on a passthrough rule --cors needs --status (with --no-status, add --no-cors)
    a non-passthrough rule points a Location naming its target back at the rule host and fixes cookies the browser would drop;
    --keep-addresses leaves both as the target sent them. a cookie set this way stays on the site after the rule is off
    --delay waits MS milliseconds (1-\(RuleBook.delayLimitMilliseconds)) before the target (a passthrough rule's real server) is asked; --status answers CODE with no body and never asks the target
    --status takes \(CLIParser.forcedStatusGrammar); with --cors a preflight from a rule-host or localhost page is still answered 204 at once,
    without it the preflight gets the --status too and the browser sends nothing after it
    --response-body answers the --status with this UTF-8 text (up to \(RuleBook.forcedBodyLimit) bytes, not with \(CLIParser.bodilessStatuses));
    its Content-Type is a --response-header Content-Type=… if given, else application/json for a JSON object or array and
    text/plain; charset=utf-8 for anything else. --no-status takes the body off too
    --drop-header and --drop-response-header take a header out of the request or the response. --cookie sets a request cookie (sent with
    that request only, never kept by the browser) and --drop-cookie takes one out; --response-cookie adds a Set-Cookie line, replacing the
    target's for that name, and --drop-response-cookie takes the target's lines for a name out. a cookie set by --response-cookie stays
    on the site after the rule is off and can overwrite a production cookie of the same name
    --replace-request-body sends this UTF-8 text in place of the browser's body, on \(CLIParser.requestBodyMethodList) requests only;
    --replace-response-body asks the target and gives the browser this text under the target's own status (not with --status, which
    never asks the target). each body is up to \(RuleBook.forcedBodyLimit) bytes. these options and --response-header work on passthrough rules too
    a project rules file needs --allow-remote for another server, --allow-headers for headers and cookies, --allow-body for a set or
    replaced response body, --allow-request-body for a replaced request body, --allow-response-cookies for --response-cookie
    --method limits the rule to these methods (\(CLIParser.methodList); repeat it or join with commas); other methods go on to the rules below.
    a CORS preflight is matched by the method it asks about. rules on one pattern may share it when their methods share none,
    or when --graphql tells them apart: no name in common, or names on only one of them
    --graphql limits the rule to requests for these GraphQL operation names (repeat it or join with commas; case counts), read from the
    body, or from the address of a GET or HEAD; other requests go on to the rules below. a batch, a file upload, a persisted query sent
    as a hash alone, a WebSocket and a CORS preflight have no name. a body over \(GraphQLOperation.bodyLimit) bytes that is a JSON object, or only
    spaces up to there, and a body with a Content-Encoding other than identity cannot be read for one and are refused, not sent. a new --graphql rule goes right above
    a rule on its pattern without --graphql, which would take its requests
    rules copy adds a rule with every setting of <rule> on another pattern (another regex for a regex rule), on or off as <rule> is;
    the copy has no name unless --name gives one, and a rule in its group already on that pattern is a conflict when they share a method
    and --graphql does not tell them apart;
    --method and --graphql give the copy its own methods and names, so it may keep the pattern
    import adds rules as map does; import --replace keeps the file's order. both name each rule with --graphql that the list keeps below
    a rule on its pattern without --graphql, which takes its requests first
    ports lists your processes' TCP ports reachable at localhost and started in a project folder; --all lists every one
    group use switches the group's rules on and every other group's rules off in one save; rules in no group stay as they are.
    group off switches only that group's rules off. a group name is up to \(RuleGroups.nameLimit) characters, without control characters
    test says which rule takes a request to <url> (GET unless --method; --preflight for the CORS preflight asking for it), where it goes
    and what the rule adds, and which rules match but are off, take other methods or GraphQL names, or sit below the
    one that takes it. it changes nothing and works with routing off; project rules count while on, or from --config. exit 0: a rule takes it, \(CLIExitCode.testNotTaken.rawValue): none does
    or its host never reaches the proxy, \(CLIExitCode.testUndecidable.rawValue): a regex rule could not be run on it, or it depends on a GraphQL name (give it with --graphql)
    phone on listens on this Mac's private LAN address (port \(PhoneLink.defaultPort) unless --port) while routing is on; a phone joins only
    by opening the QR code on the Mac's screen. it closes when routing turns off or the network changes
    """

    public static func parse(_ arguments: [String]) throws(ControlError) -> CLIInvocation {
        let json = arguments.contains("--json")
        let rest = arguments.filter { $0 != "--json" }
        guard let command = rest.first else { return CLIInvocation(command: .help, json: json) }
        let tail = Array(rest.dropFirst())
        return CLIInvocation(command: try parseCommand(command, tail), json: json)
    }

    private static func parseCommand(_ name: String, _ tail: [String]) throws(ControlError) -> CLICommand {
        switch name {
        case "help", "--help", "-h":
            _ = try Flags(tail, positional: 0)
            return .help
        case "log":
            guard tail.first == "clear" else {
                _ = try Flags(tail, positional: 0)
                return .request(ControlRequest(command: "log"))
            }
            _ = try Flags(Array(tail.dropFirst()), positional: 0)
            return .request(ControlRequest(command: "log.clear"))
        case "status", "off", "doctor":
            _ = try Flags(tail, positional: 0)
            return .request(ControlRequest(command: name))
        case "restore":
            _ = try Flags(tail, positional: 0)
            return .restore
        case "on":
            let flags = try Flags(tail, positional: 0, values: ["--config"], switches: Set(ProjectConsent.allCases.map(\.flag)))
            let file = flags.value("--config")
            let allowed = Set(ProjectConsent.allCases.filter { flags.has($0.flag) })
            if file == nil, !allowed.isEmpty {
                throw ControlError(.usage, ProjectConsent.allCases.map(\.flag).joined(separator: ", ") + " go with --config")
            }
            return .on(projectFile: file, allowed: allowed)
        case "map":
            let flags = try Flags(tail, positional: 2, values: Set(["--name", "--note", "--strip-prefix", "--delay", "--status", "--group"] + bodyFlags),
                                  repeated: Set(["--header", "--host", "--response-header", "--method", "--graphql"] + RewriteList.allCases.map(\.flag)),
                                  switches: ["--strip", "--keep-host", "--rewrite-origin", "--regex", "--cors", "--cache-off", "--keep-addresses"])
            var arguments: [String: JSONValue] = ["pattern": .string(flags.positionals[0]), "target": .string(flags.positionals[1])]
            if let methods = try methods(flags) { arguments["methods"] = methods }
            if let names = try graphQLOperations(flags) { arguments[ControlService.graphQLKey] = names }
            if let name = flags.value("--name") { arguments["name"] = .string(name) }
            if let note = flags.value("--note") { arguments["note"] = .string(note) }
            if let prefix = flags.value("--strip-prefix") { arguments["stripPrefix"] = .string(prefix) }
            if let group = flags.value("--group") { arguments["group"] = .string(group) }
            if flags.has("--strip") { arguments["strip"] = .bool(true) }
            if flags.has("--keep-host") { arguments["keepHost"] = .bool(true) }
            if flags.has("--rewrite-origin") { arguments["rewriteOrigin"] = .bool(true) }
            if flags.has("--regex") { arguments["regex"] = .bool(true) }
            if flags.has("--cors") { arguments["cors"] = .bool(true) }
            if flags.has("--cache-off") { arguments["cacheOff"] = .bool(true) }
            if flags.has("--keep-addresses") { arguments["keepResponseAddresses"] = .bool(true) }
            if let delay = flags.value("--delay") { arguments["delayMilliseconds"] = .int(try number("--delay", delay)) }
            if let status = flags.value("--status") { arguments["forcedStatus"] = .int(try number("--status", status)) }
            if !flags.all("--header").isEmpty { arguments["headers"] = .array(flags.all("--header").map(JSONValue.string)) }
            if !flags.all("--response-header").isEmpty {
                arguments["responseHeaders"] = .array(flags.all("--response-header").map(JSONValue.string))
            }
            if !flags.all("--host").isEmpty { arguments["hosts"] = .array(flags.all("--host").map(JSONValue.string)) }
            try rewriteLists(flags, into: &arguments, clearing: false)
            let files = try bodies(flags, into: &arguments, clearing: false)
            if arguments[BodyOption.forcedBody.rawValue] != nil || files.contains(where: { $0.option == .forcedBody }), flags.value("--status") == nil {
                throw ControlError(.usage, "--response-body and --response-body-file need --status")
            }
            try checkReplacedResponseBody(arguments, files)
            return withBodyFiles(ControlRequest(command: "map", arguments: arguments), files)
        case "unmap":
            let flags = try Flags(tail, positional: 1)
            return .request(ControlRequest(command: "unmap", arguments: ["rule": .string(flags.positionals[0])]))
        case "rules":
            return try parseRules(tail)
        case "group":
            return try parseGroup(tail)
        case "phone":
            return try parsePhone(tail)
        case "export":
            let flags = try Flags(tail, positional: 0, switches: ["--omit-header-values"])
            return .request(ControlRequest(command: "export", arguments: flags.has("--omit-header-values") ? ["omitHeaderValues": .bool(true)] : [:]))
        case "import":
            let flags = try Flags(tail, positional: 1, switches: ["--replace", "--yes"])
            return .importRules(file: flags.positionals[0], replace: flags.has("--replace"), apply: flags.has("--yes"))
        case "test":
            let flags = try Flags(tail, positional: 1, values: ["--method", "--graphql", "--config"], switches: ["--preflight"])
            // Checked here too, so a mistyped address is refused before the app is opened.
            _ = try ControlService.address(flags.positionals[0])
            _ = try ControlService.method(flags.value("--method"))
            if let name = flags.value("--graphql") { _ = try ControlService.graphQLOperation(name) }
            return .test(url: flags.positionals[0], method: flags.value("--method"), preflight: flags.has("--preflight"),
                         graphQL: flags.value("--graphql"), projectFile: flags.value("--config"))
        case "ports":
            let flags = try Flags(tail, positional: 0, switches: ["--all"])
            return .ports(all: flags.has("--all"))
        case "host":
            let flags = try Flags(tail, positional: 0, values: ["--config-dir"], switches: ["--foreground"])
            guard flags.has("--foreground") else { throw ControlError(.usage, "host runs only with --foreground") }
            return .host(configDirectory: flags.value("--config-dir"))
        default:
            throw ControlError(.usage, "unknown command: \(name)")
        }
    }

    /// What `--status` takes, from Core's own lists.
    static var forcedStatusGrammar: String {
        let ranges = RuleBook.forcedStatusRanges.map { "\($0.lowerBound)-\($0.upperBound)" }.joined(separator: " or ")
        let excluded = RuleBook.forcedStatusExcluded.sorted().map(String.init).joined(separator: ", ")
        let needs = RuleBook.forcedStatusRequiredHeaders.sorted { $0.key < $1.key }
            .map { "\($0.key) needs --response-header \($0.value)=…" }.joined(separator: ", ")
        return "\(ranges) but not \(excluded); \(needs)"
    }

    /// What `--method` takes, from Core's own list.
    static var methodList: String { RuleMethod.allCases.map(\.rawValue).joined(separator: ", ") }

    /// Every `--method` read by Core's reader and sent as Core writes them;
    /// nil when none was given. Refused here, before the app is asked.
    private static func methods(_ flags: Flags) throws(ControlError) -> JSONValue? {
        let given = flags.all("--method")
        guard !given.isEmpty else { return nil }
        switch RuleMethod.parse(given) {
        case .success(let methods): return .array(methods.sorted().map { .string($0.rawValue) })
        case .failure(let error): throw ControlService.methodError(error)
        }
    }

    /// Every `--graphql`, as `methods` reads every `--method`.
    private static func graphQLOperations(_ flags: Flags) throws(ControlError) -> JSONValue? {
        let given = flags.all("--graphql")
        guard !given.isEmpty else { return nil }
        switch GraphQLOperation.parse(given) {
        case .success(let names): return .array(names.sorted().map(JSONValue.string))
        case .failure(let error): throw ControlService.graphQLError(error)
        }
    }

    /// What `--response-body` may not go with, from Core's own list.
    static var bodilessStatuses: String {
        RuleBook.forcedStatusesWithoutBody.sorted().map(String.init).joined(separator: " or ")
    }

    /// What `--replace-request-body` is sent with, from Core's own list.
    static var requestBodyMethodList: String { RuleBook.requestBodyMethods.sorted().map(\.rawValue).joined(separator: ", ") }

    /// Every body option's text and file flag, each taking one value.
    private static let bodyFlags = BodyOption.allCases.flatMap { [$0.flag, $0.fileFlag] }

    /// Each body option's text into `arguments`, and its clear flag when
    /// `clearing` (`rules set`) allows it; returns the files, read later.
    private static func bodies(_ flags: Flags, into arguments: inout [String: JSONValue], clearing: Bool) throws(ControlError) -> [BodyFile] {
        var files: [BodyFile] = []
        for option in BodyOption.allCases {
            let clear = clearing && flags.has(option.clearFlag)
            guard [flags.value(option.flag) != nil, flags.value(option.fileFlag) != nil, clear].filter({ $0 }).count <= 1 else {
                throw ControlError(.usage, clearing ? "\(option.flag), \(option.fileFlag) and \(option.clearFlag) go one at a time"
                                                    : "\(option.flag) and \(option.fileFlag) go one at a time")
            }
            if let text = flags.value(option.flag) { arguments[option.rawValue] = .string(text) }
            if clear { arguments[ControlService.clearArgument(option.rawValue)] = .bool(true) }
            if let path = flags.value(option.fileFlag) { files.append(BodyFile(option, path)) }
        }
        return files
    }

    /// Each rewrite list's repeated flag into its socket argument, and its
    /// clear flag when `clearing` (`rules set`) allows it.
    private static func rewriteLists(_ flags: Flags, into arguments: inout [String: JSONValue], clearing: Bool) throws(ControlError) {
        for list in RewriteList.allCases {
            let given = flags.all(list.flag)
            let clear = clearing && flags.has(list.clearFlag)
            if clear, !given.isEmpty { throw ControlError(.usage, "\(list.flag) and \(list.clearFlag) together") }
            if !given.isEmpty { arguments[list.rawValue] = .array(given.map(JSONValue.string)) }
            if clear { arguments[ControlService.clearArgument(list.rawValue)] = .bool(true) }
        }
    }

    /// `--replace-response-body` beside `--status` in one command, refused
    /// before the app is asked by Core's own judgment of a rule holding both.
    private static func checkReplacedResponseBody(_ arguments: [String: JSONValue], _ files: [BodyFile]) throws(ControlError) {
        let body = arguments[BodyOption.replaceResponseBody.rawValue]?.string
            ?? files.first { $0.option == .replaceResponseBody }.map { _ in "file" }
        guard let body, let status = arguments["forcedStatus"]?.int else { return }
        let probe = Rule(id: "probe", match: .pattern("example.com", stripPath: false), target: .local(port: 3000),
                         forcedStatus: status, replaceResponseBody: body)
        if RuleBook.problems(in: ConfigFile(rules: [probe])).contains(where: { $0.reason == .responseBody(.withForcedStatus) }) {
            throw ControlError(.usage, "--replace-response-body asks the target and keeps its status, --status answers without asking it; give one")
        }
    }

    private static func withBodyFiles(_ request: ControlRequest, _ files: [BodyFile]) -> CLICommand {
        files.isEmpty ? .request(request) : .requestWithBodyFiles(request, files: files)
    }

    /// A whole number for `flag`; the range is Core's check, made where the rule is saved.
    private static func number(_ flag: String, _ text: String) throws(ControlError) -> Int {
        guard let value = Int(text) else { throw ControlError(.usage, "\(flag) takes a whole number", detail: .string(text)) }
        return value
    }

    private static func parseRules(_ tail: [String]) throws(ControlError) -> CLICommand {
        guard let sub = tail.first else { throw ControlError(.usage, "rules needs list, enable, disable, move, set or copy") }
        let rest = Array(tail.dropFirst())
        switch sub {
        case "list":
            _ = try Flags(rest, positional: 0)
            return .request(ControlRequest(command: "rules.list"))
        case "enable", "disable":
            let flags = try Flags(rest, positional: 1)
            return .request(ControlRequest(command: "rules." + sub, arguments: ["rule": .string(flags.positionals[0])]))
        case "move":
            let flags = try Flags(rest, positional: 2)
            guard let position = Int(flags.positionals[1]) else { throw ControlError(.usage, "position must be a number") }
            return .request(ControlRequest(command: "rules.move", arguments: ["rule": .string(flags.positionals[0]), "position": .int(position)]))
        case "copy":
            let flags = try Flags(rest, positional: 2, values: ["--name"], repeated: ["--method", "--graphql"])
            var arguments: [String: JSONValue] = ["rule": .string(flags.positionals[0]), "pattern": .string(flags.positionals[1])]
            if let name = flags.value("--name") { arguments["name"] = .string(name) }
            if let methods = try methods(flags) { arguments["methods"] = methods }
            if let names = try graphQLOperations(flags) { arguments[ControlService.graphQLKey] = names }
            return .request(ControlRequest(command: "rules.copy", arguments: arguments))
        case "set":
            let flags = try Flags(rest, positional: 1, values: Set(["--target", "--name", "--note", "--delay", "--status", "--group"] + bodyFlags),
                                  repeated: Set(["--header", "--response-header", "--method", "--graphql"] + RewriteList.allCases.map(\.flag)),
                                  switches: Set(RewriteList.allCases.map(\.clearFlag) + BodyOption.allCases.filter { $0 != .forcedBody }.map(\.clearFlag)
                                                + ["--no-method", "--no-graphql", "--no-name", "--no-note", "--strip", "--no-strip", "--keep-host", "--no-keep-host",
                                             "--rewrite-origin", "--no-rewrite-origin", "--no-headers", "--cors", "--no-cors",
                                             "--cache-off", "--no-cache-off", "--no-response-headers", "--keep-addresses", "--no-keep-addresses",
                                             "--no-delay", "--no-status", "--no-group", "--no-response-body"]))
            var arguments: [String: JSONValue] = ["rule": .string(flags.positionals[0])]
            if let target = flags.value("--target") { arguments["target"] = .string(target) }
            if let name = flags.value("--name") { arguments["name"] = .string(name) }
            if flags.has("--no-name") { arguments["clearName"] = .bool(true) }
            if let note = flags.value("--note") { arguments["note"] = .string(note) }
            if flags.has("--no-note") { arguments["clearNote"] = .bool(true) }
            if flags.value("--group") != nil, flags.has("--no-group") { throw ControlError(.usage, "--group and --no-group together") }
            if let group = flags.value("--group") { arguments["group"] = .string(group) }
            if flags.has("--no-group") { arguments["clearGroup"] = .bool(true) }
            if !flags.all("--method").isEmpty, flags.has("--no-method") { throw ControlError(.usage, "--method and --no-method together") }
            if let methods = try methods(flags) { arguments["methods"] = methods }
            if flags.has("--no-method") { arguments["clearMethods"] = .bool(true) }
            if !flags.all("--graphql").isEmpty, flags.has("--no-graphql") { throw ControlError(.usage, "--graphql and --no-graphql together") }
            if let names = try graphQLOperations(flags) { arguments[ControlService.graphQLKey] = names }
            if flags.has("--no-graphql") { arguments[ControlService.clearArgument(ControlService.graphQLKey)] = .bool(true) }
            for (on, off, key) in [("--strip", "--no-strip", "strip"), ("--keep-host", "--no-keep-host", "keepHost"),
                                   ("--rewrite-origin", "--no-rewrite-origin", "rewriteOrigin"), ("--cors", "--no-cors", "cors"),
                                   ("--cache-off", "--no-cache-off", "cacheOff"), ("--keep-addresses", "--no-keep-addresses", "keepResponseAddresses")] {
                if flags.has(on), flags.has(off) { throw ControlError(.usage, "\(on) and \(off) together") }
                if flags.has(on) { arguments[key] = .bool(true) }
                if flags.has(off) { arguments[key] = .bool(false) }
            }
            if !flags.all("--header").isEmpty { arguments["headers"] = .array(flags.all("--header").map(JSONValue.string)) }
            if flags.has("--no-headers") { arguments["clearHeaders"] = .bool(true) }
            if !flags.all("--response-header").isEmpty, flags.has("--no-response-headers") {
                throw ControlError(.usage, "--response-header and --no-response-headers together")
            }
            if !flags.all("--response-header").isEmpty {
                arguments["responseHeaders"] = .array(flags.all("--response-header").map(JSONValue.string))
            }
            if flags.has("--no-response-headers") { arguments["clearResponseHeaders"] = .bool(true) }
            for (flag, off, key, clear) in [("--delay", "--no-delay", "delayMilliseconds", "clearDelay"), ("--status", "--no-status", "forcedStatus", "clearForcedStatus")] {
                if flags.value(flag) != nil, flags.has(off) { throw ControlError(.usage, "\(flag) and \(off) together") }
                if let text = flags.value(flag) { arguments[key] = .int(try number(flag, text)) }
                if flags.has(off) { arguments[clear] = .bool(true) }
            }
            try rewriteLists(flags, into: &arguments, clearing: true)
            let files = try bodies(flags, into: &arguments, clearing: true)
            try checkReplacedResponseBody(arguments, files)
            return withBodyFiles(ControlRequest(command: "rules.set", arguments: arguments), files)
        default:
            throw ControlError(.usage, "unknown rules subcommand: \(sub)")
        }
    }

    private static func parsePhone(_ tail: [String]) throws(ControlError) -> CLICommand {
        guard let sub = tail.first else { throw ControlError(.usage, "phone needs on, off or status") }
        let rest = Array(tail.dropFirst())
        switch sub {
        case "on":
            let flags = try Flags(rest, positional: 0, values: ["--port"])
            var arguments: [String: JSONValue] = [:]
            if let text = flags.value("--port") {
                guard let port = Int(text), PhoneLink.allowedPorts.contains(port) else {
                    throw ControlError(.usage, "--port takes \(PhoneLink.allowedPorts.lowerBound)-\(PhoneLink.allowedPorts.upperBound)", detail: .string(text))
                }
                arguments["port"] = .int(port)
            }
            return .request(ControlRequest(command: "phone.on", arguments: arguments))
        case "off", "status":
            _ = try Flags(rest, positional: 0)
            return .request(ControlRequest(command: "phone." + sub))
        default:
            throw ControlError(.usage, "unknown phone subcommand: \(sub)")
        }
    }

    private static func parseGroup(_ tail: [String]) throws(ControlError) -> CLICommand {
        guard let sub = tail.first else { throw ControlError(.usage, "group needs list, use or off") }
        let rest = Array(tail.dropFirst())
        switch sub {
        case "list":
            _ = try Flags(rest, positional: 0)
            return .request(ControlRequest(command: "groups.list"))
        case "use", "off":
            let flags = try Flags(rest, positional: 1)
            return .request(ControlRequest(command: "groups." + sub, arguments: ["group": .string(flags.positionals[0])]))
        default:
            throw ControlError(.usage, "unknown group subcommand: \(sub)")
        }
    }
}

/// Flags and positionals of one command; anything not declared is a usage error.
struct Flags {
    private(set) var positionals: [String] = []
    private var values: [String: [String]] = [:]
    private var switches: Set<String> = []

    init(_ arguments: [String], positional: Int, values valueFlags: Set<String> = [], repeated: Set<String> = [],
         switches switchFlags: Set<String> = []) throws(ControlError) {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument.hasPrefix("--") {
                if switchFlags.contains(argument) {
                    guard switches.insert(argument).inserted else { throw ControlError(.usage, "\(argument) given twice") }
                    index += 1
                    continue
                }
                guard valueFlags.contains(argument) || repeated.contains(argument) else {
                    throw ControlError(.usage, "unknown option: \(argument)")
                }
                guard index + 1 < arguments.count else { throw ControlError(.usage, "\(argument) needs a value") }
                if valueFlags.contains(argument), values[argument] != nil { throw ControlError(.usage, "\(argument) given twice") }
                values[argument, default: []].append(arguments[index + 1])
                index += 2
                continue
            }
            positionals.append(argument)
            index += 1
        }
        guard positionals.count == positional else {
            throw ControlError(.usage, "expected \(positional) argument\(positional == 1 ? "" : "s"), got \(positionals.count)")
        }
    }

    func value(_ flag: String) -> String? { values[flag]?.first }
    func all(_ flag: String) -> [String] { values[flag] ?? [] }
    func has(_ flag: String) -> Bool { switches.contains(flag) }
}

/// What the CLI reaches. `production` builds the real one.
public struct CLIEnvironment: Sendable {
    public var send: @Sendable (ControlRequest) -> Result<ControlResponse, ControlClient.Failure>
    public var ownerIsListening: @Sendable () -> Bool
    /// Opens the app without a window; false when it could not be opened.
    public var launchApp: (@Sendable () async -> Bool)?
    public var clock: any ControlClock
    public var readFile: @Sendable (String) -> Result<Data, ControlError>
    /// Without an owner: put back what the record says, on the real system settings.
    public var restoreWithoutOwner: @Sendable () async -> Result<RestoreSummary, ControlError>
    public var runHost: @Sendable (String?) async -> Int32
    public var listeningPorts: any ListeningPorts
    public var out: @Sendable (String) -> Void
    public var err: @Sendable (String) -> Void

    public init(send: @escaping @Sendable (ControlRequest) -> Result<ControlResponse, ControlClient.Failure>,
                ownerIsListening: @escaping @Sendable () -> Bool, launchApp: (@Sendable () async -> Bool)?, clock: any ControlClock,
                readFile: @escaping @Sendable (String) -> Result<Data, ControlError>,
                restoreWithoutOwner: @escaping @Sendable () async -> Result<RestoreSummary, ControlError>,
                runHost: @escaping @Sendable (String?) async -> Int32, listeningPorts: any ListeningPorts,
                out: @escaping @Sendable (String) -> Void, err: @escaping @Sendable (String) -> Void) {
        self.send = send
        self.ownerIsListening = ownerIsListening
        self.launchApp = launchApp
        self.clock = clock
        self.readFile = readFile
        self.restoreWithoutOwner = restoreWithoutOwner
        self.runHost = runHost
        self.listeningPorts = listeningPorts
        self.out = out
        self.err = err
    }
}

public enum PXSCLI {
    public static func run(_ arguments: [String], environment: CLIEnvironment) async -> Int32 {
        let invocation: CLIInvocation
        do { invocation = try CLIParser.parse(arguments) } catch {
            return fail(error, json: arguments.contains("--json"), environment, usage: true)
        }
        let json = invocation.json
        let request: ControlRequest
        switch invocation.command {
        case .help:
            environment.out(CLIParser.usage)
            return CLIExitCode.ok.rawValue
        case .host(let directory):
            return await environment.runHost(directory)
        case .ports(let all):
            return ports(all: all, json: json, environment)
        case .restore:
            if environment.ownerIsListening() {
                request = ControlRequest(command: "restore")
            } else {
                switch await environment.restoreWithoutOwner() {
                case .success(let summary):
                    guard summary.isComplete else { return fail(RestoreSummary.restoreFailure(summary), json: json, environment) }
                    show(.object(["restore": summary.json, "owner": .bool(false)]), command: "restore", json: json, environment)
                    return CLIExitCode.ok.rawValue
                case .failure(let error):
                    return fail(error, json: json, environment)
                }
            }
        case .on(let file, let allowed):
            var arguments: [String: JSONValue] = [:]
            if let file {
                switch environment.readFile(file) {
                case .success(let data):
                    arguments["projectPath"] = .string(file)
                    arguments["projectContents"] = .string(String(decoding: data, as: UTF8.self))
                    for consent in allowed { arguments[consent.argument] = .bool(true) }
                case .failure(let error):
                    return fail(error, json: json, environment)
                }
            }
            request = ControlRequest(command: "on", arguments: arguments)
        case .importRules(let file, let replace, let apply):
            switch environment.readFile(file) {
            case .success(let data):
                var arguments: [String: JSONValue] = ["contents": .string(String(decoding: data, as: UTF8.self))]
                if replace { arguments["replace"] = .bool(true) }
                if apply { arguments["apply"] = .bool(true) }
                request = ControlRequest(command: "import", arguments: arguments)
            case .failure(let error):
                return fail(error, json: json, environment)
            }
        case .test(let url, let method, let preflight, let operation, let file):
            var arguments: [String: JSONValue] = ["url": .string(url)]
            if let method { arguments["method"] = .string(method) }
            if preflight { arguments["preflight"] = .bool(true) }
            if let operation { arguments["graphqlOperation"] = .string(operation) }
            if let file {
                switch environment.readFile(file) {
                case .success(let data):
                    arguments["projectPath"] = .string(file)
                    arguments["projectContents"] = .string(String(decoding: data, as: UTF8.self))
                case .failure(let error):
                    return fail(error, json: json, environment)
                }
            }
            request = ControlRequest(command: "test", arguments: arguments)
        case .request(let given):
            request = given
        case .requestWithBodyFiles(let given, let files):
            var arguments = given.arguments
            for file in files {
                switch bodyText(file, environment) {
                case .success(let text): arguments[file.option.rawValue] = .string(text)
                case .failure(let error): return fail(error, json: json, environment)
                }
            }
            request = ControlRequest(command: given.command, arguments: arguments)
        }

        if case .failure(let error) = await ensureOwner(environment) { return fail(error, json: json, environment) }
        switch environment.send(request) {
        case .failure(.noOwner):
            return fail(ControlError(.appUnreachable, "the Proxy Switch app is not running"), json: json, environment)
        case .failure(.failed(let reason)):
            return fail(ControlError(.appUnreachable, "the app did not answer", detail: .string(reason)), json: json, environment)
        case .success(.failure(let error)):
            return fail(error, json: json, environment)
        case .success(.success(let result)):
            if request.command == "test", result["verdict"]?.string.flatMap(AddressTest.Verdict.init(rawValue:)) == nil {
                return fail(ControlError(.protocolError, "the owner's test answer has no verdict"), json: json, environment)
            }
            // A preview is said only when the owner said nothing was applied.
            if request.command == "import", result["applied"]?.bool == nil {
                return fail(ControlError(.protocolError, "the owner's import answer has no applied field; nothing can be said about what changed"),
                            json: json, environment)
            }
            show(result, command: request.command, json: json, environment)
            if ["map", "rules.set"].contains(request.command), request.arguments[RewriteList.responseCookies.rawValue]?.array?.isEmpty == false {
                environment.err(responseCookieWarning)
            }
            if request.command == "import", result["conflicts"]?.array?.isEmpty == false { return CLIExitCode.ruleConflict.rawValue }
            if request.command == "test" {
                guard let verdict = result["verdict"]?.string.flatMap(AddressTest.Verdict.init(rawValue:)) else { return CLIExitCode.failure.rawValue }
                return testExitCode(verdict).rawValue
            }
            return CLIExitCode.ok.rawValue
        }
    }

    /// Said on stderr, with --json too, once a rule with --response-cookie is saved.
    static let responseCookieWarning = "pxs: warning: a cookie set by --response-cookie stays on the site after the rule is off"
        + " and can overwrite a production cookie of the same name"

    /// A body file's text. Refused before the app is asked when it is over
    /// Core's limit for one body or not UTF-8; the rest of Core's checks run
    /// where the rule is saved.
    static func bodyText(_ file: BodyFile, _ environment: CLIEnvironment) -> Result<String, ControlError> {
        let data: Data
        switch environment.readFile(file.path) {
        case .success(let read): data = read
        case .failure(let error): return .failure(error)
        }
        let flag = file.option.fileFlag
        guard data.count <= RuleBook.forcedBodyLimit else {
            return .failure(ControlError(.usage, "\(flag) is over \(RuleBook.forcedBodyLimit) bytes", detail: .string("\(file.path): \(data.count) bytes")))
        }
        guard let text = String(validating: data, as: UTF8.self) else {
            return .failure(ControlError(.usage, "\(flag) is not UTF-8 text", detail: .string(file.path)))
        }
        return .success(text)
    }

    /// Never opens the app. With an owner on the socket its status names the
    /// engine's port, left out, and the rules already sending to each port.
    private static func ports(all: Bool, json: Bool, _ environment: CLIEnvironment) -> Int32 {
        let sockets: [ListeningSocket]
        switch environment.listeningPorts.scan() {
        case .success(let found): sockets = found
        case .failure(.processListFailed(let code)):
            return fail(ControlError(.internalFailure, "the listening ports did not read", detail: .string("proc_listpids: \(String(cString: strerror(code)))")),
                        json: json, environment)
        }
        var status: JSONValue?
        var ownerSilent = false
        if environment.ownerIsListening() {
            if case .success(.success(let answer)) = environment.send(ControlRequest(command: "status")) { status = answer } else { ownerSilent = true }
        }
        let rules = (status.map { ($0["rules"]?.array ?? []) + ($0["projectRules"]?["rules"]?.array ?? []) } ?? []).compactMap { $0.decoded(as: Rule.self) }
        let enginePort = status?["engine"]?["port"]?.int
        let found = PortSuggestions.rank(sockets, enginePort: enginePort, rules: rules, scope: all ? .all : .suggested)
        if json {
            environment.out(JSONValue.object(["ports": .array(found.map(portJSON)), "rulesChecked": .bool(status != nil)]).pretty())
            return CLIExitCode.ok.rawValue
        }
        if ownerSilent { environment.err("pxs: the app did not answer; ports already in a rule are not marked") }
        if found.isEmpty {
            let hidden = all ? 0 : PortSuggestions.rank(sockets, enginePort: enginePort, rules: rules, scope: .all).count
            environment.out(hidden == 0 ? "no listening ports" : "no listening ports in a project folder; pxs ports --all lists \(hidden) more")
        } else {
            environment.out(found.map(portLine).joined(separator: "\n"))
        }
        return CLIExitCode.ok.rawValue
    }

    static func portJSON(_ port: PortSuggestion) -> JSONValue {
        .object([
            "port": .int(port.port), "pid": .int(Int(port.pid)), "process": .string(port.process),
            "folder": port.folder.map(JSONValue.string) ?? .null, "directory": port.directory.map(JSONValue.string) ?? .null,
            "localhost": .bool(port.reachableAsLocalhost), "rules": .array(port.ruleIDs.map(JSONValue.string)),
        ])
    }

    static func portLine(_ port: PortSuggestion) -> String {
        var line = "\(port.port) · \(port.process)"
        if let folder = port.folder { line += " · \(folder)" }
        if !port.ruleIDs.isEmpty { line += " · in rule " + port.ruleIDs.joined(separator: ", ") }
        if !port.reachableAsLocalhost { line += " · not reachable at localhost" }
        return line
    }

    private static func ensureOwner(_ environment: CLIEnvironment) async -> Result<Void, ControlError> {
        if environment.ownerIsListening() { return .success(()) }
        guard let launch = environment.launchApp else {
            return .failure(ControlError(.appUnreachable, "no owner on the socket, and opening the app is off for a custom settings folder"))
        }
        guard await launch() else {
            return .failure(ControlError(.appUnreachable, "the Proxy Switch app could not be opened", detail: .string(ControlConstants.appBundleID)))
        }
        let start = environment.clock.now()
        while environment.clock.now() - start < ControlConstants.appLaunchWait {
            if environment.ownerIsListening() { return .success(()) }
            try? await environment.clock.sleep(for: ControlConstants.appLaunchPoll)
        }
        return .failure(ControlError(.appUnreachable, "the app opened but its socket did not answer in time"))
    }

    private static func fail(_ error: ControlError, json: Bool, _ environment: CLIEnvironment, usage: Bool = false) -> Int32 {
        if json {
            environment.out(JSONValue.object(["error": JSONValue(encoding: error)]).pretty())
        } else {
            var text = "pxs: \(error.message)"
            if error.kind == .restoreIncomplete, let detail = error.detail {
                let remaining = (detail["remaining"]?.array ?? []).compactMap(\.string)
                if !remaining.isEmpty { text += "\n  still on Proxy Switch settings: " + remaining.joined(separator: ", ") }
                if let reason = detail["error"]?.string { text += "\n  " + reason }
                text += "\n  run pxs restore again; if it keeps failing, check System Settings > Network > Proxies"
            } else if error.kind == .projectNeedsApproval, let detail = error.detail {
                for consent in ProjectConsent.allCases {
                    for scope in detail[consent.detailKey]?.array ?? [] { text += "\n  \(consent.label): " + RuleScopeText.line(scope) }
                }
            } else if let detail = error.detail {
                text += "\n  " + (detail.string ?? detail.line())
            }
            if usage { text += "\n" + CLIParser.usage }
            environment.err(text)
        }
        return CLIExitCode.of(error.kind).rawValue
    }

    private static func show(_ result: JSONValue, command: String, json: Bool, _ environment: CLIEnvironment) {
        // With or without --json, stdout is the file alone and the warning goes to stderr.
        if command == "export" {
            environment.out(result["file"]?.string ?? "")
            if result["carriesHeaderValues"]?.bool == true {
                environment.err("pxs: the export holds request values (header and cookie values, request bodies); --omit-header-values leaves them out")
            }
            return
        }
        if json {
            environment.out(result.pretty())
            return
        }
        switch command {
        case "status", "off":
            environment.out(statusLine(result["status"] ?? result))
        case "doctor":
            environment.out(result.pretty() + (certificateExpiryLine(result["certificates"] ?? .null).map { "\n" + $0 } ?? ""))
        case "on":
            environment.out(statusLine(result))
            for scope in result["projectScopes"]?.array ?? [] { environment.out("project: " + RuleScopeText.line(scope)) }
        case "map":
            environment.out("\(result["outcome"]?.string ?? "") \(ruleLine(result["rule"])) · " + statusLine(result["status"] ?? .null))
        case "unmap":
            environment.out("removed \(ruleLine(result["removed"])) · " + statusLine(result["status"] ?? .null))
        case "rules.list":
            let rules = result["rules"]?.array ?? []
            var lines = rules.enumerated().map { "\($0.offset + 1). \(ruleLine($0.element))" + hitsText($0.element, result) }
            if lines.isEmpty { lines = ["no rules"] }
            // Off adds nothing: no counts on the rules already reads apart from "no hits yet".
            if result["hitsState"]?.string == "unreadable" { lines.append("hits: the engine's counts could not be read") }
            environment.out(lines.joined(separator: "\n"))
        case "rules.enable", "rules.disable", "rules.set":
            environment.out(ruleLine(result["rule"]))
        case "rules.copy":
            environment.out("added " + ruleLine(result["rule"]))
        case "groups.list":
            let groups = result["groups"]?.array ?? []
            environment.out(groups.isEmpty ? "no groups; pxs map --group or pxs rules set --group puts a rule in one" : groups.map(groupLine).joined(separator: "\n"))
        case "phone.on", "phone.off", "phone.status":
            environment.out(phoneLines(result))
        case "groups.use", "groups.off":
            let rules = result["rules"]?.array ?? []
            var lines = [groupLine(result["group"] ?? .null)]
            lines += rules.enumerated().filter { $0.element["group"]?.string != nil }.map { "\($0.offset + 1). \(ruleLine($0.element))" }
            environment.out(lines.joined(separator: "\n"))
        case "rules.move":
            environment.out((result["rules"]?.array ?? []).enumerated().map { "\($0.offset + 1). \(ruleLine($0.element))" }.joined(separator: "\n"))
        case "log":
            let requests = result["requests"]?.array ?? []
            environment.out(requests.isEmpty ? "no requests" : requests.map(logLine).joined(separator: "\n"))
        case "log.clear":
            environment.out("cleared the request log")
        case "test":
            environment.out(testText(result))
        case "import":
            environment.out(importText(result))
        case "restore":
            let restored = (result["restore"]?["restored"]?.array ?? []).compactMap(\.string)
            if result["restore"]?["outcome"]?.string == "nothingRecorded" {
                environment.out("nothing to restore")
            } else {
                environment.out(restored.isEmpty ? "nothing left on Proxy Switch settings" : "put back: " + restored.joined(separator: ", "))
            }
        default:
            environment.out(result.pretty())
        }
    }

    /// One request of `pxs log`, from the engine's request record JSON;
    /// what a rule did to the bodies follows, when it did anything. The
    /// GraphQL name stands where a rule line has it, when one was read.
    static func logLine(_ entry: JSONValue) -> String {
        let operation = entry["graphqlOperation"]?.string.map { $0 + " " } ?? ""
        var line = "\(entry["method"]?.string ?? "") \(operation)\(entry["url"]?.string ?? "") → \(entry["status"]?.int.map(String.init) ?? "-") (\(entry["kind"]?.string ?? ""))"
        if entry["requestBodyReplaced"]?.bool == true { line += " · request body replaced" }
        switch entry["responseBodyReplaced"]?.bool {
        case true?: line += " · response body replaced"
        case false?:
            let status = entry["responseBodyNotReplacedStatus"]?.int.map(String.init) ?? "-"
            line += " · response body not replaced: a \(status) carries none"
        case nil: break
        }
        return line
    }

    static func testExitCode(_ verdict: AddressTest.Verdict) -> CLIExitCode {
        switch verdict {
        case .taken: .ok
        case .noRule, .notRouted: .testNotTaken
        case .undecidable, .dependsOnGraphQLName: .testUndecidable
        }
    }

    /// The address test: the request, what happens to it, then each rule
    /// that matches its address and why it did not take it.
    static func testText(_ result: JSONValue) -> String {
        let url = result["url"]?.string ?? ""
        let host = URLComponents(string: url)?.host ?? url
        let method = result["method"]?.string ?? ""
        let operation = result["graphqlOperation"]?.string.map { $0 + " " } ?? ""
        var lines = [result["preflight"]?.bool == true ? "OPTIONS \(url) (CORS preflight for \(method))" : "\(method) \(operation)\(url)"]
        let rule = result["rule"].flatMap { $0 == .null ? nil : $0 }
        let sentTo = result["sentTo"]?.string
        switch result["verdict"]?.string.flatMap(AddressTest.Verdict.init(rawValue:)) {
        case .taken?:
            let answer = result["answer"] ?? .null
            lines.append("taken by " + testRuleText(rule))
            func reply(_ by: JSONValue?) -> String {
                switch by?["by"]?.string {
                case "proxy":
                    return "answered 204 by the proxy at once; the target is not asked"
                case "forced":
                    let body = answer["forcedBodyBytes"]?.int.map { " with a set body of \($0) bytes" } ?? " with no body"
                    return "answered \(by?["status"]?.int ?? 0)\(body) by the proxy; the target is not asked"
                default:
                    return "goes to " + (sentTo ?? "")
                }
            }
            // The proxy's own 204 does not wait, so the delay is said of the page that does.
            let answersAtOnce = answer["preflight"]?["ruleHostPage"]?["by"]?.string == "proxy"
            let adds = testAdds(answer, rule: rule, sentMethod: answer["sentMethod"]?.string, waits: !answersAtOnce)
            if let preflight = answer["preflight"], preflight != .null {
                let ruleHost = preflight["ruleHostPage"], other = preflight["otherPage"]
                if ruleHost == other {
                    lines.append("  " + reply(other))
                } else {
                    lines.append("  from a page on a rule host or localhost: " + reply(ruleHost))
                    let waits = answer["delayMilliseconds"]?.int.map { "; waits \($0)ms first" } ?? ""
                    lines.append("  from a page anywhere else: " + reply(other) + waits)
                }
                // Forced even for a rule-host page: the rule has no CORS, so the answer lacks
                // Access-Control-Allow-Origin and the preflight fails. A same-origin page sends
                // no preflight, hence "if".
                if ruleHost?["by"]?.string == "forced" {
                    lines.append("  if a page on another origin sends this preflight, the browser will not send the \(method) after it: add --cors")
                }
            } else if let status = answer["forcedStatus"]?.int {
                lines.append("  " + reply(.object(["by": .string("forced"), "status": .int(status)])))
            } else if answer["kind"]?.string == "passthrough" {
                lines.append((adds.isEmpty ? "  goes to its own host unchanged: " : "  goes to its own host: ") + (sentTo ?? url))
            } else {
                lines.append("  goes to " + (sentTo ?? ""))
            }
            if !adds.isEmpty { lines.append("  adds: " + adds.joined(separator: " · ")) }
        case .noRule?:
            lines.append("no rule takes it: it goes to its own host, " + (sentTo ?? url))
        case .notRouted?:
            lines.append("not routed: no rule that is on sends \(host) to the proxy, so the browser goes straight to the server")
            if let rule { lines.append("  \(testRuleText(rule)) matches it, but the request never reaches the proxy") }
        case .undecidable?:
            let why = result["undecidable"]?.string == "tooLong" ? "the URL is over \(RuleBook.regexInputLimit) bytes" : "the regex ran too long"
            lines.append("undecidable: \(testRuleText(rule))'s regex could not be run (\(why)); the proxy refuses the request")
        case .dependsOnGraphQLName?:
            let names = operationNames(rule).joined(separator: ", ")
            lines.append("depends on the GraphQL operation name: \(testRuleText(rule)) takes only \(names)")
            lines.append("  give the request's name with --graphql NAME; a request without one goes on to the rules below")
        case nil:
            break
        }
        let passed = result["passedOver"]?.array ?? []
        if !passed.isEmpty {
            lines.append("matches the address but did not take it:")
            for entry in passed {
                let why: String
                switch entry["reason"]?.string {
                case "disabled": why = "off"
                case "method": why = "takes only " + (entry["methods"]?.array ?? []).compactMap(\.string).joined(separator: ", ")
                case "graphql": why = "takes only GraphQL " + operationNames(entry["rule"]).joined(separator: ", ")
                default: why = "below " + testRuleText(entry["hiddenBy"], short: true) + ", which takes it first"
                }
                lines.append("  \(testRuleText(entry["rule"])): \(why)")
            }
        }
        if let path = result["projectRules"]?.string { lines.append("with project rules from " + path) }
        return lines.joined(separator: "\n")
    }

    /// What the taking rule does to this request and its answer, from the
    /// test's `answer`; names and sizes only, never a request value.
    /// `sentMethod`: the method of the request that reaches a server, nil
    /// when none does, so a body the rule would replace is not called kept.
    /// `waits`: the rule's delay is before every answer.
    static func testAdds(_ answer: JSONValue, rule: JSONValue?, sentMethod: String?, waits: Bool) -> [String] {
        let names = { (key: String) in (answer[key]?.array ?? []).compactMap(\.string) }
        var adds: [String] = []
        if !names("requestHeaderNames").isEmpty { adds.append("request headers " + names("requestHeaderNames").joined(separator: ", ") + " (values hidden)") }
        if !names("dropHeaderNames").isEmpty { adds.append("drops request headers " + names("dropHeaderNames").joined(separator: ", ")) }
        if !names("requestCookieNames").isEmpty {
            adds.append("request cookies " + names("requestCookieNames").joined(separator: ", ") + " (values hidden)")
        }
        if !names("dropCookieNames").isEmpty { adds.append("drops request cookies " + names("dropCookieNames").joined(separator: ", ")) }
        if let bytes = answer["requestBodyBytes"]?.int {
            adds.append("request body replaced with \(bytes) bytes")
        } else if let sentMethod, let body = rule?["requestBody"], body != .null {
            adds.append("request body kept: replaced only on \(CLIParser.requestBodyMethodList), not \(sentMethod)")
        }
        if answer["hostHeader"]?.string == "original" { adds.append("keeps Host") }
        if answer["rewritesOrigin"]?.bool == true { adds.append("rewrites Origin") }
        if answer["cors"]?.bool == true { adds.append("CORS for rule hosts and localhost") }
        if answer["cacheOff"]?.bool == true { adds.append("cache off") }
        if !names("responseHeaderNames").isEmpty { adds.append("response headers " + names("responseHeaderNames").joined(separator: ", ")) }
        if !names("dropResponseHeaderNames").isEmpty { adds.append("drops response headers " + names("dropResponseHeaderNames").joined(separator: ", ")) }
        if !names("responseCookieNames").isEmpty {
            adds.append("response cookies " + names("responseCookieNames").joined(separator: ", ") + " (they stay after the rule is off)")
        }
        if !names("dropResponseCookieNames").isEmpty { adds.append("drops response cookies " + names("dropResponseCookieNames").joined(separator: ", ")) }
        if let bytes = answer["responseBodyBytes"]?.int { adds.append("response body replaced with \(bytes) bytes") }
        if answer["keepsResponseAddresses"]?.bool == true { adds.append("keeps response addresses") }
        if waits, let delay = answer["delayMilliseconds"]?.int { adds.append("waits \(delay)ms") }
        return adds
    }

    /// The GraphQL names of a rule.
    private static func operationNames(_ value: JSONValue?) -> [String] {
        (value?[ControlService.graphQLKey]?.array ?? []).compactMap(\.string)
    }

    /// "rule 2 [api] app.example.com/api → localhost:3000", or "project rule 1 …"
    /// for one from the project file; `short` stops after the number and name.
    static func testRuleText(_ rule: JSONValue?, short: Bool = false) -> String {
        guard let rule, rule != .null else { return "" }
        var text = (rule["list"]?.string == AddressTestReport.List.project.rawValue ? "project rule " : "rule ")
            + String(rule["position"]?.int ?? 0)
        if let name = rule["name"]?.string { text += " [\(name)]" }
        if short { return text }
        let methods = (rule["methods"]?.array ?? []).compactMap(\.string)
        if !methods.isEmpty { text += " " + methods.joined(separator: ",") }
        if !operationNames(rule).isEmpty { text += " " + operationNames(rule).joined(separator: ",") }
        text += " " + (rule["regex"]?.bool == true ? "regex " : "") + (rule["match"]?.string ?? "")
        return text + " → " + (rule["target"]?.string ?? "")
    }

    /// Every rule the import adds, skips, holds back or removes, one line
    /// each; a preview says that nothing changed and how to apply it.
    static func importText(_ result: JSONValue) -> String {
        let applied = result["applied"]?.bool == true
        let list = { (key: String) in result[key]?.array ?? [] }
        var lines: [String] = []
        if !applied { lines.append("preview only, nothing changed; run again with --yes to apply") }
        let verb = applied ? ("added", "skipped", "removed") : ("would add", "would skip", "would remove")
        for scope in list("added") {
            let missing = (scope["missingRequestValues"]?.array ?? []).compactMap { $0.string.flatMap(MissingRequestValue.init(rawValue:)) }
            let needs = missing.isEmpty ? "" : " · needs " + RuleScopeText.missingValuesText(missing) + " before it can be on"
            lines.append("\(verb.0): " + RuleScopeText.line(scope) + needs)
        }
        for scope in list("duplicates") { lines.append("\(verb.1) (already there): " + RuleScopeText.line(scope)) }
        for conflict in list("conflicts") {
            lines.append("conflict (not added): " + RuleScopeText.line(conflict["incoming"] ?? .null)
                + " · clashes with " + RuleScopeText.line(conflict["existing"] ?? .null))
        }
        for scope in list("removed") { lines.append("\(verb.2) (--replace): " + RuleScopeText.line(scope)) }
        // Places in the list the import leads to.
        for entry in list("shadowed") {
            let by = testRuleText(entry["by"], short: true) + (entry["by"]?["regex"]?.bool == true ? " regex " : " ") + (entry["by"]?["match"]?.string ?? "")
            for rule in entry["rules"]?.array ?? [] {
                let methods = (rule["methods"]?.array ?? []).compactMap(\.string).joined(separator: ", ")
                lines.append("shadowed: \(testRuleText(rule, short: true))\(methods.isEmpty ? "" : " for " + methods) is below \(by), "
                    + "which has no GraphQL names and takes \(methods.isEmpty ? "its" : "those") requests first; pxs rules move changes the order")
            }
        }
        if result["shadowed"] == nil {
            lines.append("shadowed: not known, the app's answer left it out; a rule with GraphQL names may be below one that takes its requests first, "
                + "see pxs rules list")
        }
        lines.append("\(applied ? "" : "preview: ")added \(list("added").count), skipped \(list("duplicates").count) duplicates, \(list("conflicts").count) conflicts")
        return lines.joined(separator: "\n")
    }

    /// The doctor's certificate reading worded, when the CA is close to its end.
    static func certificateExpiryLine(_ certificates: JSONValue) -> String? {
        guard certificates["expiringSoon"]?.bool == true, let days = certificates["daysLeft"]?.int else { return nil }
        let when = days == 0 ? "within 24 hours" : days == 1 ? "in 1 day" : "in \(days) days"
        return "certificate expires \(when); make a new one with Renew in the Proxy Switch panel."
            + " Phones that trust it need the new one installed again"
    }

    static func statusLine(_ status: JSONValue) -> String {
        let power = status["power"]?.string ?? "unknown"
        let rules = status["rules"]?.array ?? []
        let enabled = rules.filter { $0["enabled"]?.bool == true }.count
        var line = "\(power) · \(enabled)/\(rules.count) rules on"
        if let hosts = status["engine"]?["hosts"]?.array, !hosts.isEmpty {
            line += " · " + hosts.compactMap(\.string).joined(separator: ", ")
        } else if power == PowerState.on.rawValue, status["engine"]?.object == nil {
            // On with no engine: no enabled rule sends anywhere yet.
            line += " · nothing routed"
        }
        if let project = status["projectRules"], let path = project["path"]?.string {
            let count = project["rules"]?.array?.count ?? 0
            line += "\nproject \(path): \(count) rule\(count == 1 ? "" : "s") in force until off"
        }
        if let message = status["problem"]?["message"]?.string { line += "\nproblem: " + message }
        if let issue = status["configIssue"]?["kind"]?.string { line += "\nsettings: " + issue }
        if let phone = status["phone"], phone != .null {
            let devices = phone["devices"]?.array?.count ?? 0
            line += "\nphone on · \(phone["pacURL"]?.string ?? "") · \(devices) device\(devices == 1 ? "" : "s")"
        }
        let groups = RuleGroups.groups(rules.compactMap { $0.decoded(as: Rule.self) })
        if !groups.isEmpty {
            line += "\ngroups: " + groups.map { "\($0.name) (\(groupStateText($0.state.rawValue)))" }.joined(separator: ", ")
        }
        return line
    }

    /// The phone connection, from the socket's phone JSON. The pairing QR
    /// code is never here: a phone joins from the Mac's screen.
    static func phoneLines(_ result: JSONValue) -> String {
        guard let phone = result["phone"], phone != .null else {
            switch result["phoneEnded"]?.string {
            case PhoneEnd.networkChanged.rawValue?: return "phone off: the network changed; pxs phone on opens it again"
            case PhoneEnd.routerUnreadable.rawValue?: return "phone off: this network's router could not be read; pxs phone on again in a moment"
            case PhoneEnd.reopenFailed.rawValue?: return "phone off: after a rule change the port could not be taken again"
            default: return "phone off"
            }
        }
        let devices = phone["deviceDetails"]?.array?.compactMap(deviceText) ?? phone["devices"]?.array?.compactMap(\.string) ?? []
        var lines = [phone["state"]?.string == PhoneStatus.State.waiting.rawValue
            ? "phone on · waiting: no rule routes anything, so nothing listens yet"
            : "phone on · \(phone["address"]?.string ?? ""):\(phone["port"]?.int ?? 0)"]
        lines.append("PAC URL (Wi-Fi proxy → Automatic): " + (phone["pacURL"]?.string ?? ""))
        lines.append(devices.isEmpty ? "no devices yet; open Settings → Phone in the Proxy Switch panel and scan the QR code"
            : "devices: " + devices.joined(separator: ", "))
        return lines.joined(separator: "\n")
    }

    /// "Android (Pixel 8) · 192.168.0.47" from one of the phone JSON's
    /// `deviceDetails`, or the address alone when its kind is not known.
    static func deviceText(_ detail: JSONValue) -> String? {
        guard let address = detail["address"]?.string else { return nil }
        guard let kind = detail["kind"]?.string.flatMap(PhoneDeviceLabel.Kind.init(rawValue:)),
              let name = PhoneDeviceLabel(kind: kind, model: detail["model"]?.string).name
        else { return address }
        return name + " · " + address
    }

    /// "staging · on · 3 rules", from the socket's group JSON.
    static func groupLine(_ group: JSONValue) -> String {
        let count = group["rules"]?.int ?? 0
        let enabled = group["enabled"]?.int ?? 0
        var line = "\(group["name"]?.string ?? "") · \(groupStateText(group["state"]?.string ?? "")) · \(count) rule\(count == 1 ? "" : "s")"
        if group["state"]?.string == RuleGroups.State.partial.rawValue { line += ", \(enabled) on" }
        return line
    }

    static func groupStateText(_ state: String) -> String {
        switch RuleGroups.State(rawValue: state) {
        case .on: "on"
        case .partial: "partly on"
        case .off: "off"
        case nil: state
        }
    }

    /// " · 12 hits, last 2026-12-16T03:00:00Z", or " · no hits yet" for an
    /// enabled rule, while counting; nothing while routing is off or the
    /// counts did not read.
    static func hitsText(_ rule: JSONValue, _ result: JSONValue) -> String {
        guard let id = rule["id"]?.string, let hit = result["hits"]?[id] else { return "" }
        guard let count = hit["count"]?.int, count > 0 else { return rule["enabled"]?.bool == true ? " · no hits yet" : "" }
        return " · \(count) \(count == 1 ? "hit" : "hits")" + (hit["lastAt"]?.string.map { ", last " + $0 } ?? "")
    }

    static func ruleLine(_ rule: JSONValue?) -> String {
        guard let rule else { return "" }
        let match: String
        switch rule["match"]?["kind"]?.string {
        case "regex": match = "regex " + (rule["match"]?["regex"]?.string ?? "")
        default: match = rule["match"]?["pattern"]?.string ?? ""
        }
        let target: String
        switch rule["target"]?["kind"]?.string {
        case "local": target = "localhost:\(rule["target"]?["port"]?.int ?? 0)"
        case "remote": target = rule["target"]?["url"]?.string ?? ""
        default: target = "passthrough"
        }
        let methods = (rule["methods"]?.array ?? []).compactMap(\.string)
        let method = [methods, operationNames(rule)].filter { !$0.isEmpty }.map { $0.joined(separator: ",") + " " }.joined()
        let state = rule["enabled"]?.bool == true ? "on" : "off"
        let name = rule["name"]?.string.map { " [\($0)]" } ?? ""
        let note = rule["note"]?.string.map { " \"\($0)\"" } ?? ""
        let group = rule["group"]?.string.map { " · group \($0)" } ?? ""
        var response: [String] = []
        if rule["cors"]?.bool == true { response.append("cors") }
        if rule["cacheOff"]?.bool == true { response.append("cache off") }
        if rule["keepResponseAddresses"]?.bool == true { response.append("keeps response addresses") }
        if let delay = rule["delayMilliseconds"]?.int { response.append("waits \(delay)ms") }
        if let status = rule["forcedStatus"]?.int { response.append("answers \(status) without the target") }
        if let body = rule["forcedBody"]?.string { response.append("with a set body of \(body.utf8.count) bytes") }
        let headers = (rule["responseHeaders"]?.array ?? []).compactMap { $0["name"]?.string }
        if !headers.isEmpty { response.append("response headers " + headers.joined(separator: ", ")) }
        if let decoded = rule.decoded(as: Rule.self) { response += RuleScopeText.rewriteDetails(RuleScopeText.json(decoded)) }
        let options = response.map { " · " + $0 }.joined()
        return "\(method)\(match) → \(target) (\(state))\(name)\(group)\(note)\(options)"
    }
}
