import Foundation
import Testing
@testable import ProxySwitchCore

@Suite struct ConfigFileTests {
    static let sample = """
    {
      "version": 1,
      "rules": [
        {
          "id": "studio-login",
          "name": "Studio login stays",
          "note": "로그인만 실서버",
          "enabled": true,
          "source": "cli",
          "match": { "kind": "pattern", "pattern": "acme.test/sample-app/login", "stripPath": false },
          "target": { "kind": "passthrough" },
          "keepHost": false,
          "rewriteOrigin": false,
          "headers": []
        },
        {
          "id": "gateway",
          "enabled": false,
          "match": { "kind": "regex", "regex": "^https://api\\\\.test/v1(/.*)?$", "hosts": ["api.test", "*.api.test"], "stripPrefix": "/v1" },
          "target": { "kind": "remote", "url": "https://staging.api.test" },
          "keepHost": true,
          "rewriteOrigin": true,
          "headers": [ { "name": "X-Debug", "value": "1" }, { "name": "Authorization", "value": null } ]
        },
        {
          "id": "local",
          "enabled": true,
          "match": { "kind": "pattern", "pattern": "*.acme.test/_/magnet" },
          "target": { "kind": "local", "port": 5173 }
        }
      ]
    }
    """

    static let expected = ConfigFile(rules: [
        Rule(id: "studio-login", name: "Studio login stays", note: "로그인만 실서버", enabled: true, source: .cli,
             match: .pattern("acme.test/sample-app/login", stripPath: false), target: .passthrough),
        Rule(id: "gateway", enabled: false, source: .app,
             match: .regex(#"^https://api\.test/v1(/.*)?$"#, hosts: ["api.test", "*.api.test"], stripPrefix: "/v1"),
             target: .remote("https://staging.api.test"), keepHost: true, rewriteOrigin: true,
             headers: [HeaderSetting(name: "X-Debug", value: "1"), HeaderSetting(name: "Authorization", value: nil)]),
        Rule(id: "local", match: .pattern("*.acme.test/_/magnet", stripPath: false), target: .local(port: 5173)),
    ])

    func parse(_ text: String) throws(ConfigFileError) -> ConfigFile {
        try ConfigFile.parse(Data(text.utf8))
    }

    @Test func readsTheWrittenFormat() throws {
        #expect(try parse(Self.sample) == Self.expected)
    }

    @Test func theLanguageIsWrittenOnlyWhenPicked() throws {
        #expect(try parse(Self.sample).language == .system)
        #expect(!String(decoding: Self.expected.encoded(), as: UTF8.self).contains("language"))
        let picked = ConfigFile(rules: Self.expected.rules, language: .english)
        #expect(String(decoding: picked.encoded(), as: UTF8.self).contains(#""language" : "en""#))
        #expect(try ConfigFile.parse(picked.encoded()) == picked)
        #expect(picked.replacing(rules: []).language == .english)
    }

    @Test func anUnknownLanguageIsRefused() {
        #expect(throws: ConfigFileError.unknownValue(at: "language", value: "fr")) {
            try parse(#"{"version": 1, "rules": [], "language": "fr"}"#)
        }
    }

    @Test func writesWhatItReads() throws {
        #expect(try ConfigFile.parse(Self.expected.encoded()) == Self.expected)
    }

    @Test func writesTheAgreedFieldNames() throws {
        let object = try #require(try JSONSerialization.jsonObject(with: Self.expected.encoded()) as? [String: Any])
        #expect(Set(object.keys) == ["version", "rules"])
        #expect(object["version"] as? Int == 1)
        let rules = try #require(object["rules"] as? [[String: Any]])
        #expect(Set(rules[0].keys) == ["id", "name", "note", "enabled", "source", "match", "target", "keepHost", "rewriteOrigin", "headers"])
        #expect(Set(rules[2].keys) == ["id", "enabled", "source", "match", "target", "keepHost", "rewriteOrigin", "headers"])
        #expect(rules[2]["source"] as? String == "app")
        #expect(Set(try #require(rules[1]["match"] as? [String: Any]).keys) == ["kind", "regex", "hosts", "stripPrefix"])
        #expect(Set(try #require(rules[0]["match"] as? [String: Any]).keys) == ["kind", "pattern", "stripPath"])
        #expect(Set(try #require(rules[1]["target"] as? [String: Any]).keys) == ["kind", "url"])
        #expect(Set(try #require(rules[2]["target"] as? [String: Any]).keys) == ["kind", "port"])
        let headers = try #require(rules[1]["headers"] as? [[String: Any]])
        #expect(headers[1]["value"] is NSNull)
    }

    func oneRule(_ body: String) -> String {
        #"{"version": 1, "rules": [{"id": "a", \#(body)}]}"#
    }

    static let fine = #""enabled": true, "match": {"kind": "pattern", "pattern": "a.test"}, "target": {"kind": "local", "port": 3000}"#

    @Test func refusesValuesOutsideAFixedSet() {
        #expect(throws: ConfigFileError.unknownValue(at: "rules[0].target.kind", value: "proxy")) {
            try parse(oneRule(#""enabled": true, "match": {"kind": "pattern", "pattern": "a.test"}, "target": {"kind": "proxy"}"#))
        }
        #expect(throws: ConfigFileError.unknownValue(at: "rules[0].match.kind", value: "glob")) {
            try parse(oneRule(#""enabled": true, "match": {"kind": "glob", "pattern": "a.test"}, "target": {"kind": "passthrough"}"#))
        }
        #expect(throws: ConfigFileError.unknownValue(at: "rules[0].source", value: "robot")) {
            try parse(oneRule(#""source": "robot", "# + Self.fine))
        }
    }

    @Test func tellsTheKindsOfBrokenFileApart() {
        #expect(throws: ConfigFileError.notJSON) { try parse("{not json") }
        #expect(throws: ConfigFileError.unsupportedVersion(2)) { try parse(#"{"version": 2, "rules": []}"#) }
        #expect(throws: ConfigFileError.missingField(at: "version")) { try parse(#"{"rules": []}"#) }
        #expect(throws: ConfigFileError.missingField(at: "rules[0].enabled")) {
            try parse(oneRule(#""match": {"kind": "pattern", "pattern": "a.test"}, "target": {"kind": "passthrough"}"#))
        }
        #expect(throws: ConfigFileError.wrongType(at: "rules[0].enabled")) {
            try parse(oneRule(#""enabled": "yes", "match": {"kind": "pattern", "pattern": "a.test"}, "target": {"kind": "passthrough"}"#))
        }
        #expect(throws: ConfigFileError.missingField(at: "rules[0].headers[0].value")) {
            try parse(oneRule(Self.fine + #", "headers": [{"name": "X-A"}]"#))
        }
    }

    @Test func leftOutOptionsTakeTheirDefaults() throws {
        let config = try parse(oneRule(Self.fine))
        #expect(config.rules == [Rule(id: "a", source: .app, match: .pattern("a.test", stripPath: false), target: .local(port: 3000),
                                      keepHost: false, rewriteOrigin: false, headers: [])])
    }
}
