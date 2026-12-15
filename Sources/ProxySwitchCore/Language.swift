import Foundation

/// The language people read the app, the engine's error page and the
/// notifications in. Korean when the first preferred language of the Mac is
/// Korean, English otherwise.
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

    /// Read once per process; a language change shows after a relaunch.
    public static let system = Language(preferredLanguages: Locale.preferredLanguages)

    /// The language words are picked in. Everything reads it here; tests and
    /// render-states bind another with `Language.$current.withValue`, which
    /// holds for that task only, so tests running side by side keep theirs.
    @TaskLocal public static var current: Language = .system

    /// One sentence, Korean first: both are always written together.
    public func text(_ korean: String, _ english: String) -> String {
        switch self {
        case .korean: korean
        case .english: english
        }
    }
}
