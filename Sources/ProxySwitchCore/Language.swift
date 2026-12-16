import Foundation
import Synchronization

/// The language people read the app, the engine's pages and the
/// notifications in. The settings file may pick one (`LanguageChoice`);
/// otherwise Korean when the first preferred language of the Mac is Korean,
/// English otherwise.
///
/// Words live in code, Korean and English side by side (`text(_:_:)`), not in
/// .lproj resources: the bundle is put together by scripts/bundle.sh from
/// bare SwiftPM executables, and pxs also runs through links outside it,
/// where a resource bundle would not be found.
public enum Language: String, CaseIterable, Sendable {
    case korean = "ko"
    case english = "en"

    /// Reads only the first entry: a Korean second choice still gets English.
    public init(preferredLanguages: [String]) {
        let first = preferredLanguages.first.map { Locale.Language(identifier: $0).languageCode?.identifier }
        self = first == "ko" ? .korean : .english
    }

    /// Read once per process; a change in System Settings shows after a relaunch.
    public static let system = Language(preferredLanguages: Locale.preferredLanguages)

    /// The settings' pick for this whole process, nil to follow the system.
    /// The app sets it from the Controller's status, the engine from the rules
    /// file it loads, so a change shows without a relaunch.
    private static let chosen = Mutex<Language?>(nil)

    public static func follow(_ choice: LanguageChoice) {
        chosen.withLock { $0 = choice.language }
    }

    /// Binds a language for one task only, ahead of the settings' pick:
    /// tests and the render tools use `Language.$bound.withValue`, so tests
    /// running side by side keep theirs.
    @TaskLocal public static var bound: Language?

    /// The language words are picked in. Everything reads it here.
    public static var current: Language {
        resolve(bound: bound, chosen: chosen.withLock { $0 }, system: system)
    }

    static func resolve(bound: Language?, chosen: Language?, system: Language) -> Language {
        bound ?? chosen ?? system
    }

    /// One sentence, Korean first: both are always written together.
    public func text(_ korean: String, _ english: String) -> String {
        switch self {
        case .korean: korean
        case .english: english
        }
    }
}

/// What the settings file says about the language: follow the Mac, or one
/// of the two languages whatever the Mac says.
public enum LanguageChoice: String, CaseIterable, Sendable {
    case system
    case korean = "ko"
    case english = "en"

    public var language: Language? {
        switch self {
        case .system: nil
        case .korean: .korean
        case .english: .english
        }
    }
}
