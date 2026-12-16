import Foundation
import ProxySwitchCore
import Testing
@testable import ProxySwitchApplication

/// The language picked in Settings lives in the settings file, reaches the
/// engine through its rules file, and survives every rule edit.
@Suite struct LanguageSettingTests {
    @Test func aPickedLanguageIsSavedForTheEngineAndKeptThroughRuleEdits() async throws {
        let rig = Rig()
        _ = await rig.controller.start()
        let (rule, _, _) = try await rig.controller.map(mapRequest("app.example.com", "3000")).get()
        try await rig.controller.setLanguage(.english).get()
        #expect(await rig.controller.status().language == .english)
        #expect(try ConfigFile.parse(try rig.fs.read(rig.paths.settings)).language == .english)
        #expect(try ConfigFile.parse(try rig.fs.read(rig.paths.engineRules)).language == .english)

        _ = try await rig.controller.add(localRule("b", "b.example.com")).get()
        #expect(try ConfigFile.parse(try rig.fs.read(rig.paths.engineRules)).language == .english)
        _ = try await rig.controller.setEnabled(rule.id, false).get()
        _ = try await rig.controller.move("b", to: 1).get()
        _ = try await rig.controller.unmap("b").get()
        #expect(try ConfigFile.parse(try rig.fs.read(rig.paths.settings)).language == .english)
        #expect(await rig.controller.status().language == .english)
    }

    @Test func aLanguageWrittenInTheFileIsFollowedAndAnUnknownOneIsRefused() async throws {
        let rig = Rig()
        rig.fs.files.with { $0[rig.paths.settings] = ConfigFile(rules: [], language: .korean).encoded() }
        _ = await rig.controller.start()
        #expect(await rig.controller.status().language == .korean)

        rig.fs.put(rig.paths.settings, #"{"version": 1, "rules": [], "language": "en"}"#)
        await rig.controller.settingsFileChanged()
        #expect(await rig.controller.status().language == .english)

        // The settings file's rule for a value outside a field's set: the
        // edit is refused and the language in use stays.
        rig.fs.put(rig.paths.settings, #"{"version": 1, "rules": [], "language": "fr"}"#)
        await rig.controller.settingsFileChanged()
        let status = await rig.controller.status()
        #expect(status.language == .english)
        #expect(status.configIssue?.kind == .rejectedEdit)
    }
}
