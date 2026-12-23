import Foundation
import ProxySwitchApplication
import ProxySwitchCore

/// What an import would do, shown before it does it. Each line is read from
/// `RuleScope`, the summary `pxs import` prints too: the hosts a rule takes
/// over and where it sends them are what a received file is judged by.
public struct ImportPreview: Equatable, Sendable {
    public struct Line: Identifiable, Equatable, Sendable {
        public let id: String
        /// The pattern or regex as written.
        public let pattern: String
        public let isRegex: Bool
        /// Every host the rule intercepts, wildcards marked.
        public let hosts: [RuleScope.Host]
        public let target: String
        /// The target is another server, not this Mac or the real one.
        public let targetIsOtherRemote: Bool
        /// Names only; values stay out of the preview.
        public let headerNames: [String]
        /// Names only, like `headerNames`, so both header lines read alike.
        public let responseHeaderNames: [String]
        /// Request options (Host, Origin, path) then response options (CORS,
        /// caching) that are on, in words, then the rewrites (names and sizes,
        /// request cookie values hidden), then the group.
        public let options: [String]
        public let enabled: Bool
        public let note: String?
        /// The rule already in the list it clashes with.
        public let currentTarget: String?
    }

    public let additions: [Line]
    public let skipped: [Line]
    public let conflicts: [Line]
    /// `ImportPlan.shadowed` in words, a line for each, numbered as in the
    /// list after the import. Rules already in the list are told too.
    public let shadowed: [String]
    /// How many rules those lines are about: one below two others has two.
    public let shadowedRules: Int

    public var canImport: Bool { !additions.isEmpty }

    public init(plan: ImportPlan) {
        let needValues = Set(plan.needHeaderValues)
        additions = plan.additions.map { rule in
            Self.line(rule, note: needValues.contains(rule.id) ? Copy.importNeedsValues(rule.missingRequestValues) : nil, current: nil)
        }
        skipped = plan.duplicates.map { Self.line($0, note: nil, current: nil) }
        conflicts = plan.conflicts.map { conflict in
            let note = conflict.reason == .nameTaken ? Copy.importConflictName : Copy.importConflictSameMatch
            return Self.line(conflict.incoming, note: note, current: RuleRows.targetText(conflict.existing.target))
        }
        shadowed = plan.shadowed.map {
            Copy.importShadowed(Copy.numberedRule($0.rule, position: $0.index + 1), by: Copy.numberedRule($0.by, position: $0.byIndex + 1),
                                methods: $0.methods.map(RuleMethod.text))
        }
        shadowedRules = Set(plan.shadowed.map(\.index)).count
    }

    /// Reads the file with the settings parser and Core's import judgment,
    /// against the rules in the list now. The import itself judges again.
    public static func make(data: Data, current: [Rule]) -> Result<ImportPreview, ImportPreviewFailure> {
        do throws(ConfigFileError) {
            let plan = try ImportPlan.make(importing: data, into: current, mode: .append, newID: { "preview-" + UUID().uuidString })
            return .success(ImportPreview(plan: plan))
        } catch {
            return .failure(ImportPreviewFailure(message: Copy.importUnreadable(String(describing: error))))
        }
    }

    private static func line(_ rule: Rule, note: String?, current: String?) -> Line {
        let scope = RuleScope(rule)
        var options: [String] = []
        if let methods = scope.methods { options.append(Copy.methodsPhrase(RuleMethod.text(methods))) }
        if let names = scope.graphQLOperations { options.append(Copy.graphQLPhrase(GraphQLOperation.text(names))) }
        if scope.keepHost { options.append(Copy.keepHost) }
        if scope.rewriteOrigin { options.append(Copy.importRewritesOrigin) }
        if let strip = scope.stripPath { options.append(Copy.importStrips(strip)) }
        if scope.cors { options.append(Copy.importAllowsCors) }
        if scope.cacheOff { options.append(Copy.importDisablesCache) }
        if scope.keepResponseAddresses { options.append(Copy.importKeepsResponseAddresses) }
        if let status = scope.forcedStatus { options.append(Copy.importForcesStatus(status)) }
        if let delay = scope.delayMilliseconds { options.append(Copy.importDelays(delay)) }
        if let bytes = scope.forcedBodyBytes { options.append(Copy.importSetsBody(bytes)) }
        if !scope.dropHeaderNames.isEmpty { options.append(Copy.importDropsHeaders(scope.dropHeaderNames)) }
        if !rule.cookies.isEmpty {
            let held = rule.cookies.filter { $0.value != nil }.map(\.name)
            let leftOut = rule.cookies.filter { $0.value == nil }.map(\.name)
            options.append(Copy.importSetsCookies(held: held, leftOut: leftOut))
        }
        if !scope.dropCookieNames.isEmpty { options.append(Copy.importDropsCookies(scope.dropCookieNames)) }
        if let body = scope.requestBody { options.append(Copy.importReplacesRequestBody(body)) }
        if !scope.dropResponseHeaderNames.isEmpty { options.append(Copy.importDropsResponseHeaders(scope.dropResponseHeaderNames)) }
        if !scope.responseCookieNames.isEmpty { options.append(Copy.importSetsResponseCookies(scope.responseCookieNames)) }
        if !scope.dropResponseCookieNames.isEmpty { options.append(Copy.importDropsResponseCookies(scope.dropResponseCookieNames)) }
        if let bytes = scope.responseBodyBytes { options.append(Copy.importReplacesResponseBody(bytes)) }
        if let group = scope.group { options.append(Copy.importGroup(group)) }
        return Line(id: rule.id + "-" + UUID().uuidString, pattern: scope.match, isRegex: scope.isRegex, hosts: scope.hosts,
                    target: RuleRows.targetText(scope.target), targetIsOtherRemote: scope.sendsToOtherRemote, headerNames: scope.headerNames,
                    responseHeaderNames: scope.responseHeaderNames, options: options, enabled: scope.enabled, note: note, currentTarget: current)
    }
}

public struct ImportPreviewFailure: Error, Equatable, Sendable {
    public let message: String
}

/// Whether an export goes to the save panel or shows the header warning first.
public enum ExportDecision: Equatable, Sendable {
    case save
    case warnFirst

    /// `carriesHeaderValues`: what the Controller said about the data it
    /// returned. `warned`: the person chose after seeing the warning.
    public static func decide(carriesHeaderValues: Bool, omitted: Bool, warned: Bool) -> ExportDecision {
        carriesHeaderValues && !omitted && !warned ? .warnFirst : .save
    }
}
