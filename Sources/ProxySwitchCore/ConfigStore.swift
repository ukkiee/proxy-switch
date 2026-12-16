import Foundation

/// What reading the settings file found. The three failures stay apart: a
/// missing file is a first run, an unreadable one may be fine again later,
/// and an invalid one needs a person.
public enum ConfigRead: Equatable, Sendable {
    case loaded(ConfigFile)
    case missing
    case unreadable(FileReadFailure)
    case invalid(ConfigFileError)
}

public enum ConfigSaveError: Error, Equatable, Sendable {
    /// Nothing was written.
    case invalidRules([RuleProblem])
    /// The old file is untouched.
    case writeFailed(FileWriteFailure)
}

/// How the app starts on its settings.
public struct ConfigStartup: Equatable, Sendable {
    public let config: ConfigFile
    public let outcome: Outcome

    public enum Outcome: Equatable, Sendable {
        case loaded
        /// No file yet: the defaults, nothing written.
        case missing
        /// The file did not read and now sits at `movedTo` (`ConfigStore.badPath`
        /// or, when that is taken, a numbered name beside it), its bytes as
        /// they were; the defaults are in use.
        case setAside(because: ConfigRead, movedTo: String)
        /// The file did not read and could not be moved, so it is still at
        /// `ConfigStore.path`. The defaults are in use, and a save would write
        /// over the user's file: keep them in memory only.
        case couldNotSetAside(because: ConfigRead, moveFailure: FileWriteFailure)
    }
}

/// The one JSON settings file. Each save writes its own temporary file, so two
/// saves that overlap never write into the same one.
public struct ConfigStore: Sendable {
    public let fileSystem: any FileSystem
    public let path: String

    public init(fileSystem: any FileSystem, path: String) {
        self.fileSystem = fileSystem
        self.path = path
    }

    /// Where an unreadable file goes first. An earlier one already there is
    /// kept: the next goes to a numbered name (`asideName`).
    public var badPath: String { path + ".bad" }

    /// The first free one of badPath, badPath-2, badPath-3 and so on. A name
    /// whose presence does not read counts as taken; past the numbered tries
    /// a random suffix makes a new name.
    func asideName() -> String {
        for number in 1...99 {
            let candidate = number == 1 ? badPath : badPath + "-\(number)"
            do throws(FileReadFailure) {
                _ = try fileSystem.read(candidate)
            } catch {
                if case .notFound = error { return candidate }
            }
        }
        return badPath + "-" + UUID().uuidString
    }
    /// A fresh name next to `path`, so the rename stays on one volume.
    func newTemporaryPath() -> String { path + ".tmp-" + UUID().uuidString }
    var directory: String { (path as NSString).deletingLastPathComponent }

    /// Reads and checks the file, the same checks a save makes.
    public func load() -> ConfigRead {
        let data: Data
        do throws(FileReadFailure) {
            data = try fileSystem.read(path)
        } catch {
            switch error {
            case .notFound: return .missing
            case .failed: return .unreadable(error)
            }
        }
        do throws(ConfigFileError) {
            let config = try ConfigFile.parse(data)
            let problems = RuleBook.problems(in: config)
            guard problems.isEmpty else { throw .invalidRules(problems) }
            return .loaded(config)
        } catch {
            return .invalid(error)
        }
    }

    /// `load`, and on a file that did not read, moves it to `badPath` and
    /// starts on the defaults (design 5).
    public func loadOrSetAside() -> ConfigStartup {
        let read = load()
        switch read {
        case .loaded(let config):
            return ConfigStartup(config: config, outcome: .loaded)
        case .missing:
            return ConfigStartup(config: ConfigFile(), outcome: .missing)
        case .unreadable, .invalid:
            let aside = asideName()
            do throws(FileWriteFailure) {
                try fileSystem.rename(path, to: aside)
                return ConfigStartup(config: ConfigFile(), outcome: .setAside(because: read, movedTo: aside))
            } catch {
                return ConfigStartup(config: ConfigFile(), outcome: .couldNotSetAside(because: read, moveFailure: error))
            }
        }
    }

    /// Checks the rules, then writes a temporary file and renames it over the
    /// old one, so a reader sees the old file or the new one, never part of either.
    public func save(_ config: ConfigFile) throws(ConfigSaveError) {
        let problems = RuleBook.saveProblems(in: config)
        guard problems.isEmpty else { throw .invalidRules(problems) }
        let data = config.encoded()
        let temporary = newTemporaryPath()
        do throws(FileWriteFailure) {
            try fileSystem.createDirectory(directory)
            try fileSystem.write(data, to: temporary)
            try fileSystem.rename(temporary, to: path)
        } catch {
            fileSystem.remove(temporary)
            throw .writeFailed(error)
        }
    }
}
